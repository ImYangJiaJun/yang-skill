# 架构门禁编写与防绕过模式手册（`check_architecture.py` & `run_ci.py`）

编写或移植 `scripts/check_architecture.py` 与 `scripts/run_ci.py` 时加载本文件。以下模式均来自多轮对抗审查沉淀，专门堵死正则扫描器常见漏检与假绿陷阱。

---

## 1. Rust 生产代码精确提取（`production_source`）

直接在原始 `.rs` 文本上 `split("#[cfg(test)]")[0]` 会导致行中出现单个 `#[cfg(test)]` 辅助函数时**把其后的全部生产代码截断漏检**。必须满足以下四条：

1. **支持嵌套块注释**：Rust 块注释原生支持嵌套（`/* outer /* inner */ still comment */`）。用 `source.find("*/")` 会在首个 `*/` 提前结束，使注释内的 `#![cfg(test)]` 暴露并让整份生产文件逃逸门禁。扫描块注释必须维护 `depth` 计数器（遇 `/*` 加 1，遇 `*/` 减 1 直至 0）。
2. **行内 `#[cfg(test)]` 单项剥离且保行号**：定位 `#[cfg(test)]`（含后续叠加属性 `#[allow(...)]`），识别其修饰的单个 item（`fn`/`const [unsafe] [extern] fn`、`mod { ... }`、`mod name;`、`struct`/`enum`/`use`/`const`），将其非换行字符替换为空格（`_blank_span`），保证剥离前后总行数 100% 一致。
   - **防越界吞生产代码**：当 `#[cfg(test)]` 标在 `struct` 末尾字段或 `enum` 末尾变体（无尾逗号，如 `enum E { A, #[cfg(test)] B }`）时，向后找 `,` / `;` / `{` 若先遇到使括号深度小于 0 的闭合 `}`，必须立即停在该 `}` 之前，严禁跨出外层类型块吞掉后续生产函数！
3. **`tests.rs` 豁免必须核验父模块声明**：不能仅凭 `path.name == "tests.rs"` 无条件返回空串（若父 `mod.rs` 漏写 `#[cfg(test)]` 直接写 `mod tests;`，该文件会编进生产二进制却逃过所有门禁）。应同时检查同目录或父级 `mod.rs` / 同名模块文件中 `mod tests;` 前方带有 `#[cfg(test)]`。
4. **字面量剥离（`strip_literals`）**：在匹配 `crate::`、`sqlx::query`、错误码前，先将字符串、raw string（`r#"..."#`）、字符字面量与注释抹空（保留换行），防止注释或错误提示文案误触发门禁。

---

## 2. Rust 模块路径与 `super::` 深度解析

仅搜 `\bcrate\s*::\s*addon\s*::` 会被以下三种写法直接穿透，必须在全部方向门禁（`infrastructure ⇸ addon`、跨 Addon 单向、`domain ⇸ runtime`、`actions → runtime::handles`）中统一覆盖：

1. **相对 `super::` 链（含跨根 `base_length == 0`）**：
   - 先根据文件路径计算其相对 `src/` 的逻辑模块段 `module_parts`（例如 `src/addon/feishu/domain/mod.rs` → `["addon", "feishu", "domain"]`；`src/infrastructure/schema.rs` → `["infrastructure", "schema"]`）。
   - 解析连续 `super::` 个数 `k`：`target_prefix = module_parts[:len(module_parts) - k]`，再拼上后续路径段得到规范化绝对模块路径（如在深度 3 写 `super::super::feishu::runtime` → `["addon", "feishu", "runtime"]`；**注意 `len - k == 0` 落回 crate 根 `src/` 时合法且必须继续拼接，绝不能 `if base_length < 1: continue` 跳过！**）。
2. **根级花括号组**：如 `use crate::{config::X, addon::feishu::Y};` 或 `use crate::addon::feishu::{domain::A, runtime::B};`——展开 `use` 语句的花括号树为扁平完整路径列表后再统一送入方向判定器，既消除绕过，也避免把合法的 `use crate::addon::x::runtime::{handles::H};` 误报。
3. **`lib.rs` 顶层重导出检查**：若 `src/lib.rs` 执行了 `pub use addon::...::SomeType;`，其他模块写 `crate::SomeType` 即可绕过 `crate::addon` 检查；应在门禁中限制 `src/lib.rs` 的业务重导出白名单或将重导出符号纳入目标集合。

---

## 3. 前端导入路径归一化与首屏闭包扫描

1. **统一先 `resolve_frontend_specifier` 再匹配规则**：
   - 无论是 `shared / engine / features / shell` 层向检查、`features/` 禁深层 `@/engine/...`、`features/<domain>` 禁跨域导入，还是 UI 组件库棘轮，都必须先把 `./foo`、`../../engine/http/errors`、`../shared/ui/button` 按当前文件位置解析成 `@/...` 逻辑路径，再做前缀判断。
2. **多行 `import` 与 `import type` 区分**：
   - Prettier 会把长 `import { A, B } from "pkg"` 折成多行，禁止用 `[^\n]*from` 单行正则！先剥离 TS 单行/块注释（注意先跳过字符串字面量，防止 `"https://..."` 里的 `//` 把同行后续代码误当注释吞掉），再用跨行正则提取静态导入。
   - **区分运行时闭包与纯类型引用**：检查「首屏静态闭包不得引入某运行时重包（如 `@radix-ui`）」时，**排除 `import type { ... } from` 与 `export type { ... } from`**（以及 `import { type X } from` 全 type 项），因为 TS 编译期会完全擦除纯类型导入，不产生首屏 bundle 体积。层向架构边界检查则可同时约束值导入与类型导入。

---

## 4. 存量 SQL 迁移完整性门禁（适用于保留 `migrations/` 的项目）

对使用 `src/migrate.rs` 手工维护迁移数组的旧项目（如 PostgreSQL 存量仓），必加一条零成本高收益检查：

```python
def check_registered_migrations(root: Path) -> list[str]:
    migrations_dir = root / "migrations"
    migrate_rs = root / "src" / "migrate.rs"
    if not (migrations_dir.is_dir() and migrate_rs.is_file()):
        return []
    migrate_source = migrate_rs.read_text(encoding="utf-8")
    errors = []
    for sql_file in sorted(migrations_dir.glob("*.sql")):
        if sql_file.name not in migrate_source:
            errors.append(
                f"migrations/{sql_file.name}: SQL 迁移文件未在 src/migrate.rs 中登记，启动时会被静默漏执行"
            )
    return errors
```

---

## 5. 棘轮函数与双向元自测（Meta Self-Test）

1. **逐文件精确相等棘轮（推荐形态）**：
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
2. **门禁双向元断言**：在 `self_test()` 末尾同时校验：
   - 所有定义的 `def check_*` 均已在主入口 `check(root)` 中实际调用（防止写了检查函数、单测也绿，却漏挂进主入口）；
   - 所有 `def check_*` 均在 `self_test()` 中被显式调用断言。
3. **`run_ci.py --self-test` 过滤串防假绿**：
   - Cargo 在 `cargo test ... some::wrong::path` 匹配到 0 条测试时默认返回 **exit code 0**！
   - 当重命名模块或搬迁 Worker 后，硬编码的测试过滤串极易静默失效。`run_ci.py --self-test` 必须按目标类型分别解析真实源文件并确认存在 `fn <test_name>`：
     - `--lib` → `src/.../{mod.rs, <name>.rs, tests.rs}`
     - `--test <target>` → `tests/<target>.rs`（及 `tests/<target>/mod.rs`）
     - `--bin <target>` → `src/bin/<target>.rs`（或 `src/main.rs`）
     - 若命令行附带 `--exact`，还须校验测试注册全名与真实模块路径前缀严格一致（防止 `pub use` 重导出别名导致编译期找得到文件、运行期 `--exact` 匹配 0 条）。
