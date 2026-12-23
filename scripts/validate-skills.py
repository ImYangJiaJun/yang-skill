"""校验 skills/* 结构、frontmatter、引用链接、JSON 与仓库插件清单。

用法（仓库根目录）：
    python scripts/validate-skills.py
    python scripts/validate-skills.py --strict   # 把警告也算失败

退出码 0 = 通过。
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKILLS = ROOT / "skills"

NAME_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
# SemVer 2.0.0 官方正则（ASCII 数字版本）：
# https://semver.org/#is-there-a-suggested-regular-expression-regex-to-check-a-semver-string
SEMVER_RE = re.compile(
    r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
    r"(?:-((?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"
    r"(?:\.(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*))?"
    r"(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$"
)
FRONTMATTER_RE = re.compile(
    r"\A---[ \t]*\r?\n(?P<front>.*?)(?:\r?\n)?^---[ \t]*(?=\r?\n|\Z)",
    re.DOTALL | re.MULTILINE,
)
BLOCK_HEADER_RE = re.compile(r"^([|>])([+-]?)$")
TOP_LEVEL_KEY_RE = re.compile(r"^[A-Za-z0-9_-]+$")
ALLOWED_FRONTMATTER_KEYS = frozenset(
    {"name", "description", "license", "allowed-tools", "compatibility", "metadata"}
)
ALLOWED_TEXT_SUFFIXES = frozenset(
    {
        ".md",
        ".txt",
        ".json",
        ".py",
        ".rs",
        ".sh",
        ".ps1",
        ".ts",
        ".tsx",
        ".js",
        ".mjs",
        ".cjs",
        ".jsx",
        ".vue",
        ".yaml",
        ".yml",
        ".toml",
        ".sql",
        ".html",
        ".css",
        ".svg",
    }
)
BANNED_DESCRIPTION_PHRASES = ("步骤", "流程是", "workflow is", "step 1")
TRIGGER_PREFIX_RE = re.compile(r"^(?:Use when\b|适用于|用于|When\b)", re.IGNORECASE)
MARKDOWN_LINK_RE = re.compile(
    r"!?\[[^\]]*\]\(\s*(?:<([^>\n]+)>|([^)\s]+))"
    r"(?:\s+(?:\"[^\"]*\"|'[^']*'))?\s*\)"
)
FENCE_OPEN_RE = re.compile(r"^[ \t]{0,3}(`{3,}|~{3,})")
PLAIN_NULL_RE = re.compile(r"^(?:~|null)$", re.IGNORECASE)
PLAIN_BOOL_RE = re.compile(r"^(?:true|false)$", re.IGNORECASE)
PLAIN_NUMBER_RE = re.compile(
    r"^[-+]?(?:\d[\d_]*(?:\.\d*)?|\.\d+)(?:[eE][-+]?\d+)?$"
)
_MALFORMED = object()


def split_frontmatter(text: str) -> tuple[str, str] | None:
    """返回 (frontmatter 原文, 正文)；接受 BOM 与 EOF 处无换行的结束分隔线。"""
    if text.startswith("\ufeff"):
        text = text[1:]
    match = FRONTMATTER_RE.match(text)
    if not match:
        return None
    body = text[match.end() :]
    if body.startswith("\r\n"):
        body = body[2:]
    elif body.startswith("\n"):
        body = body[1:]
    return match.group("front"), body


def _leading_indent(line: str) -> int:
    return len(line) - len(line.lstrip(" \t"))


def _strip_plain_comment(value: str) -> str:
    for index, char in enumerate(value):
        if char == "#" and (index == 0 or value[index - 1].isspace()):
            return value[:index].rstrip()
    return value


def _parse_quoted_scalar(raw: str) -> str | None:
    quote = raw[0]
    chars: list[str] = []
    index = 1
    if quote == "'":
        while index < len(raw):
            if raw[index] == "'":
                if index + 1 < len(raw) and raw[index + 1] == "'":
                    chars.append("'")
                    index += 2
                    continue
                trailing = raw[index + 1 :].strip()
                if trailing and not trailing.startswith("#"):
                    return None
                return "".join(chars)
            chars.append(raw[index])
            index += 1
        return None

    escapes = {
        "n": "\n",
        "t": "\t",
        "r": "\r",
        '"': '"',
        "\\": "\\",
        "/": "/",
        "b": "\b",
        "f": "\f",
        "0": "\0",
    }
    while index < len(raw):
        char = raw[index]
        if char == "\\":
            if index + 1 >= len(raw):
                return None
            nxt = raw[index + 1]
            if nxt == "u":
                hex_part = raw[index + 2 : index + 6]
                if len(hex_part) != 4 or not re.fullmatch(r"[0-9A-Fa-f]{4}", hex_part):
                    return None
                chars.append(chr(int(hex_part, 16)))
                index += 6
                continue
            if nxt == "x":
                hex_part = raw[index + 2 : index + 4]
                if len(hex_part) != 2 or not re.fullmatch(r"[0-9A-Fa-f]{2}", hex_part):
                    return None
                chars.append(chr(int(hex_part, 16)))
                index += 4
                continue
            if nxt in escapes:
                chars.append(escapes[nxt])
                index += 2
                continue
            return None
        if char == '"':
            trailing = raw[index + 1 :].strip()
            if trailing and not trailing.startswith("#"):
                return None
            return "".join(chars)
        chars.append(char)
        index += 1
    return None


def _parse_scalar(raw: str) -> object:
    raw = raw.strip()
    if not raw:
        return ""
    if raw[0] in "'\"":
        parsed = _parse_quoted_scalar(raw)
        return _MALFORMED if parsed is None else parsed
    value = _strip_plain_comment(raw)
    if not value:
        return ""
    if value.startswith(("[", "{")):
        return [value]
    if re.search(r":(?=\s)", value):
        return _MALFORMED
    value = value.strip()
    if PLAIN_NULL_RE.fullmatch(value):
        return None
    if PLAIN_BOOL_RE.fullmatch(value):
        return value.lower() == "true"
    if PLAIN_NUMBER_RE.fullmatch(value):
        normalized = value.replace("_", "")
        try:
            if any(char in normalized for char in ".eE"):
                return float(normalized)
            return int(normalized)
        except ValueError:
            return _MALFORMED
    return value


def _fold_block_lines(lines: list[str]) -> str:
    if not lines:
        return ""
    parts: list[str] = []
    index = 0
    while index < len(lines):
        if lines[index] == "":
            count = 0
            while index < len(lines) and lines[index] == "":
                count += 1
                index += 1
            parts.append("\n" * count)
            continue
        chunk: list[str] = []
        while index < len(lines) and lines[index] != "":
            chunk.append(lines[index])
            index += 1
        parts.append(" ".join(chunk))
    return "".join(parts)


def _parse_block_scalar(
    lines: list[str], start: int, parent_indent: int, header: str
) -> tuple[str | None, int]:
    match = BLOCK_HEADER_RE.fullmatch(header)
    if not match:
        return None, start
    style, chomp = match.group(1), match.group(2)
    raw_lines: list[str] = []
    index = start
    while index < len(lines):
        line = lines[index]
        if not line.strip():
            raw_lines.append("")
            index += 1
            continue
        if _leading_indent(line) <= parent_indent:
            break
        raw_lines.append(line)
        index += 1

    content_indent = next((_leading_indent(ln) for ln in raw_lines if ln.strip()), None)
    if content_indent is None:
        content_lines: list[str] = []
    else:
        content_lines = []
        for line in raw_lines:
            if not line.strip():
                content_lines.append("")
            else:
                content_lines.append(
                    line[content_indent:]
                    if len(line) >= content_indent
                    else line.lstrip(" \t")
                )

    if chomp != "+":
        while content_lines and content_lines[-1] == "":
            content_lines.pop()

    if style == "|":
        text = "\n".join(content_lines)
        if content_lines and chomp != "-":
            text += "\n"
    else:
        text = _fold_block_lines(content_lines)
        if content_lines and chomp != "-":
            text += "\n"
    return text, index


def _parse_metadata_block(
    lines: list[str], start: int
) -> tuple[dict[str, object] | None, int]:
    mapping: dict[str, object] = {}
    base_indent: int | None = None
    index = start
    while index < len(lines):
        line = lines[index]
        if not line.strip() or line.lstrip().startswith("#"):
            index += 1
            continue
        indent = _leading_indent(line)
        if indent == 0:
            break
        if base_indent is None:
            base_indent = indent
        elif indent != base_indent:
            return None, index
        content = line[indent:].strip()
        if ":" not in content:
            return None, index
        key_part, _, rest = content.partition(":")
        key = key_part.strip()
        if not key or key in mapping:
            return None, index
        rest = rest.strip()
        rest_clean = _strip_plain_comment(rest).strip()
        if BLOCK_HEADER_RE.fullmatch(rest_clean):
            value, next_index = _parse_block_scalar(
                lines, index + 1, parent_indent=indent, header=rest_clean
            )
            if value is None:
                return None, index
            mapping[key] = value
            index = next_index
            continue
        if not rest_clean:
            next_index = index + 1
            while next_index < len(lines) and (
                not lines[next_index].strip()
                or lines[next_index].lstrip().startswith("#")
            ):
                next_index += 1
            if (
                next_index < len(lines)
                and _leading_indent(lines[next_index]) > indent
            ):
                return None, index
            mapping[key] = ""
            index += 1
            continue
        value = _parse_scalar(rest)
        if value is _MALFORMED:
            return None, index
        mapping[key] = value
        index += 1
    return mapping, index


def parse_frontmatter(text: str) -> dict[str, object] | None:
    """解析 frontmatter 的 YAML 子集；嵌套字段保留在 metadata 映射中。"""
    parts = split_frontmatter(text)
    if parts is None:
        return None
    raw, _ = parts
    lines = raw.splitlines()
    fields: dict[str, object] = {}
    index = 0
    while index < len(lines):
        line = lines[index]
        if not line.strip() or line.lstrip().startswith("#"):
            index += 1
            continue
        if _leading_indent(line) > 0 or ":" not in line:
            return None
        key_part, _, rest = line.partition(":")
        key = key_part.strip()
        if not key or not TOP_LEVEL_KEY_RE.fullmatch(key) or key in fields:
            return None
        rest = rest.strip()
        rest_clean = _strip_plain_comment(rest).strip()

        if key == "metadata":
            if not rest_clean:
                metadata, index = _parse_metadata_block(lines, index + 1)
                if metadata is None:
                    return None
                fields[key] = metadata if metadata else None
            elif rest_clean == "{}":
                fields[key] = {}
                index += 1
            else:
                value = _parse_scalar(rest)
                if value is _MALFORMED:
                    return None
                fields[key] = value
                index += 1
            continue

        if BLOCK_HEADER_RE.fullmatch(rest_clean):
            value, index = _parse_block_scalar(
                lines, index + 1, parent_indent=0, header=rest_clean
            )
            if value is None:
                return None
            fields[key] = value
            continue

        if not rest_clean:
            next_index = index + 1
            while next_index < len(lines) and (
                not lines[next_index].strip()
                or lines[next_index].lstrip().startswith("#")
            ):
                next_index += 1
            if next_index < len(lines) and _leading_indent(lines[next_index]) > 0:
                return None
            fields[key] = ""
            index += 1
            continue

        value = _parse_scalar(rest)
        if value is _MALFORMED:
            return None
        fields[key] = value
        index += 1
    return fields


def _strip_fenced_code(text: str) -> str:
    result: list[str] = []
    fence_char: str | None = None
    fence_len = 0
    for line in text.splitlines():
        if fence_char is None:
            match = FENCE_OPEN_RE.match(line)
            if match:
                fence = match.group(1)
                fence_char = fence[0]
                fence_len = len(fence)
                result.append("")
            else:
                result.append(line)
            continue
        closing = re.fullmatch(
            r"[ \t]{0,3}"
            + re.escape(fence_char)
            + "{"
            + str(fence_len)
            + r",}[ \t]*",
            line,
        )
        if closing:
            fence_char = None
            fence_len = 0
        result.append("")
    return "\n".join(result)


def _strip_inline_code(text: str) -> str:
    output: list[str] = []
    index = 0
    length = len(text)
    while index < length:
        if text[index] != "`":
            output.append(text[index])
            index += 1
            continue
        run_end = index
        while run_end < length and text[run_end] == "`":
            run_end += 1
        run_len = run_end - index
        cursor = run_end
        close_end: int | None = None
        while cursor < length:
            if text[cursor] != "`":
                cursor += 1
                continue
            candidate_end = cursor
            while candidate_end < length and text[candidate_end] == "`":
                candidate_end += 1
            if candidate_end - cursor == run_len:
                close_end = candidate_end
                break
            cursor = candidate_end
        if close_end is None:
            output.append(text[index:run_end])
            index = run_end
            continue
        segment = text[index:close_end]
        output.append("".join("\n" if char == "\n" else " " for char in segment))
        index = close_end
    return "".join(output)


def _validate_markdown_links(skill_dir: Path, rel: str, errors: list[str]) -> None:
    skill_root = skill_dir.resolve()
    markdown_files = {
        skill_dir / "SKILL.md",
        *skill_dir.rglob("*.md"),
    }
    for md_path in sorted(
        (path for path in markdown_files if path.is_file()),
        key=lambda path: path.relative_to(skill_dir).as_posix(),
    ):
        md_rel = md_path.relative_to(skill_dir).as_posix()
        try:
            text = md_path.read_text(encoding="utf-8-sig")
        except (OSError, UnicodeDecodeError) as exc:
            errors.append(f"{rel}/{md_rel}: 无法读取（{exc}）")
            continue
        cleaned = _strip_inline_code(_strip_fenced_code(text))
        seen: set[str] = set()
        for match in MARKDOWN_LINK_RE.finditer(cleaned):
            raw_target = (match.group(1) or match.group(2) or "").strip()
            if not raw_target or raw_target.startswith("#"):
                continue
            if re.match(r"^(?:https?://|mailto:)", raw_target, re.IGNORECASE):
                continue
            path_part = raw_target.split("#", 1)[0].split("?", 1)[0].strip()
            if not path_part or path_part in seen:
                continue
            seen.add(path_part)
            candidate = (md_path.parent / path_part).resolve()
            if not candidate.is_relative_to(skill_root):
                errors.append(f"{rel}/{md_rel}: 引用路径超出技能目录 {path_part}")
            elif not candidate.is_file():
                errors.append(f"{rel}/{md_rel}: 引用文件不存在 {path_part}")


def _validate_json_files(skill_dir: Path, rel: str, errors: list[str]) -> None:
    for json_path in sorted(
        skill_dir.rglob("*.json"),
        key=lambda path: path.relative_to(skill_dir).as_posix(),
    ):
        if not json_path.is_file():
            continue
        json_rel = json_path.relative_to(skill_dir).as_posix()
        try:
            json.loads(json_path.read_text(encoding="utf-8-sig"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            errors.append(f"{rel}: JSON 文件无效 {json_rel}: {exc}")


def _validate_frontmatter_fields(
    rel: str,
    front: dict[str, object],
    skill_dir: Path,
    errors: list[str],
    warnings: list[str],
) -> None:
    for key in sorted(front):
        if key not in ALLOWED_FRONTMATTER_KEYS:
            errors.append(f"{rel}/SKILL.md: frontmatter 包含未知字段 '{key}'")
    for key in ("license", "allowed-tools"):
        if key in front and not isinstance(front[key], str):
            errors.append(f"{rel}/SKILL.md: {key} 必须是字符串")

    name = front.get("name")
    if (
        "name" not in front
        or name is None
        or (isinstance(name, str) and not name.strip())
    ):
        errors.append(f"{rel}/SKILL.md: frontmatter 缺少 name")
    elif not isinstance(name, str):
        errors.append(f"{rel}/SKILL.md: name 必须是字符串")
    elif len(name) > 64 or not NAME_RE.fullmatch(name):
        errors.append(
            f"{rel}/SKILL.md: name '{name}' 不合法"
            "（需匹配 ^[a-z0-9]+(?:-[a-z0-9]+)*$ 且不超过 64 字符）"
        )
    elif name != skill_dir.name:
        errors.append(
            f"{rel}/SKILL.md: name '{name}' 与目录名 '{skill_dir.name}' 不一致"
        )

    description = front.get("description")
    if (
        "description" not in front
        or description is None
        or (isinstance(description, str) and not description.strip())
    ):
        errors.append(f"{rel}/SKILL.md: frontmatter 缺少 description")
    elif not isinstance(description, str):
        errors.append(f"{rel}/SKILL.md: description 必须是字符串")
    else:
        length = len(description)
        if length > 1024:
            errors.append(
                f"{rel}/SKILL.md: description 长度 {length} > 1024 上限"
            )
        if length > 500:
            warnings.append(
                f"{rel}/SKILL.md: description 长度 {length} > 500，建议精简"
            )
        if not TRIGGER_PREFIX_RE.match(description):
            warnings.append(
                f"{rel}/SKILL.md: description 建议以 'Use when' / '适用于' / "
                "'用于' / 'When' 开头"
            )
        lowered = description.lower()
        for phrase in BANNED_DESCRIPTION_PHRASES:
            if phrase.lower() in lowered:
                warnings.append(
                    f"{rel}/SKILL.md: description 疑似复述流程"
                    f"（含 '{phrase}'），应只描述触发条件"
                )
                break
        if "<" in description or ">" in description:
            errors.append(
                f"{rel}/SKILL.md: description 不能包含 '<' 或 '>' 字符"
            )

    if "compatibility" in front:
        compatibility = front["compatibility"]
        if not isinstance(compatibility, str):
            errors.append(f"{rel}/SKILL.md: compatibility 必须是字符串")
        elif len(compatibility) > 500:
            errors.append(
                f"{rel}/SKILL.md: compatibility 长度 {len(compatibility)} > 500"
            )

    if "metadata" in front:
        metadata = front["metadata"]
        if not isinstance(metadata, dict):
            errors.append(f"{rel}/SKILL.md: metadata 必须是嵌套键值映射")
        else:
            for meta_key, meta_value in metadata.items():
                if not isinstance(meta_key, str) or not meta_key.strip():
                    errors.append(
                        f"{rel}/SKILL.md: metadata 的键必须是非空字符串"
                    )
                if not isinstance(meta_value, str):
                    warnings.append(
                        f"{rel}/SKILL.md: metadata.{meta_key} 的值建议为字符串"
                    )


def _validate_plugin_manifests(
    root: Path, errors: list[str], warnings: list[str]
) -> None:
    plugin_dir = root / ".claude-plugin"
    plugin_path = plugin_dir / "plugin.json"
    marketplace_path = plugin_dir / "marketplace.json"
    plugin_name: str | None = None
    plugin_version: str | None = None

    if plugin_path.is_file():
        try:
            plugin_data = json.loads(plugin_path.read_text(encoding="utf-8-sig"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            errors.append(f".claude-plugin/plugin.json: JSON 无效: {exc}")
        else:
            if not isinstance(plugin_data, dict):
                errors.append(".claude-plugin/plugin.json: 顶层必须是对象")
            else:
                raw_name = plugin_data.get("name")
                raw_version = plugin_data.get("version")
                if not isinstance(raw_name, str) or not raw_name.strip():
                    errors.append(".claude-plugin/plugin.json: 缺少非空 name")
                else:
                    plugin_name = raw_name
                if not isinstance(raw_version, str) or not SEMVER_RE.fullmatch(
                    raw_version
                ):
                    errors.append(
                        ".claude-plugin/plugin.json: version 必须是 semver"
                    )
                else:
                    plugin_version = raw_version

    if marketplace_path.is_file():
        try:
            marketplace_data = json.loads(
                marketplace_path.read_text(encoding="utf-8-sig")
            )
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            errors.append(f".claude-plugin/marketplace.json: JSON 无效: {exc}")
        else:
            if not isinstance(marketplace_data, dict):
                errors.append(".claude-plugin/marketplace.json: 顶层必须是对象")
            else:
                plugins = marketplace_data.get("plugins")
                if not isinstance(plugins, list):
                    errors.append(
                        ".claude-plugin/marketplace.json: plugins 必须是数组"
                    )
                elif plugin_name is not None:
                    matches = [
                        entry
                        for entry in plugins
                        if isinstance(entry, dict)
                        and entry.get("name") == plugin_name
                    ]
                    if not matches:
                        errors.append(
                            ".claude-plugin/marketplace.json: "
                            f"plugins 列表缺少 '{plugin_name}'"
                        )
                    elif plugin_version is not None:
                        for entry in matches:
                            entry_version = entry.get("version")
                            if (
                                entry_version is not None
                                and str(entry_version) != plugin_version
                            ):
                                warnings.append(
                                    ".claude-plugin/marketplace.json: "
                                    f"'{plugin_name}' 的 version "
                                    f"'{entry_version}' 与 plugin.json 的 "
                                    f"'{plugin_version}' 不一致"
                                )
                                break


def validate_root(root: Path) -> tuple[list[str], list[str]]:
    """校验指定仓库根目录，返回 (errors, warnings)。"""
    root = Path(root)
    errors: list[str] = []
    warnings: list[str] = []
    skills_dir = root / "skills"
    if not skills_dir.is_dir():
        errors.append(f"找不到 {skills_dir}")
        return errors, warnings

    skill_dirs = sorted(path for path in skills_dir.iterdir() if path.is_dir())
    if not skill_dirs:
        errors.append("skills/ 下没有任何技能目录")

    for skill_dir in skill_dirs:
        rel = skill_dir.relative_to(root).as_posix()
        skill_md = skill_dir / "SKILL.md"
        if not skill_md.is_file():
            errors.append(f"{rel}: 缺少 SKILL.md")
            continue

        if len(skill_dir.name) > 64 or not NAME_RE.fullmatch(skill_dir.name):
            errors.append(
                f"{rel}: 目录名必须匹配 ^[a-z0-9]+(?:-[a-z0-9]+)*$ "
                "且不超过 64 字符"
            )

        try:
            text = skill_md.read_text(encoding="utf-8-sig")
        except (OSError, UnicodeDecodeError) as exc:
            errors.append(f"{rel}/SKILL.md: 无法读取（{exc}）")
            continue

        parts = split_frontmatter(text)
        front = parse_frontmatter(text)
        if parts is None or front is None:
            errors.append(f"{rel}/SKILL.md: 缺少合法的 YAML frontmatter")
            continue

        _validate_frontmatter_fields(rel, front, skill_dir, errors, warnings)

        body_lines = len(parts[1].splitlines()) if parts[1] else 0
        if body_lines > 500:
            warnings.append(
                f"{rel}/SKILL.md: 正文 {body_lines} 行超过 500 行，"
                "建议把重参考拆到 references/"
            )

        _validate_markdown_links(skill_dir, rel, errors)
        _validate_json_files(skill_dir, rel, errors)

        for extra in sorted(skill_dir.rglob("*")):
            if extra.is_file() and extra.suffix.lower() not in ALLOWED_TEXT_SUFFIXES:
                extra_rel = extra.relative_to(skill_dir).as_posix()
                warnings.append(
                    f"{rel}: 非文本资源 {extra_rel}（确认确实需要）"
                )

    _validate_plugin_manifests(root, errors, warnings)
    return errors, warnings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--strict", action="store_true", help="把警告也视为失败")
    args = parser.parse_args(argv)

    skill_count = (
        sum(1 for path in SKILLS.iterdir() if path.is_dir())
        if SKILLS.is_dir()
        else 0
    )
    errors, warnings = validate_root(ROOT)

    for message in warnings:
        print(f"WARN {message}")
    for message in errors:
        print(f"FAIL {message}")

    print()
    print(
        f"skills: {skill_count} | errors: {len(errors)} | warnings: {len(warnings)}"
    )

    if errors:
        return 1
    if warnings and args.strict:
        return 1
    print("validate-skills: passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
