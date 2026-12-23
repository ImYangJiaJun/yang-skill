"""tests/test_gate_checks.py — gate_checks 参考实现的 stdlib unittest。"""

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT_PATH = (
    REPO_ROOT / "skills" / "yang-system-architecture" / "scripts" / "gate_checks.py"
)

# 避免在 skill 目录生成 __pycache__（validate-skills.py 会将其视为非文本资源告警）。
_prev_dont_write_bytecode = sys.dont_write_bytecode
sys.dont_write_bytecode = True
try:
    _spec = importlib.util.spec_from_file_location("gate_checks", SCRIPT_PATH)
    assert _spec is not None and _spec.loader is not None
    gate_checks = importlib.util.module_from_spec(_spec)
    sys.modules[_spec.name] = gate_checks
    _spec.loader.exec_module(gate_checks)
finally:
    sys.dont_write_bytecode = _prev_dont_write_bytecode


class GateChecksTest(unittest.TestCase):
    def _write(self, root: Path, rel: str, content: str = "") -> None:
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    def test_rust_literals_and_strip(self) -> None:
        src = r'''
// "line_comment.sql"
/* outer "block_comment.sql" /* inner "nested_comment.sql" */ still */
const A: &str = "normal \"escaped\" \\ \u{4E2D}";
const B: &str = r#"raw "quoted" // not comment /* nope */"#;
const C: &[u8] = br##"raw bytes "# still"##;
const D: char = '"';
const E: char = '\'';
fn f<'a>(x: &'a crate::addon::Secret) {}
'''
        self.assertEqual(
            gate_checks.rust_string_literals(src),
            [
                'normal "escaped" \\ 中',
                'raw "quoted" // not comment /* nope */',
                'raw bytes "# still',
            ],
        )
        stripped = gate_checks.strip_literals(src)
        self.assertEqual(len(stripped), len(src))
        self.assertEqual(stripped.count("\n"), src.count("\n"))
        self.assertIn("&'a crate::addon::Secret", stripped)
        self.assertNotIn("line_comment.sql", stripped)
        self.assertNotIn("nested_comment.sql", stripped)
        self.assertNotIn("raw bytes", stripped)

        self.assertIn(
            "crate::addon::X",
            gate_checks.strip_literals("let q = '\"'; let p = crate::addon::X;"),
        )
        self.assertIn(
            "crate::addon::X",
            gate_checks.strip_literals("let q = '\\''; let p = crate::addon::X;"),
        )
        self.assertEqual(
            gate_checks.rust_string_literals(
                '/* "gone" /* "gone2" */ "gone3" */ let s = "https://x/y // ok";'
            ),
            ["https://x/y // ok"],
        )
        self.assertEqual(
            gate_checks.rust_string_literals('let a = r#"x"#; let b = r##"y"# z"##;'),
            ["x", 'y"# z'],
        )

    def test_resolve_super_segments(self) -> None:
        self.assertEqual(
            gate_checks.resolve_super_segments(
                ["addon", "feishu", "domain"], 2, ["feishu", "runtime"]
            ),
            ["addon", "feishu", "runtime"],
        )
        self.assertEqual(
            gate_checks.resolve_super_segments(
                ["infrastructure", "schema"], 2, ["addon", "x"]
            ),
            ["addon", "x"],
        )
        with self.assertRaises(ValueError):
            gate_checks.resolve_super_segments(
                ["infrastructure", "schema"], 3, ["addon"]
            )

    def test_ratchet_identities_detect_same_file_replacement(self) -> None:
        identity_a = "infra->addon|src/infrastructure/a.rs|crate::addon::A"
        identity_b = "infra->addon|src/infrastructure/a.rs|crate::addon::B"
        self.assertEqual(
            gate_checks.ratchet_violation_identities(
                {identity_a}, {identity_a}, "infra"
            ),
            [],
        )
        replaced = gate_checks.ratchet_violation_identities(
            {identity_b}, {identity_a}, "infra"
        )
        self.assertEqual(len(replaced), 2)
        self.assertTrue(any("新增" in err and identity_b in err for err in replaced))
        self.assertTrue(any("收紧" in err and identity_a in err for err in replaced))

    def test_migrations_comment_only_and_substring_fail(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(root, "migrations/init.sql", "SELECT 1;")
            self._write(
                root,
                "src/migrate.rs",
                '// "init.sql"\n/* "init.sql" */\n'
                'const S: &str = "01_init.sql";\n',
            )
            errors = gate_checks.check_registered_migrations(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("migrations/init.sql", errors[0])

    def test_migrations_recursive_and_nested_source(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(root, "migrations/001_init.sql", "SELECT 1;")
            self._write(root, "migrations/sub/002_ext.sql", "SELECT 2;")
            self._write(
                root,
                "src/infrastructure/migrate.rs",
                'const A: &str = r#"001_init.sql"#;\n'
                'const B: &str = "sub/002_ext.sql";\n',
            )
            self.assertEqual(gate_checks.check_registered_migrations(root), [])

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(root, "migrations/sub/002_ext.sql", "SELECT 2;")
            self._write(
                root,
                "src/infrastructure/migrate.rs",
                'const B: &str = "002_ext.sql";',
            )
            self.assertEqual(gate_checks.check_registered_migrations(root), [])

    def test_migrations_directory_mismatch_not_accepted(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(root, "migrations/sub/init.sql", "SELECT 1;")
            self._write(
                root, "src/migrate.rs", 'const S: &str = "wrong/init.sql";'
            )
            errors = gate_checks.check_registered_migrations(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("sub/init.sql", errors[0])
            self._write(root, "src/migrate.rs", 'const S: &str = "sub/init.sql";')
            self.assertEqual(gate_checks.check_registered_migrations(root), [])

    def test_migrations_missing_source_errors(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(root, "migrations/001_init.sql", "SELECT 1;")
            errors = gate_checks.check_registered_migrations(root)
            self.assertGreater(len(errors), 0)
            self.assertIn("migrate", errors[0])

    def test_self_test(self) -> None:
        gate_checks.self_test()


if __name__ == "__main__":
    unittest.main()
