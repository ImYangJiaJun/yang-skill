# 架构门禁编写与防绕过模式手册（`check_architecture.py` & `run_ci.py`）

编写或移植 `scripts/check_architecture.py` 与 `scripts/run_ci.py` 时加载本文件。以下模式均来自多轮对抗审查沉淀，专门堵死正则扫描器常见漏检与假绿陷阱。

---

## 1. Rust 生产代码精确提取（`production_source`）

直接在原始 `.rs` 文本上 `split("#[cfg(test)]")[0]` 会导致行中出现单个 `#[cfg(test)]` 辅助函数时**把其后的全部生产代码截断漏检**。必须满足以下四条：

1. **支持嵌套块注释**：Rust 块注释原生支持嵌套（`/* outer /* inner */ still comment */`）。用 `source.find("*/")` 会在首个 `*/` 提前结束，使注释内的 `#![cfg(test)]` 暴露并让整份生产文件逃逸门禁。扫描块注释必须维护 `depth` 计数器（遇 `/*` 加 1，遇 `*/` 减 1 直至 0）。
2. **行内 `#[cfg(test)]` 单项剥离且保行号**：定位 `#[cfg(test)]`（含后续叠加属性 `#[allow(...)]`），识别其修饰的单个 item（`fn`/`const [unsafe] [extern] fn`、`mod { ... }`、`mod name;`、`struct`/`enum`/`union`、`use`、`const`/`static`、`type`、`impl`/`trait`、`macro_rules!`、`extern` 块等，并允许前置可见性修饰符 `pub`/`pub(crate)`/`pub(super)`/`pub(in ...)`），将其非换行字符替换为空格（`_blank_span`），保证剥离前后总行数 100% 一致。
   - **防越界吞生产代码**：当 `#[cfg(test)]` 标在 `struct` 末尾字段或 `enum` 末尾变体（无尾逗号，如 `enum E { A, #[cfg(test)] B }`）时，向后找 `,` / `;` / `{` 若先遇到使括号深度小于 0 的闭合 `}`，必须立即停在该 `}` 之前，严禁跨出外层类型块吞掉后续生产函数！
3. **`tests.rs` 豁免必须核验父模块声明**：不能仅凭 `path.name == "tests.rs"` 无条件返回空串（若父 `mod.rs` 漏写 `#[cfg(test)]` 直接写 `mod tests;`，该文件会编进生产二进制却逃过所有门禁）。应同时检查同目录或父级 `mod.rs` / 同名模块文件中 `mod tests;` 前方带有 `#[cfg(test)]`。
4. **字面量剥离（`strip_literals`）**：在匹配 `crate::`、`sqlx::query`、错误码前，先将字符串、raw string（`r#*"..."#*`，按 `#` 数量配对结束符）、字符字面量与注释抹空（**保留换行**，保持行号不变），防止注释或错误提示文案误触发门禁。实现须注意：
   - 块注释按**嵌套深度**扫描（`/* /* */ */` 仅在最外层 `*/` 结束），行注释 `//` 到行尾结束；
   - **只剥离合法字符字面量**（`'x'`、`'\n'`、`'\u{...}'`、`'\''` 等单字符/转义形式），**必须保留生命周期** `'a`、`'static`；例如 `&'a crate::addon::Secret` 剥离后 `crate::addon::Secret` 必须仍可见，否则 `infrastructure -> addon` 方向门禁会因生命周期被误吞而漏检。同时注意 `'"'`、`'\''` 等包含引号的字符字面量，不能把其中的 `"` 当作普通字符串起点；
   - 块注释与 raw string 跨行时，其内部换行必须逐字符保留（非换行字符替换为空格）。

---

## 2. Rust 模块路径与 `super::` 深度解析

仅搜 `\bcrate\s*::\s*addon\s*::` 会被以下三种写法直接穿透，必须在全部方向门禁（`infrastructure ⇸ addon`、跨 Addon 单向、`domain ⇸ runtime`、`actions → runtime::handles`）中统一覆盖：

1. **相对 `super::` 链（含跨根 `base_length == 0`）**：
   - 先根据文件路径计算其相对 `src/` 的逻辑模块段 `module_parts`（例如 `src/addon/feishu/domain/mod.rs` → `["addon", "feishu", "domain"]`；`src/infrastructure/schema.rs` → `["infrastructure", "schema"]`）。
   - **内联模块加深深度**：若文件内含内联模块 `mod inner { ... }`（可多层嵌套），块内 `super::` 必须在 `module_parts` 后追加 `inner` 等内联模块段（离开 `{ ... }` 后恢复原深度）；维护作用域栈，不能只用文件路径算出的固定 `module_parts`。
   - 解析连续 `super::` 个数 `k`：`target_prefix = module_parts[:len(module_parts) - k]`，再拼上后续路径段得到规范化绝对模块路径（如在深度 3 写 `super::super::feishu::runtime` → `["addon", "feishu", "runtime"]`；**注意 `len - k == 0` 落回 crate 根 `src/` 时合法且必须继续拼接，绝不能 `if base_length < 1: continue` 跳过！**）。
   - **越界 `super::` 必须显式拒绝，禁止负切片回绕**：当 `k > len(module_parts)`（向上越过 crate 根）时，Python 的 `module_parts[:len(module_parts) - k]` 会变成负切片（如 `len=2, k=3` 得到 `module_parts[:-1]`），静默解析到错误模块；必须标记 unresolved（warn/error 或 `raise ValueError`），绝不能放行。`k == len(module_parts)` 才是合法落回 crate 根。修正写法：
     ```python
     def resolve_super_segments(module_parts: list[str], super_count: int, tail: list[str]) -> list[str]:
         if super_count < 0 or super_count > len(module_parts):
             raise ValueError(f"super:: 深度越界: depth={len(module_parts)}, k={super_count}")
         return [*module_parts[: len(module_parts) - super_count], *tail]
     ```
2. **根级花括号组**：如 `use crate::{config::X, addon::feishu::Y};` 或 `use crate::addon::feishu::{domain::A, runtime::B};`——展开 `use` 语句的花括号树为扁平完整路径列表后再统一送入方向判定器，既消除绕过，也避免把合法的 `use crate::addon::x::runtime::{handles::H};` 误报。
3. **`lib.rs` 顶层重导出检查**：若 `src/lib.rs` 执行了 `pub use addon::...::SomeType;`，其他模块写 `crate::SomeType` 即可绕过 `crate::addon` 检查；应在门禁中限制 `src/lib.rs` 的业务重导出白名单或将重导出符号纳入目标集合。

---

## 3. 前端导入路径归一化与首屏闭包扫描

1. **统一先 `resolve_frontend_specifier` 再匹配规则**：
   - 无论是 `shared / engine / features / shell` 层向检查、`features/` 禁深层 `@/engine/...`、`features/<domain>` 禁跨域导入，还是 UI 组件库棘轮，都必须先把 `./foo`、`../../engine/http/errors`、`../shared/ui/button` 按当前文件位置解析成 `@/...` 逻辑路径，再做前缀判断。
2. **多行 `import` 与 `import type` 区分**：
   - Prettier 会把长 `import { A, B } from "pkg"` 折成多行，禁止用 `[^\n]*from` 单行正则！先剥离 TS 单行/块注释（注意先跳过字符串字面量，防止 `"https://..."` 里的 `//` 把同行后续代码误当注释吞掉），再用跨行正则提取静态导入。
   - **区分运行时闭包与纯类型引用**：检查「首屏静态闭包不得引入某运行时重包（如 `@radix-ui`）」时，**排除 `import type { ... } from` 与 `export type { ... } from`**（以及 `import { type X } from` 全 type 项），因为 TS 编译期会完全擦除纯类型导入，不产生首屏 bundle 体积。
   - **副作用导入与重导出同样进入运行时闭包**：扫描运行时依赖必须同时覆盖 `import "pkg"`（无绑定副作用导入）、`export { X } from "pkg"`、`export * from "pkg"`（含 `export * as ns from "pkg"`）；它们都会在运行时加载并打包 `pkg`，只匹配 `import ... from` 会漏检。
   - **类型排除只适用于 bundle 体积/首屏闭包检查**：层向架构边界检查（`shared ← engine ← features ← shell`、`features/<domain>` 跨域隔离等）必须同时检查值导入与类型导入（含 `import type` / `export type` 及重导出），否则借类型导入即可绕过层向方向约束。

---

## 4. 存量 SQL 迁移完整性门禁（适用于保留 `migrations/` 的项目）

对使用 `migrate.rs` 手工维护迁移数组的旧项目（如 PostgreSQL 存量仓），必加一条零成本高收益检查。**禁止**用 `sql_file.name in migrate_source` 做子串判断：注释里写一句文件名即可假登记，且 `01_init.sql` 会满足 `init.sql`、`glob("*.sql")` 漏子目录、只认 `src/migrate.rs` 且缺源文件时静默返回 `[]`。正确实现要求：

1. **定位 migrate 源**：在 `src/**/migrate.rs`、`src/**/migrations.rs`、`src/**/migrate/mod.rs` 中查找（如 `src/infrastructure/migrate.rs`）；若 `migrations/**/*.sql` 存在却找不到任何 migrate 源，**必须返回 error，不得静默 `[]`**。
2. **提取真实 Rust 字符串字面量**：从 migrate 源提取普通字符串与 raw string（跳过注释、字符字面量与生命周期），**保留登记路径字符串**再比对——不能先 `strip_literals` 把字面量全抹空，否则合法登记永远匹配不到。
3. **递归扫描并精确匹配**：递归遍历 `migrations/**/*.sql`（含子目录），相对路径统一用 `/` 归一化；登记值接受**完整相对路径**（如 `sub/002_ext.sql`，允许 `migrations/` 前缀，反斜杠归一化）或**裸文件名的全目录唯一 basename**（登记值不含 `/`，如 `"002_ext.sql"`，且该 basename 在迁移目录树中唯一）。带目录的登记值必须精确匹配，不能凭 basename 放行错目录（`"wrong/init.sql"` 不得满足 `migrations/sub/init.sql`）。匹配是精确字符串比较而非子串，`01_init.sql` 天然不会满足 `init.sql`；同名 basename 出现在多个子目录时裸文件名登记失败、必须写完整相对路径；注释与字符字面量中提到的文件名不计入登记。

核心实现（`rust_string_literals` 完整扫描器、边界自测与可运行版本见 `scripts/gate_checks` 的平台入口 `.cmd` / `.ps1` / `.mac.sh` / `.linux.sh`，运行 `gate_checks --self-test`；不依赖 Python）：

```python
MIGRATE_SOURCE_GLOBS = ("src/**/migrate.rs", "src/**/migrations.rs", "src/**/migrate/mod.rs")

def check_registered_migrations(root: Path) -> list[str]:
    migrations_dir = root / "migrations"
    if not migrations_dir.is_dir():
        return []
    sql_files = sorted(
        (p for p in migrations_dir.rglob("*.sql") if p.is_file()),
        key=lambda p: p.relative_to(migrations_dir).as_posix(),
    )
    if not sql_files:
        return []

    migrate_sources = sorted({
        p for pattern in MIGRATE_SOURCE_GLOBS
        for p in root.glob(pattern)
        if p.is_file()
    })
    if not migrate_sources:
        return ["migrations/: 发现 SQL 迁移文件但找不到 migrate 源，拒绝静默返回空结果"]

    normalized = [
        literal.replace("\\", "/")
        for source in migrate_sources
        for literal in rust_string_literals(source.read_text(encoding="utf-8"))
    ]
    registered_paths = {
        lit.removeprefix("./").removeprefix("migrations/") for lit in normalized
    }
    registered_basenames = {lit for lit in normalized if "/" not in lit}
    basename_counts = Counter(p.name for p in sql_files)

    errors: list[str] = []
    for sql_file in sql_files:
        rel = sql_file.relative_to(migrations_dir).as_posix()
        if rel in registered_paths:
            continue
        if basename_counts[sql_file.name] == 1 and sql_file.name in registered_basenames:
            continue
        errors.append(
            f"migrations/{rel}: SQL 迁移文件未在 migrate 源中登记，启动时会被静默漏执行"
        )
    return errors
```

自测必须覆盖的清单：
- 仅注释提及（`// "001_init.sql"`、`/* "001_init.sql" */`）登记失败；
- `init.sql` 存在、源里只有 `"01_init.sql"` 时判未登记（子串匹配反例）；
- 子目录 `migrations/sub/002_ext.sql` 能通过唯一 basename `"002_ext.sql"` 或完整相对路径 `"sub/002_ext.sql"` 登记；带目录的登记值必须精确匹配（`"wrong/init.sql"` 不得满足 `migrations/sub/init.sql`）；同名 basename 出现在多个子目录时，裸文件名登记失败、必须完整相对路径；
- migrate 源位于 `src/infrastructure/migrate.rs`（或 `src/migrations.rs`、`src/migrate/mod.rs`）时能发现并正确解析；
- 有 `migrations/*.sql` 但无 migrate 源时返回 error（非 `[]`）。

---

## 5. 棘轮函数与双向元自测（Meta Self-Test）

1. **逐违规身份精确相等棘轮（推荐形态）**：基线保存每条违规的稳定身份 `identity = rule|path|target_or_normalized_fingerprint`：
   - `rule`：规则名（如 `infrastructure->addon`、`frontend:raw-fetch`）；
   - `path`：仓内相对路径（`/` 归一化）；
   - `target_or_normalized_fingerprint`：优先用稳定目标标记（规范化 import 模块路径、`crate::...` 符号、`METHOD /path` 路由、迁移相对路径）；取不到目标时用去掉行号并压缩空白后的代码指纹。
   - **禁止把行号写入 identity**：上方增删行会让全文件行号漂移、基线整体失配；行号仅用于报错定位。
   ```python
   def ratchet_violation_identities(
       actual: set[str], baseline: set[str], label: str
   ) -> list[str]:
       errors: list[str] = []
       for identity in sorted(actual - baseline):
           errors.append(f"{label}: 新增违规 {identity}（禁止新增）")
       for identity in sorted(baseline - actual):
           errors.append(
               f"{label}: 基线违规 {identity} 已消失，请同步收紧基线（防止残留已清理条目）"
           )
       return errors
   ```
   同文件内「删掉违规 A、新增不同违规 B」会同时产出新增与收紧两条错误，无法静默通过。
2. **逐文件计数棘轮（仅限过渡兼容，不再推荐）**：
   ```python
   def ratchet_per_file_counts(
       actual: dict[str, int], baseline: dict[str, int], label: str
   ) -> list[str]:
       errors: list[str] = []
       for path in sorted(set(actual) | set(baseline)):
           got, expected = actual.get(path, 0), baseline.get(path, 0)
           if got > expected:
               errors.append(f"{path}: {label} 数量从基线 {expected} 增至 {got}（禁止新增）")
           elif got < expected:
               errors.append(
                   f"{path}: {label} 数量已从 {expected} 降至 {got}，请同步收紧 check_architecture.py 基线常量"
               )
       return errors
   ```
   **已知盲区（反例）**：基线 `{"src/a.rs": 1}`；删除文件中唯一违规 `A`、同时新增不同违规 `B`，`actual` 仍为 `{"src/a.rs": 1}`，计数棘轮全绿放行——无法检测同文件「删 A 添 B」。仅在身份采集尚未就绪的过渡期保留，且需注释标明局限并排期切换到 `ratchet_violation_identities`。
3. **门禁双向元断言**：在 `self_test()` 末尾同时校验：
   - 所有定义的 `def check_*` 均已在主入口 `check(root)` 中实际调用（防止写了检查函数、单测也绿，却漏挂进主入口）；
   - 所有 `def check_*` 均在 `self_test()` 中被显式调用断言。
4. **`run_ci.py --self-test` 过滤串防假绿**：
   - Cargo 在 `cargo test ... some::wrong::path` 匹配到 0 条测试时默认返回 **exit code 0**！
   - 当重命名模块或搬迁 Worker 后，硬编码的测试过滤串极易静默失效。`run_ci.py --self-test` 必须按目标类型分别解析真实源文件并确认存在 `fn <test_name>`：
     - `--lib` → `src/.../{mod.rs, <name>.rs, tests.rs}`
     - `--test <target>` → `tests/<target>.rs`（及 `tests/<target>/mod.rs`）
     - `--bin <target>` → `src/bin/<target>.rs`（或 `src/main.rs`）
     - 若命令行附带 `--exact`，还须校验测试注册全名与真实模块路径前缀严格一致（防止 `pub use` 重导出别名导致编译期找得到文件、运行期 `--exact` 匹配 0 条）。
5. **元自测必须覆盖的负例**：`self_test()` 除正例外至少显式断言：
   - **迁移登记子串反例**：源里只有 `"01_init.sql"` 时 `init.sql` 必须报未登记；仅注释/字符字面量出现文件名也必须报未登记；带目录错误路径 `"wrong/init.sql"` 不得满足 `migrations/sub/init.sql`；有 SQL 缺 migrate 源必须报 error 而非 `[]`；
   - **同文件替换反例**：用身份棘轮构造同 path「删 `A` 增 `B`」，必须同时产出「新增」与「收紧」两条错误（只断言计数不变会假绿）；
   - **生命周期/字符字面量反例**：`&'a crate::addon::Secret` 剥离后路径仍在；`'"'`、`'\''` 不得吞掉后续代码；`r##"..."##` 内出现 `"#` 不得提前结束；
   - **`super::` 越界反例**：`k > len(module_parts)` 必须抛错/报 unresolved，不能因 Python 负切片回绕解析到其它模块；`k == len(module_parts)` 必须合法落到 crate 根。
