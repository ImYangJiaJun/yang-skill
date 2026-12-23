"""yang-system-architecture 架构门禁参考实现（Python 3 标准库，无第三方依赖）。

对应 references/gate-patterns.md 中的字面量扫描与剥离、路径解析、身份棘轮与迁移登记检查。
模块可安全导入（无顶层副作用）；命令行仅提供 --self-test：

    python gate_checks.py --self-test
"""

from __future__ import annotations

import argparse
import sys
import tempfile
import traceback
from collections import Counter
from pathlib import Path

MIGRATE_SOURCE_GLOBS = (
    "src/**/migrate.rs",
    "src/**/migrations.rs",
    "src/**/migrate/mod.rs",
)

_SIMPLE_ESCAPES = {
    "n": "\n",
    "r": "\r",
    "t": "\t",
    "\\": "\\",
    "0": "\0",
    "'": "'",
    '"': '"',
}


def _is_ident_char(ch: str) -> bool:
    return ch.isalnum() or ch == "_"


def _blank(span: str) -> str:
    """用空格抹空 span，但保留换行（CR/LF）以维持行号与文件行数。"""
    return "".join(ch if ch in "\r\n" else " " for ch in span)


def _match_raw_string(src: str, i: int) -> tuple[str, int] | None:
    """匹配 r..." / r#*"..."#*（含 b/c 前缀）；返回 (内容, 结束下标)。"""
    n = len(src)
    if i > 0 and _is_ident_char(src[i - 1]):
        return None
    j = i
    if src[j] in "bc":
        if j + 1 >= n or src[j + 1] != "r":
            return None
        j += 1
    if j >= n or src[j] != "r":
        return None
    j += 1
    hashes = 0
    while j < n and src[j] == "#":
        hashes += 1
        j += 1
    if j >= n or src[j] != '"':
        return None
    content_start = j + 1
    terminator = '"' + "#" * hashes
    end_pos = src.find(terminator, content_start)
    if end_pos == -1:
        return src[content_start:], n
    return src[content_start:end_pos], end_pos + len(terminator)


def _match_normal_string(src: str, i: int) -> tuple[str, int] | None:
    """匹配普通字符串（含 b/c 前缀），解码常见转义；返回 (内容, 结束下标)。"""
    n = len(src)
    if i >= n:
        return None
    if src[i] == '"':
        j = i
    elif (
        src[i] in "bc"
        and i + 1 < n
        and src[i + 1] == '"'
        and not (i > 0 and _is_ident_char(src[i - 1]))
    ):
        j = i + 1
    else:
        return None
    k = j + 1
    chars: list[str] = []
    while k < n:
        ch = src[k]
        if ch == '"':
            return "".join(chars), k + 1
        if ch != "\\":
            chars.append(ch)
            k += 1
            continue
        if k + 1 >= n:
            chars.append("\\")
            return "".join(chars), n
        esc = src[k + 1]
        if esc == "\n":
            k += 2
            while k < n and src[k] in " \t\r\n":
                k += 1
            continue
        if esc == "\r" and k + 2 < n and src[k + 2] == "\n":
            k += 3
            while k < n and src[k] in " \t\r\n":
                k += 1
            continue
        if esc in _SIMPLE_ESCAPES:
            chars.append(_SIMPLE_ESCAPES[esc])
            k += 2
            continue
        if esc == "x" and k + 3 < n:
            try:
                chars.append(chr(int(src[k + 2 : k + 4], 16)))
                k += 4
                continue
            except ValueError:
                pass
        if esc == "u" and k + 2 < n and src[k + 2] == "{":
            close = src.find("}", k + 3)
            if close != -1:
                try:
                    chars.append(chr(int(src[k + 3 : close].replace("_", ""), 16)))
                    k = close + 1
                    continue
                except ValueError:
                    pass
        chars.append(esc)
        k += 2
    return "".join(chars), n


def _match_char_literal(src: str, i: int) -> int | None:
    """识别合法字符字面量（'x'、'\\n'、'\\u{...}'、'\\''、b'x'），返回结束下标。

    不匹配生命周期（'a、'static 等）与循环标签（'outer:）。
    """
    n = len(src)
    if i >= n:
        return None
    j = i
    if src[j] == "b":
        if i > 0 and _is_ident_char(src[i - 1]):
            return None
        if j + 1 < n and src[j + 1] == "'":
            j += 1
        else:
            return None
    if j >= n or src[j] != "'":
        return None
    p = j + 1
    if p >= n:
        return None
    if src[p] == "\\":
        q = p + 1
        if q >= n:
            return None
        esc = src[q]
        if esc == "u" and q + 1 < n and src[q + 1] == "{":
            close = src.find("}", q + 2)
            if close == -1:
                return None
            q = close + 1
        elif esc == "x":
            q += 3
        else:
            q += 1
        if q < n and src[q] == "'":
            return q + 1
        return None
    if src[p] in "\r\n'":
        return None
    if p + 1 < n and src[p + 1] == "'":
        return p + 2
    return None


def _scan_rust(src: str) -> tuple[str, list[str]]:
    """单趟扫描 Rust 源码，返回 (抹空后的源码, 字符串字面量内容列表)。"""
    out: list[str] = []
    literals: list[str] = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        if ch == "/" and i + 1 < n and src[i + 1] == "/":
            j = i + 2
            while j < n and src[j] not in "\r\n":
                j += 1
            out.append(_blank(src[i:j]))
            i = j
            continue
        if ch == "/" and i + 1 < n and src[i + 1] == "*":
            depth = 1
            j = i + 2
            while j < n and depth > 0:
                if src.startswith("/*", j):
                    depth += 1
                    j += 2
                elif src.startswith("*/", j):
                    depth -= 1
                    j += 2
                else:
                    j += 1
            out.append(_blank(src[i:j]))
            i = j
            continue
        raw = _match_raw_string(src, i)
        if raw is not None:
            content, end = raw
            literals.append(content)
            out.append(_blank(src[i:end]))
            i = end
            continue
        normal = _match_normal_string(src, i)
        if normal is not None:
            content, end = normal
            literals.append(content)
            out.append(_blank(src[i:end]))
            i = end
            continue
        char_end = _match_char_literal(src, i)
        if char_end is not None:
            out.append(_blank(src[i:char_end]))
            i = char_end
            continue
        out.append(ch)
        i += 1
    return "".join(out), literals


def rust_string_literals(src: str) -> list[str]:
    """提取真实字符串字面量内容（普通/raw/byte/C 字符串），跳过注释、字符字面量与生命周期。"""
    return _scan_rust(src)[1]


def strip_literals(src: str) -> str:
    """抹空注释与字符串/字符字面量（空格替换），保留换行和生命周期，长度不变。"""
    return _scan_rust(src)[0]


def resolve_super_segments(
    module_parts: list[str], super_count: int, tail: list[str]
) -> list[str]:
    """解析 super:: 链；k == len 合法落到 crate 根，k > len 抛 ValueError 防负切片回绕。"""
    if super_count < 0 or super_count > len(module_parts):
        raise ValueError(
            f"super:: 深度越界: depth={len(module_parts)}, k={super_count}"
        )
    return [*module_parts[: len(module_parts) - super_count], *tail]


def ratchet_violation_identities(
    actual: set[str], baseline: set[str], label: str
) -> list[str]:
    """精确身份棘轮：新增与消失都必须报错。identity = rule|path|target_or_fingerprint。"""
    errors: list[str] = []
    for identity in sorted(actual - baseline):
        errors.append(f"{label}: 新增违规 {identity}（禁止新增）")
    for identity in sorted(baseline - actual):
        errors.append(
            f"{label}: 基线违规 {identity} 已消失，请同步收紧基线（防止残留已清理条目）"
        )
    return errors


def _find_migrate_sources(root: Path) -> list[Path]:
    found: set[Path] = set()
    for pattern in MIGRATE_SOURCE_GLOBS:
        for path in root.glob(pattern):
            if path.is_file():
                found.add(path)
    return sorted(found)


def _normalize_literal_path(literal: str) -> str:
    value = literal.replace("\\", "/")
    while value.startswith("./"):
        value = value[2:]
    if value.startswith("migrations/"):
        value = value[len("migrations/") :]
    return value


def check_registered_migrations(root: Path) -> list[str]:
    """校验 migrations/**/*.sql 是否均以字符串字面量登记在 migrate 源中。"""
    root = Path(root)
    migrations_dir = root / "migrations"
    if not migrations_dir.is_dir():
        return []
    sql_files = sorted(
        (p for p in migrations_dir.rglob("*.sql") if p.is_file()),
        key=lambda p: p.relative_to(migrations_dir).as_posix(),
    )
    if not sql_files:
        return []

    migrate_sources = _find_migrate_sources(root)
    if not migrate_sources:
        return [
            "migrations/: 发现 SQL 迁移文件但找不到 migrate 源"
            "（src/**/migrate.rs | src/**/migrations.rs | src/**/migrate/mod.rs），"
            "拒绝静默返回空结果"
        ]

    literals: list[str] = []
    for source in migrate_sources:
        literals.extend(
            rust_string_literals(source.read_text(encoding="utf-8", errors="replace"))
        )
    normalized_literals = [_normalize_literal_path(lit) for lit in literals]
    registered_paths = set(normalized_literals)
    # 仅裸文件名（不含目录）可走唯一 basename 匹配；带目录的必须精确匹配相对路径。
    registered_basenames = {lit for lit in normalized_literals if "/" not in lit}
    basename_counts = Counter(p.name for p in sql_files)

    errors: list[str] = []
    for sql_file in sql_files:
        rel = sql_file.relative_to(migrations_dir).as_posix()
        by_path = rel in registered_paths
        by_unique_basename = (
            basename_counts[sql_file.name] == 1
            and sql_file.name in registered_basenames
        )
        if not (by_path or by_unique_basename):
            errors.append(
                f"migrations/{rel}: SQL 迁移文件未在 migrate 源中登记，"
                "启动时会被静默漏执行"
            )
    return errors


def self_test() -> None:
    """内置断言自测，覆盖字面量/生命周期、super 深度、棘轮与迁移登记边界。"""
    src = r'''
// "line_comment.sql"
/* outer "block_comment.sql" /* inner "nested_comment.sql" */ still comment */
const A: &str = "normal \"escaped\" \\ \u{4E2D}";
const B: &str = r#"raw "quoted" // not comment /* nope */"#;
const C: &[u8] = br##"raw bytes "# still"##;
const D: char = '"';
const E: char = '\'';
const F: char = '\u{1F600}';
fn f<'a>(x: &'a str) -> &'a crate::addon::Secret { x }
'''
    assert rust_string_literals(src) == [
        'normal "escaped" \\ 中',
        'raw "quoted" // not comment /* nope */',
        'raw bytes "# still',
    ], rust_string_literals(src)

    stripped = strip_literals(src)
    assert len(stripped) == len(src), (len(stripped), len(src))
    assert stripped.count("\n") == src.count("\n")
    for hidden in (
        "line_comment.sql",
        "block_comment.sql",
        "nested_comment.sql",
        "raw bytes",
        "nope",
    ):
        assert hidden not in stripped, hidden
    assert "&'a crate::addon::Secret" in stripped
    assert "const E: char = " in stripped

    assert "crate::addon::X" in strip_literals("let q = '\"'; let p = crate::addon::X;")
    assert "crate::addon::X" in strip_literals("let q = '\\''; let p = crate::addon::X;")
    assert "crate::addon::X" in strip_literals(
        "let q = '\\u{1F600}'; let p = crate::addon::X;"
    )
    assert (
        strip_literals("fn f<'a>(x: &'a crate::addon::Secret) {}")
        == "fn f<'a>(x: &'a crate::addon::Secret) {}"
    )
    assert rust_string_literals('const S: &str = "a\\\n   b";') == ["ab"]
    assert rust_string_literals('const S: &str = "tab\\tline\\n";') == ["tab\tline\n"]
    assert rust_string_literals(
        'let s = "https://example.com // not comment";'
    ) == ["https://example.com // not comment"]
    assert rust_string_literals(
        '/* "gone" /* "gone2" */ "gone3" */ let s = "kept";'
    ) == ["kept"]
    assert rust_string_literals('let a = r#"x"#; let b = r##"y"# z"##;') == [
        "x",
        'y"# z',
    ]

    assert resolve_super_segments(
        ["addon", "feishu", "domain"], 2, ["feishu", "runtime"]
    ) == ["addon", "feishu", "runtime"]
    assert resolve_super_segments(
        ["infrastructure", "schema"], 2, ["addon", "x"]
    ) == ["addon", "x"]
    assert resolve_super_segments(
        ["infrastructure", "schema"], 0, ["sqlx"]
    ) == ["infrastructure", "schema", "sqlx"]
    for bad in (3, 4):
        try:
            resolve_super_segments(["infrastructure", "schema"], bad, ["addon"])
        except ValueError:
            pass
        else:
            raise AssertionError(f"super_count={bad} 应抛出 ValueError")

    id_a = (
        "infrastructure->addon|src/infrastructure/schema.rs|crate::addon::feishu::A"
    )
    id_b = (
        "infrastructure->addon|src/infrastructure/schema.rs|crate::addon::feishu::B"
    )
    assert ratchet_violation_identities({id_a}, {id_a}, "infra") == []
    added = ratchet_violation_identities({id_a, id_b}, {id_a}, "infra")
    assert len(added) == 1 and id_b in added[0] and "新增" in added[0]
    removed = ratchet_violation_identities({id_a}, {id_a, id_b}, "infra")
    assert len(removed) == 1 and id_b in removed[0] and "收紧" in removed[0]
    replaced = ratchet_violation_identities({id_b}, {id_a}, "infra")
    assert len(replaced) == 2, replaced
    assert any("新增" in err and id_b in err for err in replaced)
    assert any("收紧" in err and id_a in err for err in replaced)

    def write(path: Path, content: str = "") -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        assert check_registered_migrations(root) == []

    # 有 SQL 但缺 migrate 源：不得静默返回 []
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write(root / "migrations/001_init.sql", "SELECT 1;")
        errors = check_registered_migrations(root)
        assert len(errors) == 1 and "migrate" in errors[0], errors

    # 仅注释/字符/无关字符串提及文件名：必须判未登记
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write(root / "migrations/001_init.sql", "SELECT 1;")
        write(
            root / "src/migrate.rs",
            '// "001_init.sql"\n'
            '/* "001_init.sql" /* r#"001_init.sql"# */ */\n'
            "const Q: char = '0';\n"
            'const S: &str = "unrelated.sql";\n',
        )
        errors = check_registered_migrations(root)
        assert len(errors) == 1 and "001_init.sql" in errors[0], errors

    # 子串反例：01_init.sql 不得满足 init.sql
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write(root / "migrations/init.sql", "SELECT 1;")
        write(root / "src/migrate.rs", 'const FILES: &[&str] = &["01_init.sql"];')
        errors = check_registered_migrations(root)
        assert len(errors) == 1 and "init.sql" in errors[0], errors

    # 子目录递归 + src/infrastructure/migrate.rs + raw/普通字符串 + 反斜杠归一化
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write(root / "migrations/001_init.sql", "SELECT 1;")
        write(root / "migrations/sub/002_ext.sql", "SELECT 2;")
        write(root / "migrations/deep/003_more.sql", "SELECT 3;")
        write(
            root / "src/infrastructure/migrate.rs",
            'const A: &str = r#"001_init.sql"#;\n'
            'const B: &str = "sub\\\\002_ext.sql";\n'
            'const C: &str = r#"migrations/deep/003_more.sql"#;\n',
        )
        assert check_registered_migrations(root) == [], check_registered_migrations(root)

    # 唯一 basename 可登记子目录文件（仅限不含目录的裸文件名）
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write(root / "migrations/sub/002_ext.sql", "SELECT 2;")
        write(
            root / "src/infrastructure/migrate.rs", 'const B: &str = "002_ext.sql";'
        )
        assert check_registered_migrations(root) == []

    # 带目录的登记值必须精确匹配，不能凭 basename 放行错目录
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write(root / "migrations/sub/init.sql", "SELECT 1;")
        write(root / "src/migrate.rs", 'const S: &str = "wrong/init.sql";')
        errors = check_registered_migrations(root)
        assert len(errors) == 1 and "sub/init.sql" in errors[0], errors
        write(root / "src/migrate.rs", 'const S: &str = "sub/init.sql";')
        assert check_registered_migrations(root) == []

    # 同名 basename 不唯一时必须写完整相对路径；src/migrate/mod.rs 也可发现
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write(root / "migrations/a/dup.sql", "SELECT 1;")
        write(root / "migrations/b/dup.sql", "SELECT 2;")
        write(
            root / "src/infrastructure/migrate/mod.rs",
            'const A: &str = "dup.sql";',
        )
        errors = check_registered_migrations(root)
        assert len(errors) == 2, errors
        write(
            root / "src/infrastructure/migrate/mod.rs",
            'const A: &str = "a/dup.sql";\n'
            'const B: &str = "migrations/b/dup.sql";\n',
        )
        assert check_registered_migrations(root) == []

    # src/**/migrations.rs 也可作为 migrate 源
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write(root / "migrations/001.sql", "SELECT 1;")
        write(root / "src/migrations.rs", 'const M: &str = r#"001.sql"#;')
        assert check_registered_migrations(root) == []


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="yang-system-architecture 架构门禁参考实现自测"
    )
    parser.add_argument("--self-test", action="store_true", help="运行内置断言自测")
    args = parser.parse_args(argv)
    if not args.self_test:
        parser.print_help()
        return 2
    try:
        self_test()
    except Exception as exc:
        traceback.print_exc()
        print(f"gate_checks self-test: FAILED ({exc})", file=sys.stderr)
        return 1
    print("gate_checks self-test: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
