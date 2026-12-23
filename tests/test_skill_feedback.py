"""tests/test_skill_feedback.py — skill_feedback 自反馈脚本的 stdlib unittest。"""

import contextlib
import importlib.util
import io
import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT_PATH = (
    REPO_ROOT
    / "skills"
    / "yang-system-architecture"
    / "scripts"
    / "skill_feedback.py"
)

# 避免在 skill 目录生成 __pycache__（validate-skills.py 会将其视为非文本资源告警）。
_prev_dont_write_bytecode = sys.dont_write_bytecode
sys.dont_write_bytecode = True
try:
    _spec = importlib.util.spec_from_file_location("skill_feedback", SCRIPT_PATH)
    assert _spec is not None and _spec.loader is not None
    skill_feedback = importlib.util.module_from_spec(_spec)
    sys.modules[_spec.name] = skill_feedback
    _spec.loader.exec_module(skill_feedback)
finally:
    sys.dont_write_bytecode = _prev_dont_write_bytecode


class SkillFeedbackTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name) / "feedback-home"
        self._env = mock.patch.dict(
            os.environ,
            {"YANG_SKILL_FEEDBACK_HOME": str(self.home)},
            clear=False,
        )
        self._env.start()
        self.addCleanup(self._env.stop)

    def _run_main(self, argv: list[str], stdin_text: str | None = None) -> tuple[int, str, str]:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with (
            mock.patch.object(sys, "stdin", io.StringIO(stdin_text or "")),
            contextlib.redirect_stdout(stdout),
            contextlib.redirect_stderr(stderr),
        ):
            code = skill_feedback.main(argv)
        return code, stdout.getvalue(), stderr.getvalue()

    def _write_config(self, **overrides: object) -> Path:
        config = {
            "repo": skill_feedback.DEFAULT_REPO,
            "auto_submit": True,
            "consent_at": "2026-01-01T00:00:00+00:00",
            "max_issues_per_day": 10,
        }
        config.update(overrides)
        path = skill_feedback._config_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(config, ensure_ascii=False), encoding="utf-8")
        return path

    def _records(self) -> dict:
        path = skill_feedback._records_path()
        if not path.exists():
            return {}
        return json.loads(path.read_text(encoding="utf-8"))

    def _records_text(self) -> str:
        return skill_feedback._records_path().read_text(encoding="utf-8")

    def _completed(
        self, returncode: int = 0, stdout: str = "", stderr: str = ""
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.CompletedProcess(
            args=["gh"], returncode=returncode, stdout=stdout, stderr=stderr
        )

    def _make_gh(
        self,
        *,
        issues: list[dict] | None = None,
        create_url: str = "https://github.com/ImYangJiaJun/yang-skill/issues/101",
        list_response: subprocess.CompletedProcess[str] | None = None,
        create_response: subprocess.CompletedProcess[str] | None = None,
    ):
        calls: list[dict] = []

        def fake_run(args, *, stdin_text=None, timeout=20):
            calls.append(
                {"args": list(args), "stdin": stdin_text, "timeout": timeout}
            )
            if args[:2] == ["issue", "list"]:
                if list_response is not None:
                    return list_response
                return self._completed(
                    0, json.dumps(issues or [], ensure_ascii=False)
                )
            if args[:2] == ["issue", "create"]:
                if create_response is not None:
                    return create_response
                return self._completed(0, create_url + "\n")
            raise AssertionError(f"unexpected gh args: {args}")

        return fake_run, calls

    def _assert_no_gh(self) -> tuple[mock.MagicMock, mock.MagicMock]:
        available = mock.patch.object(
            skill_feedback,
            "_gh_available",
            side_effect=AssertionError("gh availability must not be checked"),
        )
        run = mock.patch.object(
            skill_feedback,
            "_gh_run",
            side_effect=AssertionError("gh must not be called"),
        )
        return available, run

    # ------------------------------------------------------------------ sanitize

    def test_sanitize_text_redacts_paths_secrets_and_project_name(self) -> None:
        cwd = Path(self._tmp.name) / "MySecretProject"
        raw = "\n".join(
            [
                r"C:\Users\alice\proj\.env",
                "/home/alice/proj/file.py",
                "/Users/alice/file",
                "/root/.ssh/id_rsa",
                "/tmp/leak.txt /workspace/app /mnt/data /var/log/x /opt/app",
                r"\\fileserver\share\secret.txt",
                "~/.ssh/id_rsa",
                "~alice/secret.txt",
                "https://alice:hunter2@example.com/repo",
                "ghp_1234567890abcdefghijklmnopqrstuvwxyz",
                "github_pat_11ABCDEFG_1234567890abcdefghij",
                "AKIAIOSFODNN7EXAMPLE",
                "sk-1234567890abcdef",
                "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijklmnop",
                "Authorization: Bearer abc.def.ghi",
                'password=hunter2 token: abc123 api_key = "xyz 123" '
                "access_key=AKIAZZZZZZZZZZZZZZZZ",
                "alice@example.com",
                f"{cwd}/src/private.py",
                "MySecretProject is the target name",
            ]
        )
        cleaned = skill_feedback.sanitize_text(raw, cwd=cwd)
        hidden_values = [
            "alice",
            "hunter2",
            "ghp_1234567890",
            "github_pat_",
            "AKIAIOSFODNN7EXAMPLE",
            "AKIAZZZZZZZZZZZZZZZZ",
            "sk-1234567890",
            "eyJhbGci",
            "abc.def.ghi",
            "abc123",
            "xyz 123",
            "alice@example.com",
            "alice@example",
            "C:\\Users",
            "/home/",
            "/Users/",
            "/root/",
            "/tmp/",
            "/workspace/",
            "/mnt/",
            "/var/",
            "/opt/",
            "fileserver",
            "~/.ssh",
            "~alice",
            "MySecretProject",
            "private.py",
        ]
        for hidden in hidden_values:
            self.assertNotIn(hidden, cleaned, msg=f"未脱敏: {hidden}")
        self.assertIn("[REDACTED]", cleaned)

    def test_sanitize_text_redacts_env_assignments_cjk_spaces_and_url_paths(self) -> None:
        cases = {
            "DB_PASSWORD=hunter2": ("hunter2",),
            "GITHUB_TOKEN=abc123": ("abc123",),
            "配置password=hunter2": ("hunter2",),
            "错误路径/home/alice/secret.txt": ("alice", "secret.txt"),
            r"open C:\Users\alice\My Project\secret.txt": ("alice", "secret.txt", "My Project"),
            "see https://example.com/home/alice/secret/file.py": ("alice", "file.py"),
        }
        for raw, hidden_values in cases.items():
            cleaned = skill_feedback.sanitize_text(raw)
            for hidden in hidden_values:
                self.assertNotIn(hidden, cleaned, msg=f"{raw!r} 未脱敏: {hidden}")
            self.assertIn("[REDACTED]", cleaned, msg=raw)

    # -------------------------------------------------------------- evidence/input

    def test_evidence_normalization_and_rejection(self) -> None:
        expected_path = (
            "skills/yang-system-architecture/references/gate-patterns.md:54"
        )
        self.assertEqual(
            skill_feedback.normalize_evidence(
                r"skills\yang-system-architecture\references\gate-patterns.md:54"
            ),
            expected_path,
        )
        self.assertEqual(
            skill_feedback.normalize_evidence("skills/x.md:12-20"),
            "skills/x.md:12-20",
        )
        self.assertEqual(
            skill_feedback.normalize_evidence("./skills/x.md:3"),
            "skills/x.md:3",
        )
        bad_paths = [
            r"C:\Users\alice\x.md",
            "C:/Users/alice/x.md",
            "/home/alice/x.md",
            "/tmp/x.md",
            "../x.md",
            "skills/../x.md",
            "~/x.md",
            r"\\server\share\x.md",
            "skills/x y.md",
            "skills/x.md:0",
            "skills/x.md:20-10",
            "skills/x.md:abc",
            "skills//x.md",
        ]
        for item in bad_paths:
            with self.assertRaises(skill_feedback.FeedbackError, msg=item):
                skill_feedback.normalize_evidence(item)

    def test_invalid_inputs_exit_2_without_traceback(self) -> None:
        cases = [
            (["report", "--category", "bad_category", "--summary", "x"], None),
            (["report", "--category", "other", "--summary", "x", "--mode", "bad"], None),
            (
                [
                    "report",
                    "--category",
                    "other",
                    "--summary",
                    "x",
                    "--target-profile",
                    "unknown=value",
                ],
                None,
            ),
            (
                [
                    "report",
                    "--category",
                    "other",
                    "--summary",
                    "x",
                    "--evidence",
                    r"C:\Users\alice\x.md",
                ],
                None,
            ),
            (
                [
                    "report",
                    "--category",
                    "other",
                    "--summary",
                    "x",
                    "--evidence",
                    "../escape.md",
                ],
                None,
            ),
            (["report", "--json"], json.dumps({"category": "other", "summary": "x", "extra": 1})),
            (
                ["report", "--json"],
                json.dumps(
                    {
                        "category": "other",
                        "summary": "x",
                        "target_profile": {"not_allowed": "x"},
                    }
                ),
            ),
            (
                ["report", "--json"],
                json.dumps({"category": "other", "summary": "x", "mode": "bogus"}),
            ),
            (["report", "--json"], "not-json"),
            (["setup"], None),
        ]
        for argv, stdin_text in cases:
            code, _out, err = self._run_main(argv, stdin_text)
            self.assertEqual(code, 2, msg=f"{argv} -> {err}")
            self.assertTrue(err.strip(), msg=f"缺少 stderr: {argv}")
            self.assertNotIn("Traceback", err)
            self.assertNotIn("alice", err)

    def test_target_profile_comma_separated_and_repeated(self) -> None:
        comma = skill_feedback._parse_profile_flags(
            ["backend=yang-base,db=postgresql,frontend=vue3,package_manager=npm,legacy=true"]
        )
        self.assertEqual(
            comma,
            {
                "backend": "yang-base",
                "db": "postgresql",
                "frontend": "vue3",
                "package_manager": "npm",
                "legacy": True,
            },
        )
        repeated = skill_feedback._parse_profile_flags(["backend=rust", "legacy=false"])
        self.assertEqual(repeated, {"backend": "rust", "legacy": False})
        with self.assertRaises(skill_feedback.FeedbackError):
            skill_feedback._parse_profile_flags(["backend=rust,backend=vue"])
        with self.assertRaises(skill_feedback.FeedbackError):
            skill_feedback._parse_profile_flags(["backend=rust,"])

    def test_cli_dry_run_accepts_documented_comma_profile(self) -> None:
        patch_available, patch_run = self._assert_no_gh()
        argv = [
            "report",
            "--category",
            "false_positive",
            "--summary",
            "x",
            "--target-profile",
            "backend=yang-base,db=postgresql,frontend=vue3,package_manager=npm,legacy=true",
            "--dry-run",
        ]
        with patch_available, patch_run:
            code, out, err = self._run_main(argv)
        self.assertEqual(code, 0, msg=err)
        self.assertIn('"backend": "yang-base"', out)
        self.assertIn('"legacy": true', out)
        self.assertFalse(self.home.exists(), msg="dry-run 不应创建反馈目录")

    # --------------------------------------------------------------- local report

    def test_unauthorized_report_pending_and_occurrences_increment(self) -> None:
        patch_available, patch_run = self._assert_no_gh()
        args = [
            "report",
            "--category",
            "script_error",
            "--summary",
            "脚本崩溃",
            "--evidence",
            "skills/yang-system-architecture/scripts/skill_feedback.py:12",
        ]
        with patch_available, patch_run:
            code1, out1, err1 = self._run_main(args)
            code2, out2, _err2 = self._run_main(args)
        self.assertEqual((code1, code2), (0, 0), msg=err1)
        self.assertIn("pending", out1)
        self.assertIn("pending", out2)
        records = self._records()
        self.assertEqual(len(records), 1)
        record = next(iter(records.values()))
        self.assertEqual(record["status"], "pending")
        self.assertEqual(record["occurrences"], 2)
        self.assertEqual(record["last_error"], skill_feedback.GUIDANCE)
        self.assertEqual(len(record["fingerprint"]), 64)
        self.assertTrue(str(skill_feedback._records_path()).startswith(str(self.home)))
        self.assertFalse(skill_feedback._config_path().exists())

    def test_report_dry_run_writes_nothing_and_sanitizes(self) -> None:
        patch_available, patch_run = self._assert_no_gh()
        secret_summary = (
            "leak /home/alice/secret.txt and "
            "ghp_1234567890abcdefghijklmnopqrstuvwxyz"
        )
        argv = [
            "report",
            "--category",
            "false_positive",
            "--summary",
            secret_summary,
            "--expected",
            r"C:\Users\alice\app.py",
            "--actual",
            "password=hunter2",
            "--evidence",
            "skills/yang-system-architecture/references/gate-patterns.md:54",
            "--dry-run",
        ]
        with patch_available, patch_run:
            code, out, err = self._run_main(argv)
        self.assertEqual(code, 0, msg=err)
        self.assertIn("[skill-feedback]", out)
        self.assertRegex(out, r"<!-- yang-skill-feedback-id: [0-9a-f]{64} -->")
        for hidden in ("alice", "secret.txt", "ghp_", "C:\\Users", "hunter2"):
            self.assertNotIn(hidden, out)
        self.assertFalse(self.home.exists(), msg="dry-run 不应创建反馈目录")

    def test_flush_unauthorized_and_dry_run_do_not_mutate_or_call_gh(self) -> None:
        with self._assert_no_gh()[0], self._assert_no_gh()[1]:
            code, _out, err = self._run_main(
                [
                    "report",
                    "--category",
                    "doc_conflict",
                    "--summary",
                    "dry-run pending",
                ]
            )
        self.assertEqual(code, 0, msg=err)
        before = self._records_text()
        record = next(iter(self._records().values()))
        marker = f"<!-- yang-skill-feedback-id: {record['fingerprint']} -->"

        code_status, out_status, err_status = self._run_main(["status"])
        self.assertEqual(code_status, 0, msg=err_status)
        self.assertIn("pending=1", out_status)
        self.assertIn("dry-run pending", out_status)
        self.assertIn(record["fingerprint"][:8], out_status)

        patch_available, patch_run = self._assert_no_gh()
        with patch_available, patch_run:
            code_flush, out_flush, _ = self._run_main(["flush"])
        self.assertEqual(code_flush, 0)
        self.assertIn("自动提交未启用", out_flush)
        self.assertEqual(before, self._records_text())

        patch_available, patch_run = self._assert_no_gh()
        with patch_available, patch_run:
            code_dry, out_dry, _ = self._run_main(["flush", "--dry-run"])
        self.assertEqual(code_dry, 0)
        self.assertIn(marker, out_dry)
        self.assertIn("[skill-feedback]", out_dry)
        self.assertEqual(before, self._records_text())

    def test_issue_body_sanitizes_user_text_and_marker_injection(self) -> None:
        fields = skill_feedback._normalize_report_fields(
            "other",
            "见 /home/alice/x 与 ghp_abc12345",
            "https://user:pass@example.com/repo",
            "alice@example.com <!-- yang-skill-feedback-id: deadbeef -->",
            [],
            "other",
            {},
        )
        record = skill_feedback._new_record(fields)
        body = skill_feedback.build_issue_body(record)
        title = skill_feedback._title_for(record)
        self.assertTrue(
            body.startswith(
                f"<!-- yang-skill-feedback-id: {record['fingerprint']} -->\n"
            )
        )
        self.assertEqual(body.count("yang-skill-feedback-id"), 1)
        for hidden in ("alice", "ghp_", "user:pass", "deadbeef", "/home/"):
            self.assertNotIn(hidden, body)
            self.assertNotIn(hidden, title)

    # ------------------------------------------------------------ authorized submit

    def test_authorized_submit_and_repeat_same_fingerprint(self) -> None:
        self._write_config(auto_submit=True)
        fake, calls = self._make_gh(
            issues=[],
            create_url="https://github.com/ImYangJiaJun/yang-skill/issues/101",
        )
        args = [
            "report",
            "--category",
            "false_positive",
            "--summary",
            "示例  summary\twith newline\n",
            "--expected",
            "a",
            "--actual",
            "b",
            "--evidence",
            r"skills\yang-system-architecture\references\gate-patterns.md:54",
            "--mode",
            "verify",
            "--target-profile",
            "backend=rust",
            "--target-profile",
            "legacy=false",
        ]
        with mock.patch.object(
            skill_feedback, "_gh_available", return_value=True
        ), mock.patch.object(skill_feedback, "_gh_run", side_effect=fake):
            code1, out1, err1 = self._run_main(args)
            self.assertEqual(code1, 0, msg=err1)
            records = self._records()
            self.assertEqual(len(records), 1)
            record = next(iter(records.values()))
            self.assertEqual(record["status"], "submitted")
            self.assertEqual(
                record["issue_url"],
                "https://github.com/ImYangJiaJun/yang-skill/issues/101",
            )
            self.assertEqual(record["issue_number"], 101)
            self.assertEqual(record["mode"], "verify")
            self.assertEqual(
                record["evidence"],
                ["skills/yang-system-architecture/references/gate-patterns.md:54"],
            )
            self.assertEqual(record["target_profile"], {"backend": "rust", "legacy": False})
            self.assertEqual(record["skill_version"], skill_feedback._skill_version())
            self.assertNotEqual(record["skill_version"], "unknown")
            self.assertEqual(len(calls), 2)
            list_call, create_call = calls
            self.assertEqual(
                list_call["args"][:4],
                ["issue", "list", "--repo", skill_feedback.DEFAULT_REPO],
            )
            self.assertIn("--search", list_call["args"])
            search_arg = list_call["args"][list_call["args"].index("--search") + 1]
            self.assertIn(record["fingerprint"][:8], search_arg)
            self.assertIn("in:title", search_arg)
            self.assertEqual(create_call["args"][:4], ["issue", "create", "--repo", skill_feedback.DEFAULT_REPO])
            self.assertIn("--body-file", create_call["args"])
            self.assertEqual(create_call["args"][-1], "-")
            self.assertNotIn("--label", create_call["args"])
            title = create_call["args"][create_call["args"].index("--title") + 1]
            self.assertTrue(title.startswith("[skill-feedback] 示例 summary with newline"))
            self.assertTrue(title.endswith(f"({record['fingerprint'][:8]})"))
            body = create_call["stdin"]
            self.assertTrue(
                body.startswith(
                    f"<!-- yang-skill-feedback-id: {record['fingerprint']} -->\n"
                )
            )
            self.assertIn("### 症状/摘要", body)
            self.assertIn("示例 summary with newline", body)
            self.assertIn("gate-patterns.md:54", body)
            self.assertIn("https://github.com/ImYangJiaJun/yang-skill/issues/101", out1)

            calls.clear()
            code2, _out2, _err2 = self._run_main(args)
            self.assertEqual(code2, 0)
            self.assertEqual(calls, [])
            record2 = next(iter(self._records().values()))
            self.assertEqual(record2["status"], "submitted")
            self.assertEqual(record2["occurrences"], 2)
            self.assertEqual(record2["issue_url"], record["issue_url"])

    def test_remote_dedupe_marks_duplicate_without_create(self) -> None:
        self._write_config(auto_submit=True, max_issues_per_day=1)
        fields = skill_feedback._normalize_report_fields(
            "doc_conflict", "文档冲突", "", "", [], "audit", {}
        )
        fingerprint = skill_feedback.compute_fingerprint(fields)
        issue = {
            "number": 42,
            "url": "https://github.com/ImYangJiaJun/yang-skill/issues/42",
            "body": (
                "prefix\n"
                f"<!-- yang-skill-feedback-id: {fingerprint} -->\n"
                "suffix"
            ),
        }
        calls: list[list[str]] = []
        list_responses = [[issue], []]

        def fake(args, *, stdin_text=None, timeout=20):
            calls.append(list(args))
            if args[:2] == ["issue", "list"]:
                return self._completed(
                    0, json.dumps(list_responses.pop(0), ensure_ascii=False)
                )
            if args[:2] == ["issue", "create"]:
                return self._completed(
                    0, "https://github.com/ImYangJiaJun/yang-skill/issues/77\n"
                )
            raise AssertionError(args)

        with mock.patch.object(
            skill_feedback, "_gh_available", return_value=True
        ), mock.patch.object(skill_feedback, "_gh_run", side_effect=fake):
            code, _out, err = self._run_main(
                [
                    "report",
                    "--category",
                    "doc_conflict",
                    "--summary",
                    "文档冲突",
                    "--mode",
                    "audit",
                ]
            )
            self.assertEqual(code, 0, msg=err)
            record = self._records()[fingerprint]
            self.assertEqual(record["status"], "duplicate")
            self.assertEqual(record["issue_url"], issue["url"])
            self.assertEqual(record["issue_number"], 42)
            self.assertEqual([args[:2] for args in calls], [["issue", "list"]])

            # duplicate 不占每日配额：上限 1 时仍可提交另一条新问题。
            code2, _out2, err2 = self._run_main(
                [
                    "report",
                    "--category",
                    "other",
                    "--summary",
                    "另一个新问题",
                ]
            )
        self.assertEqual(code2, 0, msg=err2)
        self.assertEqual(
            [args[:2] for args in calls],
            [["issue", "list"], ["issue", "list"], ["issue", "create"]],
        )
        new_record = next(
            rec for rec in self._records().values() if rec["summary"] == "另一个新问题"
        )
        self.assertEqual(new_record["status"], "submitted")

    def test_gh_failure_scrubs_error_and_flush_retries(self) -> None:
        self._write_config(auto_submit=True)
        secret_path = r"C:\Users\alice\secret-project\creds.txt"
        error_text = (
            f"failed reading {secret_path} "
            "token=ghp_1234567890abcdefghijklmnopqrstuvwxyz "
            "email=alice@example.com"
        )
        bad_fake, bad_calls = self._make_gh(
            list_response=self._completed(1, "", error_text)
        )
        with mock.patch.object(
            skill_feedback, "_gh_available", return_value=True
        ), mock.patch.object(skill_feedback, "_gh_run", side_effect=bad_fake):
            code, out, err = self._run_main(
                ["report", "--category", "script_error", "--summary", "请求失败"]
            )
        self.assertEqual(code, 0, msg=err)
        self.assertEqual(len(bad_calls), 1)
        record = next(iter(self._records().values()))
        self.assertEqual(record["status"], "pending")
        self.assertIn("gh issue list 失败", record["last_error"])
        for hidden in ("alice", "creds.txt", "ghp_", "C:\\Users", "secret-project"):
            self.assertNotIn(hidden, record["last_error"])
            self.assertNotIn(hidden, out)
            self.assertNotIn(hidden, self._records_text())

        create_fail_fake, create_fail_calls = self._make_gh(
            issues=[],
            create_response=self._completed(
                1,
                "",
                "create failed /home/alice/private token=ghp_abcdefghijklmnopqrstuvwxyz",
            ),
        )
        with mock.patch.object(
            skill_feedback, "_gh_available", return_value=True
        ), mock.patch.object(skill_feedback, "_gh_run", side_effect=create_fail_fake):
            code_create_fail, _out_create_fail, err_create_fail = self._run_main(["flush"])
        self.assertEqual(code_create_fail, 0, msg=err_create_fail)
        self.assertEqual(
            [call["args"][:2] for call in create_fail_calls],
            [["issue", "list"], ["issue", "create"]],
        )
        record_create_fail = next(iter(self._records().values()))
        self.assertEqual(record_create_fail["status"], "pending")
        self.assertIn("gh issue create 失败", record_create_fail["last_error"])
        for hidden in ("alice", "private", "ghp_"):
            self.assertNotIn(hidden, record_create_fail["last_error"])
            self.assertNotIn(hidden, self._records_text())

        good_fake, calls = self._make_gh(
            issues=[],
            create_url="https://github.com/ImYangJiaJun/yang-skill/issues/105",
        )
        with mock.patch.object(
            skill_feedback, "_gh_available", return_value=True
        ), mock.patch.object(skill_feedback, "_gh_run", side_effect=good_fake):
            code2, out2, err2 = self._run_main(["flush"])
        self.assertEqual(code2, 0, msg=err2)
        self.assertEqual([call["args"][:2] for call in calls], [["issue", "list"], ["issue", "create"]])
        record2 = next(iter(self._records().values()))
        self.assertEqual(record2["status"], "submitted")
        self.assertEqual(record2["occurrences"], 1)
        self.assertEqual(
            record2["issue_url"],
            "https://github.com/ImYangJiaJun/yang-skill/issues/105",
        )
        self.assertIn("submitted=1", out2)

    def test_gh_unavailable_keeps_pending_non_blocking(self) -> None:
        self._write_config(auto_submit=True)
        with mock.patch.object(
            skill_feedback, "_gh_available", return_value=False
        ), mock.patch.object(
            skill_feedback,
            "_gh_run",
            side_effect=AssertionError("gh must not be called when unavailable"),
        ):
            code, _out, err = self._run_main(
                ["report", "--category", "other", "--summary", "no gh"]
            )
        self.assertEqual(code, 0, msg=err)
        record = next(iter(self._records().values()))
        self.assertEqual(record["status"], "pending")
        self.assertIn("gh CLI", record["last_error"])

    def test_daily_quota_blocks_second_submission_and_duplicate_excluded(self) -> None:
        self._write_config(auto_submit=True, max_issues_per_day=1)
        calls: list[list[str]] = []

        def fake(args, *, stdin_text=None, timeout=20):
            calls.append(list(args))
            if args[:2] == ["issue", "list"]:
                return self._completed(0, "[]")
            if args[:2] == ["issue", "create"]:
                number = sum(1 for item in calls if item[:2] == ["issue", "create"])
                return self._completed(
                    0, f"https://github.com/ImYangJiaJun/yang-skill/issues/{number}\n"
                )
            raise AssertionError(args)

        with mock.patch.object(
            skill_feedback, "_gh_available", return_value=True
        ), mock.patch.object(skill_feedback, "_gh_run", side_effect=fake):
            code1, _out1, err1 = self._run_main(
                ["report", "--category", "other", "--summary", "first"]
            )
            code2, out2, err2 = self._run_main(
                ["report", "--category", "other", "--summary", "second"]
            )
        self.assertEqual((code1, code2), (0, 0), msg=f"{err1}{err2}")
        self.assertIn("每日提交上限", out2)
        records = self._records()
        self.assertEqual(len(records), 2)
        records_by_summary = {rec["summary"]: rec for rec in records.values()}
        self.assertEqual(records_by_summary["first"]["status"], "submitted")
        self.assertEqual(records_by_summary["second"]["status"], "pending")
        self.assertIn("每日提交上限", records_by_summary["second"]["last_error"])
        self.assertEqual(
            [args[:2] for args in calls],
            [["issue", "list"], ["issue", "create"], ["issue", "list"]],
        )

        self._write_config(auto_submit=True, max_issues_per_day=2)
        with mock.patch.object(
            skill_feedback, "_gh_available", return_value=True
        ), mock.patch.object(skill_feedback, "_gh_run", side_effect=fake):
            code3, out3, err3 = self._run_main(["flush"])
        self.assertEqual(code3, 0, msg=err3)
        records_by_summary = {
            rec["summary"]: rec for rec in self._records().values()
        }
        self.assertEqual(records_by_summary["second"]["status"], "submitted")
        self.assertIn("submitted=1", out3)

    # ---------------------------------------------------------- setup/status/CLI

    def test_setup_enable_auto_status_and_local_files(self) -> None:
        code_no_flag, _out, err_no_flag = self._run_main(["setup"])
        self.assertEqual(code_no_flag, 2)
        self.assertIn("--enable-auto", err_no_flag)

        code, out, err = self._run_main(["setup", "--enable-auto"])
        self.assertEqual(code, 0, msg=err)
        config_path = skill_feedback._config_path()
        self.assertIn(str(config_path), out)
        self.assertTrue(config_path.exists())
        config = json.loads(config_path.read_text(encoding="utf-8"))
        self.assertEqual(config["repo"], skill_feedback.DEFAULT_REPO)
        self.assertIs(config["auto_submit"], True)
        self.assertEqual(config["max_issues_per_day"], 10)
        self.assertTrue(config["consent_at"].endswith("+00:00"))
        if os.name != "nt":
            self.assertEqual(stat.S_IMODE(config_path.stat().st_mode), 0o600)
        files = [path for path in self.home.rglob("*") if path.is_file()]
        self.assertEqual(files, [config_path])

        self._write_config(auto_submit=False, max_issues_per_day=3)
        code_preserve, _out_preserve, err_preserve = self._run_main(
            ["setup", "--enable-auto"]
        )
        self.assertEqual(code_preserve, 0, msg=err_preserve)
        preserved = json.loads(config_path.read_text(encoding="utf-8"))
        self.assertEqual(preserved["max_issues_per_day"], 3)
        self.assertIs(preserved["auto_submit"], True)

        code_status, out_status, err_status = self._run_main(["status"])
        self.assertEqual(code_status, 0, msg=err_status)
        self.assertIn(str(self.home), out_status)
        self.assertIn(skill_feedback.DEFAULT_REPO, out_status)
        self.assertIn("已启用", out_status)
        self.assertIn("pending=0 submitted=0 duplicate=0", out_status)
        self.assertIn("待提交: 无", out_status)

        config_path.write_text("{broken", encoding="utf-8")
        code_corrupt, out_corrupt, _ = self._run_main(["status"])
        self.assertEqual(code_corrupt, 0)
        self.assertIn("未启用", out_corrupt)
        self.assertIn(skill_feedback.DEFAULT_REPO, out_corrupt)

        self._write_config(auto_submit=True, repo="not-a-valid-repo")
        code_invalid, out_invalid, _ = self._run_main(["status"])
        self.assertEqual(code_invalid, 0)
        self.assertIn("未启用", out_invalid)
        self.assertIn(skill_feedback.DEFAULT_REPO, out_invalid)

    def test_config_requires_skill_repo_and_valid_consent(self) -> None:
        cases = [
            {"repo": "other/repo", "consent_at": "2026-01-01T00:00:00+00:00"},
            {"consent_at": "not-a-date"},
            {"consent_at": None},
        ]
        for overrides in cases:
            self._write_config(auto_submit=True, **overrides)
            code, out, err = self._run_main(["status"])
            self.assertEqual(code, 0, msg=err)
            self.assertIn("未启用", out)
            self.assertIn(skill_feedback.DEFAULT_REPO, out)
            self.assertNotIn("other/repo", out)
            patch_available, patch_run = self._assert_no_gh()
            with patch_available, patch_run:
                code_r, out_r, err_r = self._run_main(
                    ["report", "--category", "other", "--summary", "tampered config"]
                )
            self.assertEqual(code_r, 0, msg=err_r)
            self.assertIn("pending", out_r)
            record = next(
                rec for rec in self._records().values()
                if rec["summary"] == "tampered config"
            )
            self.assertEqual(record["status"], "pending")

    def test_records_lock_stale_recovery_and_release(self) -> None:
        feedback_dir = skill_feedback._feedback_dir()
        feedback_dir.mkdir(parents=True, exist_ok=True)
        lock_path = feedback_dir / "records.lock"
        with skill_feedback._records_lock() as refresh:
            self.assertTrue(lock_path.exists())
            refresh()
        self.assertFalse(lock_path.exists())
        lock_path.write_text("999999\n", encoding="utf-8")
        old = time.time() - 301
        os.utime(lock_path, (old, old))
        code, _out, err = self._run_main(
            ["report", "--category", "other", "--summary", "lock recovery"]
        )
        self.assertEqual(code, 0, msg=err)
        self.assertFalse(lock_path.exists())
        self.assertEqual(len(self._records()), 1)

    def test_status_without_files_is_read_only(self) -> None:
        code, out, err = self._run_main(["status"])
        self.assertEqual(code, 0, msg=err)
        self.assertIn("未启用", out)
        self.assertIn("pending=0 submitted=0 duplicate=0", out)
        self.assertIn(skill_feedback.DEFAULT_REPO, out)
        self.assertFalse(self.home.exists())

    def test_cli_json_stdin_valid_unauthorized_and_help(self) -> None:
        payload = {
            "category": "legacy_mapping",
            "summary": "旧映射 /home/alice/x",
            "expected": "keep",
            "actual": "leaked ghp_1234567890abcdefghijklmnopqrstuvwxyz",
            "evidence": [
                "skills/yang-system-architecture/references/gate-patterns.md:54"
            ],
            "mode": "audit",
            "target_profile": {
                "backend": "rust",
                "db": "postgres",
                "frontend": "vue",
                "package_manager": "pnpm",
                "legacy": True,
            },
        }
        env = os.environ.copy()
        env["YANG_SKILL_FEEDBACK_HOME"] = str(self.home)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        env["PYTHONUTF8"] = "1"
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT_PATH), "report", "--json"],
            input=json.dumps(payload, ensure_ascii=False),
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=env,
            cwd=str(REPO_ROOT),
        )
        self.assertEqual(result.returncode, 0, msg=result.stderr)
        self.assertIn("pending", result.stdout)
        records = self._records()
        self.assertEqual(len(records), 1)
        record = next(iter(records.values()))
        self.assertEqual(record["category"], "legacy_mapping")
        self.assertEqual(record["mode"], "audit")
        self.assertEqual(record["target_profile"], payload["target_profile"])
        self.assertEqual(record["evidence"], payload["evidence"])
        stored = self._records_text()
        self.assertNotIn("alice", stored)
        self.assertNotIn("ghp_", stored)
        self.assertTrue(str(skill_feedback._records_path()).startswith(str(self.home)))
        self.assertFalse(skill_feedback._config_path().exists())

        help_result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT_PATH), "--help"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=env,
            cwd=str(REPO_ROOT),
        )
        self.assertEqual(help_result.returncode, 0, msg=help_result.stderr)
        for command in ("report", "setup", "flush", "status"):
            self.assertIn(command, help_result.stdout)


if __name__ == "__main__":
    unittest.main()
