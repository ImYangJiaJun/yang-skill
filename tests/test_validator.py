"""validate-skills.py 的回归测试（仅依赖标准库 unittest）。"""

from __future__ import annotations

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
VALIDATOR_PATH = REPO_ROOT / "scripts" / "validate-skills.py"

SPEC = importlib.util.spec_from_file_location("validate_skills", VALIDATOR_PATH)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError(f"无法加载校验脚本: {VALIDATOR_PATH}")
validator = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = validator
SPEC.loader.exec_module(validator)

VALID_DESCRIPTION = "Use when validating skill fixtures in unit tests."


def write_skill(
    root: Path,
    name: str = "demo-skill",
    *,
    frontmatter: str | None = None,
    body: str = "# Demo\n",
    files: dict[str, str] | None = None,
    bom: bool = False,
) -> Path:
    skill_dir = root / "skills" / name
    skill_dir.mkdir(parents=True, exist_ok=True)
    front = (
        frontmatter
        if frontmatter is not None
        else f"name: {name}\ndescription: {VALID_DESCRIPTION}\n"
    )
    content = f"---\n{front}---\n{body}"
    skill_md = skill_dir / "SKILL.md"
    if bom:
        skill_md.write_text(content, encoding="utf-8-sig")
    else:
        skill_md.write_text(content, encoding="utf-8")
    for rel_path, value in (files or {}).items():
        target = skill_dir / rel_path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(value, encoding="utf-8")
    return skill_dir


class FrontmatterParserTests(unittest.TestCase):
    def test_nested_metadata_does_not_override_top_level_fields(self) -> None:
        text = """---
name: demo-skill
description: Use when checking top-level fields.
metadata:
  name: shadow-name
  description: shadow description
  short-description: 简短说明
---
# body
"""
        parsed = validator.parse_frontmatter(text)
        self.assertIsNotNone(parsed)
        assert parsed is not None
        self.assertEqual(parsed["name"], "demo-skill")
        self.assertEqual(parsed["description"], "Use when checking top-level fields.")
        self.assertEqual(
            parsed["metadata"],
            {
                "name": "shadow-name",
                "description": "shadow description",
                "short-description": "简短说明",
            },
        )

    def test_block_scalars_fold_and_strip(self) -> None:
        text = """---
name: demo-skill
description: >
  Use when handling
  architecture debt.

  Keep concise.
license: |
  MIT
  Apache
allowed-tools: |-
  Bash
  Read
metadata:
  note: >-
    one
    two
---
"""
        parsed = validator.parse_frontmatter(text)
        self.assertIsNotNone(parsed)
        assert parsed is not None
        self.assertEqual(
            parsed["description"],
            "Use when handling architecture debt.\nKeep concise.\n",
        )
        self.assertEqual(parsed["license"], "MIT\nApache\n")
        self.assertEqual(parsed["allowed-tools"], "Bash\nRead")
        self.assertEqual(parsed["metadata"], {"note": "one two"})

    def test_quoted_values_with_colons_and_inner_quotes(self) -> None:
        text = """---
name: "demo-skill"
description: 'Use when parsing: quoted: colons'
metadata:
  note: "ends with single quote'"
  single: 'ends with double quote"'
  wrapped: "'kept inner quotes'"
---
"""
        parsed = validator.parse_frontmatter(text)
        self.assertIsNotNone(parsed)
        assert parsed is not None
        self.assertEqual(parsed["name"], "demo-skill")
        self.assertEqual(parsed["description"], "Use when parsing: quoted: colons")
        self.assertEqual(
            parsed["metadata"],
            {
                "note": "ends with single quote'",
                "single": 'ends with double quote"',
                "wrapped": "'kept inner quotes'",
            },
        )

    def test_bom_and_closing_delimiter_at_eof_without_newline(self) -> None:
        text = (
            "\ufeff---\n"
            "name: demo-skill\n"
            "description: Use when BOM is present.\n"
            "---"
        )
        parsed = validator.parse_frontmatter(text)
        self.assertIsNotNone(parsed)
        assert parsed is not None
        self.assertEqual(parsed["name"], "demo-skill")
        parts = validator.split_frontmatter(text)
        self.assertIsNotNone(parts)
        assert parts is not None
        self.assertEqual(parts[1], "")

    def test_malformed_frontmatter_returns_none(self) -> None:
        self.assertIsNone(
            validator.parse_frontmatter(
                "---\ndescription: unquoted: colon\n---\nbody\n"
            )
        )
        self.assertIsNone(
            validator.parse_frontmatter(
                "---\nname: demo-skill\ndescription: Use when open.\n"
            )
        )


class ValidatorTests(unittest.TestCase):
    def make_root(self) -> Path:
        temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(temp_dir.cleanup)
        root = Path(temp_dir.name) / "repo"
        (root / "skills").mkdir(parents=True)
        return root

    def test_valid_skill_passes_without_errors_or_warnings(self) -> None:
        root = self.make_root()
        write_skill(root)
        errors, warnings = validator.validate_root(root)
        self.assertEqual(errors, [])
        self.assertEqual(warnings, [])

    def test_bom_file_with_eof_closing_delimiter_is_accepted(self) -> None:
        root = self.make_root()
        skill_dir = root / "skills" / "bom-skill"
        skill_dir.mkdir(parents=True)
        content = (
            "---\n"
            "name: bom-skill\n"
            "description: Use when file has BOM and EOF closing delimiter.\n"
            "---"
        )
        (skill_dir / "SKILL.md").write_bytes(b"\xef\xbb\xbf" + content.encode("utf-8"))
        errors, warnings = validator.validate_root(root)
        self.assertEqual(errors, [])
        self.assertEqual(warnings, [])

    def test_name_trailing_hyphen_is_rejected(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            name="demo-skill",
            frontmatter=(
                "name: foo-\n"
                f"description: {VALID_DESCRIPTION}\n"
            ),
        )
        errors, _ = validator.validate_root(root)
        self.assertTrue(any("foo-" in error for error in errors), errors)

    def test_name_mismatch_is_error(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            name="demo-skill",
            frontmatter=(
                "name: other-skill\n"
                f"description: {VALID_DESCRIPTION}\n"
            ),
        )
        errors, warnings = validator.validate_root(root)
        self.assertTrue(any("不一致" in error for error in errors), errors)
        self.assertFalse(any("不一致" in warning for warning in warnings), warnings)

    def test_description_length_limits(self) -> None:
        cases = (
            (500, False, False),
            (501, False, True),
            (1024, False, True),
            (1025, True, True),
        )
        for length, expect_error, expect_warning in cases:
            with self.subTest(length=length):
                root = self.make_root()
                description = "Use when " + "a" * (length - len("Use when "))
                write_skill(
                    root,
                    frontmatter=(
                        "name: demo-skill\n"
                        f"description: {description}\n"
                    ),
                )
                errors, warnings = validator.validate_root(root)
                self.assertEqual(
                    any("1024" in error for error in errors), expect_error, errors
                )
                self.assertEqual(
                    any("500" in warning for warning in warnings),
                    expect_warning,
                    warnings,
                )

    def test_description_banned_prefix_and_angle_brackets(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            frontmatter=(
                "name: demo-skill\n"
                "description: Plain description with <tag> and step 1 wording.\n"
            ),
        )
        errors, warnings = validator.validate_root(root)
        self.assertTrue(any("<" in error or ">" in error for error in errors), errors)
        self.assertTrue(any("开头" in warning for warning in warnings), warnings)
        self.assertTrue(any("step 1" in warning for warning in warnings), warnings)

    def test_unknown_frontmatter_key_is_error(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            frontmatter=(
                "name: demo-skill\n"
                f"description: {VALID_DESCRIPTION}\n"
                "owner: nobody\n"
            ),
        )
        errors, _ = validator.validate_root(root)
        self.assertTrue(any("owner" in error for error in errors), errors)

    def test_metadata_must_be_mapping(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            frontmatter=(
                "name: demo-skill\n"
                f"description: {VALID_DESCRIPTION}\n"
                "metadata: not-a-map\n"
            ),
        )
        errors, _ = validator.validate_root(root)
        self.assertTrue(any("metadata" in error for error in errors), errors)

    def test_empty_metadata_block_is_error(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            frontmatter=(
                "name: demo-skill\n"
                f"description: {VALID_DESCRIPTION}\n"
                "metadata:\n"
            ),
        )
        errors, _ = validator.validate_root(root)
        self.assertTrue(any("metadata" in error for error in errors), errors)

        explicit_empty = self.make_root()
        write_skill(
            explicit_empty,
            frontmatter=(
                "name: demo-skill\n"
                f"description: {VALID_DESCRIPTION}\n"
                "metadata: {}\n"
            ),
        )
        explicit_errors, explicit_warnings = validator.validate_root(explicit_empty)
        self.assertEqual(explicit_errors, [])
        self.assertEqual(explicit_warnings, [])

    def test_flow_collection_description_is_error(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            frontmatter=(
                "name: demo-skill\n"
                "description: [Use when checking flow collection]\n"
            ),
        )
        errors, _ = validator.validate_root(root)
        self.assertTrue(
            any("description" in error and "字符串" in error for error in errors),
            errors,
        )

    def test_non_string_metadata_value_warns(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            frontmatter=(
                "name: demo-skill\n"
                f"description: {VALID_DESCRIPTION}\n"
                "metadata:\n"
                "  count: 3\n"
            ),
        )
        errors, warnings = validator.validate_root(root)
        self.assertEqual(errors, [])
        self.assertTrue(
            any("metadata.count" in warning for warning in warnings), warnings
        )

    def test_compatibility_over_500_is_error(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            frontmatter=(
                "name: demo-skill\n"
                f"description: {VALID_DESCRIPTION}\n"
                f"compatibility: {'x' * 501}\n"
            ),
        )
        errors, _ = validator.validate_root(root)
        self.assertTrue(any("compatibility" in error for error in errors), errors)

    def test_body_line_limit_excludes_frontmatter(self) -> None:
        cases = ((500, False), (501, True))
        for line_count, expect_warning in cases:
            with self.subTest(line_count=line_count):
                root = self.make_root()
                body = "\n".join(f"line {i}" for i in range(line_count)) + "\n"
                write_skill(root, body=body)
                errors, warnings = validator.validate_root(root)
                self.assertEqual(errors, [])
                line_warnings = [
                    warning for warning in warnings if "正文" in warning
                ]
                self.assertEqual(bool(line_warnings), expect_warning, warnings)
                if expect_warning:
                    self.assertTrue(
                        any(str(line_count) in warning for warning in line_warnings),
                        line_warnings,
                    )

    def test_missing_reference_is_error(self) -> None:
        root = self.make_root()
        write_skill(root, body="# Demo\n\n[missing](references/missing.md)\n")
        errors, _ = validator.validate_root(root)
        self.assertTrue(
            any(
                "references/missing.md" in error and "不存在" in error
                for error in errors
            ),
            errors,
        )

    def test_path_traversal_reference_is_error(self) -> None:
        root = self.make_root()
        write_skill(root, body="# Demo\n\n[outside](../outside.md)\n")
        (root / "skills" / "outside.md").write_text("# Outside\n", encoding="utf-8")
        errors, _ = validator.validate_root(root)
        self.assertTrue(any("超出" in error for error in errors), errors)

    def test_internal_parent_reference_is_allowed(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            body="# Demo\n\n[guide](references/../references/guide.md)\n",
            files={"references/guide.md": "# Guide\n"},
        )
        errors, warnings = validator.validate_root(root)
        self.assertEqual(errors, [])
        self.assertEqual(warnings, [])

    def test_directory_reference_is_error(self) -> None:
        root = self.make_root()
        skill_dir = write_skill(root, body="# Demo\n\n[dir](references)\n")
        (skill_dir / "references").mkdir()
        errors, _ = validator.validate_root(root)
        self.assertTrue(
            any("references" in error and "不存在" in error for error in errors),
            errors,
        )

    def test_links_in_code_fence_and_inline_code_are_ignored(self) -> None:
        root = self.make_root()
        body = """# Demo

```markdown
[missing](references/missing.md)
```

Inline `[missing-inline](references/missing-inline.md)` is ignored.

[ok](references/guide.md)
"""
        write_skill(
            root,
            body=body,
            files={"references/guide.md": "# Guide\n"},
        )
        errors, warnings = validator.validate_root(root)
        self.assertEqual(errors, [])
        self.assertEqual(warnings, [])

    def test_links_in_nested_markdown_are_checked(self) -> None:
        root = self.make_root()
        write_skill(
            root,
            files={"references/guide.md": "# Guide\n\n[bad](missing.md)\n"},
        )
        errors, _ = validator.validate_root(root)
        self.assertTrue(
            any("references/guide.md" in error and "missing.md" in error for error in errors),
            errors,
        )

    def test_invalid_json_file_is_error(self) -> None:
        root = self.make_root()
        write_skill(root, files={"data.json": "{invalid"})
        errors, _ = validator.validate_root(root)
        self.assertTrue(
            any("JSON" in error and "data.json" in error for error in errors),
            errors,
        )

    def test_non_text_extension_warns(self) -> None:
        root = self.make_root()
        write_skill(root, files={"assets/logo.png": "not-really-a-png"})
        errors, warnings = validator.validate_root(root)
        self.assertEqual(errors, [])
        self.assertTrue(
            any("非文本" in warning and "logo.png" in warning for warning in warnings),
            warnings,
        )

    def test_plugin_version_mismatch_warns_when_manifests_present(self) -> None:
        root = self.make_root()
        write_skill(root)
        plugin_dir = root / ".claude-plugin"
        plugin_dir.mkdir()
        (plugin_dir / "plugin.json").write_text(
            json.dumps({"name": "yang-skill", "version": "1.0.0"}),
            encoding="utf-8",
        )
        (plugin_dir / "marketplace.json").write_text(
            json.dumps(
                {
                    "name": "yang-skill",
                    "plugins": [
                        {
                            "name": "yang-skill",
                            "version": "1.0.1",
                            "source": "./",
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        errors, warnings = validator.validate_root(root)
        self.assertEqual(errors, [])
        self.assertTrue(
            any(
                "version" in warning and "1.0.1" in warning
                for warning in warnings
            ),
            warnings,
        )

    def test_plugin_manifest_requires_semver_and_matching_plugin(self) -> None:
        root = self.make_root()
        write_skill(root)
        plugin_dir = root / ".claude-plugin"
        plugin_dir.mkdir()
        (plugin_dir / "plugin.json").write_text(
            json.dumps({"name": "yang-skill", "version": "1.0"}),
            encoding="utf-8",
        )
        (plugin_dir / "marketplace.json").write_text(
            json.dumps({"plugins": [{"name": "other-plugin"}]}),
            encoding="utf-8",
        )
        errors, _ = validator.validate_root(root)
        self.assertTrue(any("semver" in error for error in errors), errors)
        self.assertTrue(
            any("缺少" in error and "yang-skill" in error for error in errors),
            errors,
        )

    def test_plugin_semver_accepts_prerelease_and_build_metadata(self) -> None:
        root = self.make_root()
        write_skill(root)
        plugin_dir = root / ".claude-plugin"
        plugin_dir.mkdir()
        (plugin_dir / "plugin.json").write_text(
            json.dumps({"name": "yang-skill", "version": "1.0.0-alpha.1+build.5"}),
            encoding="utf-8",
        )
        errors, _ = validator.validate_root(root)
        self.assertEqual(errors, [])

    def test_plugin_semver_rejects_leading_zero_and_empty_prerelease_ident(self) -> None:
        for bad_version in ("01.2.3", "1.0.0-alpha..1"):
            root = self.make_root()
            write_skill(root)
            plugin_dir = root / ".claude-plugin"
            plugin_dir.mkdir()
            (plugin_dir / "plugin.json").write_text(
                json.dumps({"name": "yang-skill", "version": bad_version}),
                encoding="utf-8",
            )
            errors, _ = validator.validate_root(root)
            self.assertTrue(
                any("semver" in error for error in errors),
                (bad_version, errors),
            )

    def test_rust_source_files_are_text(self) -> None:
        root = self.make_root()
        write_skill(root, files={"scripts/example.rs": "fn main() {}\n"})
        errors, warnings = validator.validate_root(root)
        self.assertEqual(errors, [])
        self.assertFalse(
            any("非文本" in warning for warning in warnings),
            warnings,
        )


if __name__ == "__main__":
    unittest.main()
