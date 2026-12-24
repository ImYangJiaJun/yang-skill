"""tests/test_change_notification.py — yang-change-notification 脚本与 hook 的 stdlib 单测。"""

import contextlib
import copy
import hashlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
SKILL_ROOT = REPO_ROOT / "skills" / "yang-change-notification"
TEMPLATE_PATH = SKILL_ROOT / "assets" / "change-card.json"
HOOKS_PATH = REPO_ROOT / "hooks" / "hooks.json"


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


# 避免在 skill 目录生成 __pycache__（validate-skills.py 会将其视为非文本资源告警）。
_prev_dont_write_bytecode = sys.dont_write_bytecode
sys.dont_write_bytecode = True
try:
    render_card = _load_module(
        "render_card_change_notification", SKILL_ROOT / "scripts" / "render_card.py"
    )
    notify_state = _load_module(
        "notify_state_change_notification", SKILL_ROOT / "scripts" / "notify_state.py"
    )
    deploy_notify_hook = _load_module(
        "deploy_notify_hook_change_notification",
        SKILL_ROOT / "scripts" / "deploy_notify_hook.py",
    )
finally:
    sys.dont_write_bytecode = _prev_dont_write_bytecode

TEMPLATE = json.loads(TEMPLATE_PATH.read_text(encoding="utf-8"))
EXPECTED_PLACEHOLDERS = {
    "project_name",
    "deploy_time",
    "deploy_info",
    "completed_count",
    "question_count",
    "completed_items",
    "questions_items",
    "system_link",
    "summary_content",
}


def demo_payload(**overrides):
    payload = {
        "project_name": "示例项目",
        "deploy_time": "2026-01-05 10:30",
        "deploy_info": "版本 v1.0.0，部署脚本成功",
        "scope": "user",
        "completed": [
            {"title": "导出订单支持按签收日期筛选", "record_id": "rec_demo_1"}
        ],
        "questions": [
            {"text": "跨月订单默认按签收月展示", "source": "group", "message_id": "om_demo_1"}
        ],
    }
    payload.update(overrides)
    return payload


def card_text(card):
    return json.dumps(card, ensure_ascii=False)


def find_tag(node, tag):
    if isinstance(node, dict):
        if node.get("tag") == tag:
            return node
        for value in node.values():
            found = find_tag(value, tag)
            if found is not None:
                return found
    elif isinstance(node, list):
        for value in node:
            found = find_tag(value, tag)
            if found is not None:
                return found
    return None


class RenderCardTest(unittest.TestCase):
    def test_repo_template_is_fixed_card_2_with_expected_placeholders(self):
        self.assertEqual(TEMPLATE.get("schema"), "2.0")
        placeholders = set(
            render_card.PLACEHOLDER_RE.findall(card_text(TEMPLATE))
        )
        self.assertEqual(placeholders, EXPECTED_PLACEHOLDERS)
        completed_items = find_tag(TEMPLATE, "markdown")
        self.assertIsNotNone(completed_items)
        self.assertEqual(completed_items.get("element_id"), "completed_items")
        self.assertEqual(completed_items.get("content"), "{{completed_items}}")
        system_link = next(
            item
            for item in TEMPLATE["body"]["elements"]
            if item.get("element_id") == "system_link"
        )
        self.assertEqual(system_link.get("tag"), "markdown")
        self.assertEqual(system_link.get("content"), "{{system_link}}")
        self.assertIsNone(find_tag(TEMPLATE, "lark_md"))

    def test_render_valid_card(self):
        card, summary = render_card.render_card(TEMPLATE, demo_payload())
        self.assertTrue(summary["ok"])
        self.assertEqual(summary["completed_count"], 1)
        self.assertEqual(summary["question_count"], 1)
        self.assertEqual(summary["scope"], "user")
        self.assertRegex(summary["content_hash"], r"^[0-9a-f]{64}$")
        self.assertLessEqual(summary["bytes"], 30 * 1024)
        self.assertEqual(card["schema"], "2.0")
        self.assertEqual(card["header"]["title"]["content"], "部署完成通知")
        self.assertIsNone(find_tag(card, "lark_md"))
        text = card_text(card)
        self.assertNotIn("{{", text)
        self.assertIn("导出订单支持按签收日期筛选", text)
        self.assertIn("[群聊] 跨月订单默认按签收月展示", text)
        self.assertNotIn("本次无已完成需求", text)
        self.assertIn("Claude 代发", text)
        self.assertIn("1 项", text)
        self.assertIn("1 个", text)

    def test_empty_payload_sections(self):
        with self.assertRaises(render_card.RenderError):
            render_card.render_card(TEMPLATE, demo_payload(completed=[], questions=[]))
        card_only_completed, summary_only_completed = render_card.render_card(
            TEMPLATE, demo_payload(questions=[])
        )
        completed_text = card_text(card_only_completed)
        self.assertIn("已完成需求", completed_text)
        self.assertIn("导出订单支持按签收日期筛选", completed_text)
        self.assertIn("1 项", completed_text)
        self.assertIn("本次完成 1 项需求", completed_text)
        self.assertNotIn("已处理的问题", completed_text)
        self.assertNotIn("本次处理问题", completed_text)
        self.assertNotIn("本次无已处理的问题", completed_text)
        self.assertNotIn("本次无已完成需求", completed_text)
        self.assertNotIn("0 个", completed_text)
        self.assertNotIn("questions_title", completed_text)
        self.assertNotIn("questions_items", completed_text)
        stats_block = card_only_completed["body"]["elements"][0]
        self.assertEqual(stats_block["element_id"], "stats_block")
        self.assertEqual(len(stats_block["columns"]), 1)
        self.assertIn("本次完成需求", card_text(stats_block))
        self.assertNotIn("本次处理问题", card_text(stats_block))
        self.assertEqual(
            card_only_completed["config"]["summary"]["content"],
            "部署完成通知：示例项目 本次完成 1 项需求",
        )
        self.assertEqual(summary_only_completed["completed_count"], 1)
        self.assertEqual(summary_only_completed["question_count"], 0)

        card_only_questions, summary_only_questions = render_card.render_card(
            TEMPLATE, demo_payload(completed=[])
        )
        questions_text = card_text(card_only_questions)
        self.assertIn("已处理的问题", questions_text)
        self.assertIn("[群聊] 跨月订单默认按签收月展示", questions_text)
        self.assertIn("1 个", questions_text)
        self.assertIn("本次处理 1 个问题", questions_text)
        self.assertNotIn("已完成需求", questions_text)
        self.assertNotIn("本次完成需求", questions_text)
        self.assertNotIn("本次无已完成需求", questions_text)
        self.assertNotIn("本次无已处理的问题", questions_text)
        self.assertNotIn("0 项", questions_text)
        self.assertNotIn("completed_title", questions_text)
        self.assertNotIn("completed_items", questions_text)
        stats_block = card_only_questions["body"]["elements"][0]
        self.assertEqual(len(stats_block["columns"]), 1)
        self.assertNotIn("本次完成需求", card_text(stats_block))
        self.assertIn("本次处理问题", card_text(stats_block))
        self.assertEqual(
            card_only_questions["config"]["summary"]["content"],
            "部署完成通知：示例项目 本次处理 1 个问题",
        )
        self.assertEqual(summary_only_questions["completed_count"], 0)
        self.assertEqual(summary_only_questions["question_count"], 1)

    def test_question_source_names_render_and_sanitize(self):
        payload = demo_payload(
            questions=[
                {
                    "text": "跨月订单默认按签收月展示",
                    "source": "group",
                    "source_name": "  示例研发群  ",
                    "message_id": "om_demo_1",
                },
                {
                    "text": "内部账号映射调整",
                    "source": "private",
                    "source_name": '张明 <at id="all">',
                },
                {
                    "text": "历史数据回填口径",
                    "source": "group",
                    "source_name": "长" * 60,
                },
                {"text": "无来源名称的问题", "source": "group"},
            ]
        )
        card, _ = render_card.render_card(TEMPLATE, payload)
        elements = card["body"]["elements"]
        questions_element = next(
            item for item in elements if item.get("element_id") == "questions_items"
        )
        lines = questions_element["text"]["content"].split("\n")
        self.assertEqual(lines[0], "1. [群聊·示例研发群] 跨月订单默认按签收月展示")
        self.assertEqual(lines[1], "2. [私聊·张明 < at id=\"all\">] 内部账号映射调整")
        self.assertIn("[群聊·" + "长" * 39 + "…]", lines[2])
        self.assertEqual(lines[3], "4. [群聊] 无来源名称的问题")
        self.assertNotIn("<at", card_text(card))

        with self.assertRaises(render_card.RenderError) as ctx:
            render_card.render_card(
                TEMPLATE,
                demo_payload(
                    questions=[
                        {
                            "text": "问题",
                            "source": "private",
                            "source_name": "ghp_" + "A" * 36,
                        }
                    ]
                ),
            )
        self.assertIn("GitHub 令牌", str(ctx.exception))
        with self.assertRaises(render_card.RenderError):
            render_card.render_card(
                TEMPLATE,
                demo_payload(
                    questions=[{"text": "问题", "source": "group", "source_name": 1}]
                ),
            )

    def test_system_url_renders_clickable_and_is_hidden_when_absent(self):
        plain_card, _ = render_card.render_card(TEMPLATE, demo_payload())
        plain_text = card_text(plain_card)
        self.assertNotIn("system_link", plain_text)
        self.assertNotIn("系统访问地址", plain_text)

        card, _ = render_card.render_card(
            TEMPLATE,
            demo_payload(system_url="https://example.test/app?env=prod#/home"),
        )
        element = next(
            item
            for item in card["body"]["elements"]
            if item.get("element_id") == "system_link"
        )
        self.assertEqual(element["tag"], "markdown")
        self.assertEqual(
            element["content"],
            "系统访问地址：[打开系统](https://example.test/app?env=prod#/home)",
        )

        http_card, _ = render_card.render_card(
            TEMPLATE, demo_payload(system_url="http://intranet.example.test:8080/app")
        )
        self.assertIn(
            "系统访问地址：[打开系统](http://intranet.example.test:8080/app)",
            card_text(http_card),
        )

        empty_card, _ = render_card.render_card(
            TEMPLATE, demo_payload(system_url="")
        )
        self.assertNotIn("system_link", card_text(empty_card))

        for url in (
            "ftp://example.test/app",
            "javascript:alert(1)",
            "https://user:pass@example.test/app",
            "https://example.test/a b",
            "https://example.test/foo(bar)",
            "https://example.test/?token=secret",
            "https://example.test/?access_token=abc",
            42,
        ):
            with self.subTest(system_url=url):
                with self.assertRaises(render_card.RenderError):
                    render_card.render_card(
                        TEMPLATE, demo_payload(system_url=url)
                    )
        with self.assertRaises(render_card.RenderError):
            render_card.render_card(
                TEMPLATE,
                demo_payload(system_url="https://example.test/?x=ghp_" + "A" * 36),
            )

    def test_group_scope_excludes_private_question_unless_allowed(self):
        payload = demo_payload(
            scope="group",
            questions=[{"text": "发票抬头内部映射", "source": "private"}],
        )
        with self.assertRaises(render_card.RenderError) as ctx:
            render_card.render_card(TEMPLATE, payload)
        self.assertIn("私聊来源", str(ctx.exception))

        payload["allow_private_in_group"] = True
        card, summary = render_card.render_card(TEMPLATE, payload)
        self.assertEqual(summary["scope"], "group")
        self.assertIn("[私聊] 发票抬头内部映射", card_text(card))

        user_card, _ = render_card.render_card(
            TEMPLATE,
            demo_payload(
                scope="user",
                questions=[{"text": "发票抬头内部映射", "source": "private"}],
            ),
        )
        self.assertIn("[私聊]", card_text(user_card))

    def test_sanitize_mentions_controls_and_lark_md_literal(self):
        weird = demo_payload(
            completed=[
                {
                    "title": '  <at id="all">注意</at>\x00\n  lark_md  多行  ',
                    "record_id": "rec_demo_1",
                }
            ]
        )
        card, _ = render_card.render_card(TEMPLATE, weird)
        text = card_text(card)
        self.assertNotIn("<at", text)
        self.assertIn(
            '&#60; at id=\\"all\\"&#62;注意&#60; /at&#62; lark&#95;md 多行',
            text,
        )
        self.assertNotIn("\x00", text)

        literal = demo_payload(
            completed=[{"title": "lark_md", "record_id": "rec_demo_1"}]
        )
        literal_card, _ = render_card.render_card(TEMPLATE, literal)
        self.assertIn("lark&#95;md", card_text(literal_card))

    def test_completed_record_links_render_as_markdown_with_escaping(self):
        url = (
            "https://example.feishu.cn/base/base_demo"
            "?table=tbl_demo&view=vew_demo&record=rec_demo_1"
        )
        payload = demo_payload(
            completed=[
                {
                    "title": "导出订单支持按签收日期筛选",
                    "record_id": "rec_demo_1",
                    "record_url": url,
                },
                {"title": "对账单 [加急](*重点*)_v2: 补充", "record_id": "rec_demo_2"},
            ]
        )
        card, _ = render_card.render_card(TEMPLATE, payload)
        elements = card["body"]["elements"]
        completed_element = next(
            item for item in elements if item.get("element_id") == "completed_items"
        )
        self.assertEqual(completed_element["tag"], "markdown")
        lines = completed_element["content"].split("\n")
        self.assertEqual(lines[0], f"1. [导出订单支持按签收日期筛选]({url})")
        self.assertEqual(
            lines[1],
            "2. 对账单 &#91;加急&#93;&#40;&#42;重点&#42;&#41;&#95;v2&#58; 补充",
        )
        questions_element = next(
            item for item in elements if item.get("element_id") == "questions_items"
        )
        self.assertEqual(questions_element["text"]["tag"], "plain_text")

    def test_record_url_validation_and_optional_missing_link(self):
        valid = "https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2"
        invalid = [
            "http://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2",
            "https://evil.example.com/base/base_demo?table=tbl_demo&record=rec_demo_2",
            "https://example.feishu.cn/sheets/sheet_demo?sheet=sheet_demo",
            "https://example.feishu.cn/base/base_demo?table=tbl_demo",
            "https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2)",
            "https://example.feishu.cn/base/base_demo?table=tbl_demo&record=a&record=b",
            "javascript:alert(1)",
            "https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2#frag",
        ]
        for bad in invalid:
            with self.subTest(bad=bad):
                with self.assertRaises(render_card.RenderError):
                    render_card.render_card(
                        TEMPLATE,
                        demo_payload(
                            completed=[
                                {
                                    "title": "需求",
                                    "record_id": "rec_demo_2",
                                    "record_url": bad,
                                }
                            ]
                        ),
                    )
        with self.assertRaises(render_card.RenderError):
            render_card.render_card(
                TEMPLATE,
                demo_payload(
                    completed=[
                        {"title": "需求", "record_id": "rec_demo_2", "record_url": 1}
                    ]
                ),
            )
        for empty in ("", "   ", None):
            with self.subTest(empty=empty):
                payload = demo_payload(
                    completed=[
                        {
                            "title": "需求",
                            "record_id": "rec_demo_2",
                            "record_url": empty,
                        }
                    ]
                )
                card, _ = render_card.render_card(TEMPLATE, payload)
                element = next(
                    item
                    for item in card["body"]["elements"]
                    if item.get("element_id") == "completed_items"
                )
                self.assertEqual(element["content"], "1. 需求")
        card, _ = render_card.render_card(
            TEMPLATE,
            demo_payload(
                completed=[
                    {"title": "需求", "record_id": "rec_demo_2", "record_url": valid}
                ]
            ),
        )
        self.assertIn(valid, card_text(card))

    def test_validate_card_rejects_lark_md_tag_and_bad_element_ids(self):
        card, _ = render_card.render_card(TEMPLATE, demo_payload())
        markdown_card = copy.deepcopy(card)
        plain = find_tag(markdown_card, "plain_text")
        self.assertIsNotNone(plain)
        plain["tag"] = "lark_md"
        with self.assertRaises(render_card.RenderError) as ctx:
            render_card.validate_card(markdown_card)
        self.assertIn("lark_md", str(ctx.exception))

        bad_id = copy.deepcopy(card)
        bad_id["body"]["elements"][0]["element_id"] = "1bad"
        with self.assertRaises(render_card.RenderError):
            render_card.validate_card(bad_id)

        duplicated = copy.deepcopy(card)
        elements = duplicated["body"]["elements"]
        elements[1]["element_id"] = elements[0]["element_id"]
        with self.assertRaises(render_card.RenderError) as ctx:
            render_card.validate_card(duplicated)
        self.assertIn("重复", str(ctx.exception))

    def test_overflow_truncation_and_counts(self):
        items = [
            {"title": f"需求{i:02d}", "record_id": f"rec_demo_{i}"}
            for i in range(1, 13)
        ]
        card, summary = render_card.render_card(
            TEMPLATE, demo_payload(completed=items)
        )
        self.assertEqual(summary["completed_count"], 12)
        text = card_text(card)
        self.assertIn("另有 2 项未展示", text)
        self.assertIn("12 项", text)
        self.assertIn("需求10", text)
        self.assertNotIn("需求11", text)

        long_title = "甲" * 150
        long_card, _ = render_card.render_card(
            TEMPLATE,
            demo_payload(completed=[{"title": long_title, "record_id": "rec_demo_1"}]),
        )
        self.assertIn("…", card_text(long_card))
        self.assertNotIn("甲" * 101, card_text(long_card))

    def test_secret_scan_rejects_and_hides_value(self):
        token = "ghp_" + "A" * 36
        payload = demo_payload(
            completed=[{"title": f"泄漏 {token}", "record_id": "rec_demo_1"}]
        )
        with self.assertRaises(render_card.RenderError) as ctx:
            render_card.render_card(TEMPLATE, payload)
        message = str(ctx.exception)
        self.assertIn("GitHub 令牌", message)
        self.assertNotIn(token, message)

        for name, value in [
            ("API 密钥", "sk-" + "a" * 24),
            ("飞书令牌", "t-" + "B" * 24),
            ("私钥", "-----BEGIN RSA PRIVATE KEY-----"),
        ]:
            with self.subTest(name=name):
                with self.assertRaises(render_card.RenderError) as sub_ctx:
                    render_card.render_card(
                        TEMPLATE, demo_payload(deploy_info=f"x {value}")
                    )
                self.assertIn(name, str(sub_ctx.exception))

    def test_payload_validation_errors(self):
        cases = [
            ("unknown key", demo_payload(extra_field=1)),
            ("missing project", demo_payload(project_name="")),
            ("bad scope", demo_payload(scope="private")),
            ("non-bool allow flag", demo_payload(allow_private_in_group="yes")),
            (
                "bad question source",
                demo_payload(questions=[{"text": "问题", "source": "email"}]),
            ),
            (
                "bad record id type",
                demo_payload(completed=[{"title": "需求", "record_id": 1}]),
            ),
            (
                "bad item key",
                demo_payload(questions=[{"text": "问题", "source": "group", "x": 1}]),
            ),
        ]
        for label, payload in cases:
            with self.subTest(label):
                with self.assertRaises(render_card.RenderError):
                    render_card.render_card(TEMPLATE, payload)

    def test_template_placeholder_mismatch(self):
        missing = copy.deepcopy(TEMPLATE)
        missing["body"]["elements"].append(
            {
                "tag": "div",
                "text": {"tag": "plain_text", "content": "额外 {{extra_field}}"},
            }
        )
        with self.assertRaises(render_card.RenderError) as ctx:
            render_card.render_card(missing, demo_payload())
        self.assertIn("未知占位符", str(ctx.exception))

        lacking = json.loads(
            card_text(TEMPLATE).replace("{{project_name}}", "示例")
        )
        with self.assertRaises(render_card.RenderError) as ctx2:
            render_card.render_card(lacking, demo_payload())
        self.assertIn("缺少占位符", str(ctx2.exception))

    def test_cli_output_file_and_error_exit_code(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            payload_path = root / "payload.json"
            output_path = root / "card.json"
            payload_path.write_text(
                json.dumps(demo_payload(), ensure_ascii=False), encoding="utf-8"
            )
            stdout, stderr = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = render_card.main(
                    ["--input", str(payload_path), "--output", str(output_path)]
                )
            self.assertEqual(code, 0, stderr.getvalue())
            summary = json.loads(stdout.getvalue())
            self.assertTrue(summary["ok"])
            self.assertEqual(summary["output"], str(output_path))
            written = json.loads(output_path.read_text(encoding="utf-8"))
            self.assertEqual(written["schema"], "2.0")
            compact = json.dumps(written, ensure_ascii=False, separators=(",", ":"))
            self.assertEqual(
                summary["content_hash"],
                hashlib.sha256(compact.encode("utf-8")).hexdigest(),
            )

            bad_path = root / "bad.json"
            bad_path.write_text(
                json.dumps(demo_payload(scope="group", questions=[{"text": "私聊问题", "source": "private"}])),
                encoding="utf-8",
            )
            bad_output = root / "bad-card.json"
            stdout, stderr = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = render_card.main(
                    ["--input", str(bad_path), "--output", str(bad_output)]
                )
            self.assertEqual(code, 2)
            self.assertIn("render_card:", stderr.getvalue())
            self.assertFalse(bad_output.exists())


class NotifyStateTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name) / "state"
        self._env = mock.patch.dict(
            os.environ,
            {"YANG_CHANGE_NOTIFICATION_HOME": str(self.home)},
            clear=False,
        )
        self._env.start()
        self.addCleanup(self._env.stop)

    def _run(self, argv, stdin_text=None):
        stdout, stderr = io.StringIO(), io.StringIO()
        with (
            mock.patch.object(sys, "stdin", io.StringIO(stdin_text or "")),
            contextlib.redirect_stdout(stdout),
            contextlib.redirect_stderr(stderr),
        ):
            code = notify_state.main(list(argv))
        return code, stdout.getvalue(), stderr.getvalue()

    def _ok(self, *argv, stdin_text=None):
        code, out, err = self._run(argv, stdin_text)
        self.assertEqual(code, 0, err)
        data = json.loads(out)
        self.assertTrue(data.get("ok"))
        return data

    def _err(self, *argv, stdin_text=None):
        code, out, err = self._run(argv, stdin_text)
        self.assertEqual(code, 2, out)
        self.assertEqual(out, "")
        data = json.loads(err)
        self.assertFalse(data.get("ok"))
        return data["error"]

    def _write_json(self, name, value):
        path = Path(self._tmp.name) / name
        path.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
        return str(path)

    def _set_profile(self, project="示例项目", reset=False):
        profile = {
            "source_kind": "base",
            "locator": {"base_token": "base_demo", "table_id": "tbl_demo"},
            "title_field": "需求标题",
            "completion_field": "IT处理完成",
            "completion_kind": "checkbox",
            "completion_value": "true",
        }
        argv = ["profile-set", "--project", project, "--json", json.dumps(profile)]
        if reset:
            argv.append("--reset-watermark")
        return self._ok(*argv)

    def test_profile_set_get_preserves_watermark_and_manual_minimal(self):
        errors = [
            ["profile-set", "--project", "示例项目", "--json", json.dumps({"source_kind": "base", "title_field": "标题"})],
            ["profile-set", "--project", "示例项目", "--json", json.dumps({"source_kind": "base", "locator": {"base_token": "b", "table_id": "t"}, "title_field": "标题", "completion_field": "完成", "completion_kind": "bad", "completion_value": "x"})],
            ["profile-set", "--project", "示例项目", "--json", json.dumps({"source_kind": "base", "locator": {"base_token": "b", "table_id": "t"}, "title_field": "标题", "completion_field": "完成", "completion_kind": "select", "completion_value": ""})],
        ]
        for argv in errors:
            self.assertTrue(self._err(*argv))
        self.assertEqual(self._ok("profile-get", "--project", "示例项目")["found"], False)

        created = self._set_profile()
        self.assertEqual(created["watermark_kept"], 0)
        self._ok("baseline", "--project", "示例项目", "--record-ids", "rec_demo_1,rec_demo_2")
        updated = self._ok(
            "profile-set",
            "--project",
            "示例项目",
            "--json",
            json.dumps(
                {
                    "source_kind": "base",
                    "locator": {"base_token": "base_demo", "table_id": "tbl_demo"},
                    "title_field": "需求标题",
                    "completion_field": "状态",
                    "completion_kind": "select",
                    "completion_value": "已完成",
                    "notes": "改口径但保留水位",
                }
            ),
        )
        self.assertEqual(updated["watermark_kept"], 2)
        fetched = self._ok("profile-get", "--project", "示例项目")
        self.assertTrue(fetched["found"])
        self.assertEqual(
            fetched["profile"]["notified_record_ids"], ["rec_demo_1", "rec_demo_2"]
        )
        self.assertEqual(fetched["profile"]["completion_kind"], "select")
        reset = self._ok(
            "profile-set",
            "--project",
            "示例项目",
            "--json",
            json.dumps({"source_kind": "manual"}),
            "--reset-watermark",
        )
        self.assertEqual(reset["watermark_reset"], True)
        self.assertEqual(reset["profile"]["notified_record_ids"], [])
        self.assertEqual(reset["profile"]["source_kind"], "manual")

    def test_pending_filters_completed_and_watermark(self):
        self._set_profile()
        records = [
            {"record_id": "rec_demo_1", "title": "需求一", "completed": True},
            {"record_id": "rec_demo_2", "title": "需求二", "completed": True},
            {"record_id": "rec_demo_3", "title": "需求三", "completed": False},
            {"record_id": "rec_demo_4", "title": "需求四", "completed": True},
        ]
        path = self._write_json("records.json", records)
        first = self._ok("pending", "--project", "示例项目", "--records", path)
        self.assertEqual(first["completed_count"], 3)
        self.assertEqual(first["already_notified_count"], 0)
        self.assertEqual(first["pending_count"], 3)

        self._ok("baseline", "--project", "示例项目", "--record-ids", "rec_demo_1")
        second = self._ok("pending", "--project", "示例项目", "--records", path)
        self.assertEqual(second["completed_count"], 3)
        self.assertEqual(second["already_notified_count"], 1)
        self.assertEqual(
            [item["record_id"] for item in second["pending"]],
            ["rec_demo_2", "rec_demo_4"],
        )

        stdin_result = self._ok(
            "pending",
            "--project",
            "示例项目",
            "--records",
            "-",
            stdin_text=json.dumps(records),
        )
        self.assertEqual(stdin_result["pending_count"], 2)

        bad = self._write_json(
            "bad_records.json",
            [{"record_id": "rec_demo_9", "title": "坏记录", "completed": "true"}],
        )
        self.assertIn("completed", self._err("pending", "--project", "示例项目", "--records", bad))
        self.assertIn(
            "profile", self._err("pending", "--project", "不存在项目", "--records", path)
        )

    def test_profile_and_pending_carry_system_url(self):
        profile = {
            "source_kind": "manual",
            "system_url": "https://example.test/erp?env=prod",
        }
        created = self._ok(
            "profile-set",
            "--project",
            "地址项目",
            "--json",
            json.dumps(profile),
        )
        self.assertEqual(created["profile"]["system_url"], "https://example.test/erp?env=prod")
        records = [
            {"record_id": "rec_demo_1", "title": "需求一", "completed": True}
        ]
        path = self._write_json("records_url.json", records)
        pending = self._ok("pending", "--project", "地址项目", "--records", path)
        self.assertEqual(pending["system_url"], "https://example.test/erp?env=prod")
        status = self._ok("status")
        self.assertEqual(
            status["profiles"]["地址项目"]["system_url"],
            "https://example.test/erp?env=prod",
        )

        self._set_profile()
        legacy = self._ok("pending", "--project", "示例项目", "--records", path)
        self.assertEqual(legacy["system_url"], "")

        for bad in (
            "ftp://example.test",
            "https://user:pass@example.test",
            "https://example.test/?token=abc",
            42,
        ):
            with self.subTest(system_url=bad):
                self.assertTrue(
                    self._err(
                        "profile-set",
                        "--project",
                        "坏地址",
                        "--json",
                        json.dumps({"source_kind": "manual", "system_url": bad}),
                    )
                )

    def test_pending_attaches_record_url_only_when_base_link_available(self):
        base_profile = {
            "source_kind": "base",
            "locator": {
                "base_token": "base_demo",
                "table_id": "tbl_demo",
                "view_id": "vew_demo",
                "origin": "https://example.feishu.cn",
            },
            "title_field": "需求标题",
            "completion_field": "IT处理完成",
            "completion_kind": "checkbox",
            "completion_value": "true",
        }
        self._ok(
            "profile-set",
            "--project",
            "链接项目",
            "--json",
            json.dumps(base_profile),
        )
        records = [
            {"record_id": "rec_demo_2", "title": "需求二", "completed": True}
        ]
        path = self._write_json("records_links.json", records)

        linked = self._ok("pending", "--project", "链接项目", "--records", path)
        self.assertEqual(
            linked["pending"][0]["record_url"],
            "https://example.feishu.cn/base/base_demo"
            "?table=tbl_demo&view=vew_demo&record=rec_demo_2",
        )

        no_view = copy.deepcopy(base_profile)
        del no_view["locator"]["view_id"]
        self._ok(
            "profile-set", "--project", "无视图项目", "--json", json.dumps(no_view)
        )
        no_view_result = self._ok(
            "pending", "--project", "无视图项目", "--records", path
        )
        self.assertEqual(
            no_view_result["pending"][0]["record_url"],
            "https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2",
        )

        self._set_profile()
        legacy = self._ok("pending", "--project", "示例项目", "--records", path)
        self.assertNotIn("record_url", legacy["pending"][0])

        sheet_profile = {
            "source_kind": "sheet",
            "locator": {
                "spreadsheet_token": "sheet_demo",
                "sheet_id": "sheet_tab_demo",
            },
            "title_field": "需求标题",
            "completion_field": "完成",
            "completion_kind": "checkbox",
            "completion_value": "true",
        }
        self._ok(
            "profile-set",
            "--project",
            "表格选区项目",
            "--json",
            json.dumps(sheet_profile),
        )
        sheet_result = self._ok(
            "pending", "--project", "表格选区项目", "--records", path
        )
        self.assertNotIn("record_url", sheet_result["pending"][0])

        for origin in (
            "http://example.feishu.cn",
            "https://example.com",
            "https://example.feishu.cn/base/demo",
            "https://example.feishu.cn:443",
        ):
            with self.subTest(origin=origin):
                bad_profile = copy.deepcopy(base_profile)
                bad_profile["locator"]["origin"] = origin
                error = self._err(
                    "profile-set",
                    "--project",
                    "坏来源",
                    "--json",
                    json.dumps(bad_profile),
                )
                self.assertIn("origin", error)
        bad_view = copy.deepcopy(base_profile)
        bad_view["locator"]["view_id"] = "view bad!"
        self.assertIn(
            "view_id",
            self._err(
                "profile-set",
                "--project",
                "坏视图",
                "--json",
                json.dumps(bad_view),
            ),
        )

    def test_key_generation_is_stable_and_within_limit(self):
        first = self._ok(
            "key",
            "--project",
            "示例项目",
            "--content-hash",
            "a" * 64,
            "--target-type",
            "group",
            "--target-id",
            "oc_demo",
        )
        second = self._ok(
            "key",
            "--project",
            "示例项目",
            "--content-hash",
            "a" * 64,
            "--target-type",
            "group",
            "--target-id",
            "oc_demo",
        )
        self.assertEqual(first["idempotency_key"], second["idempotency_key"])
        self.assertTrue(first["idempotency_key"].startswith("dcn-"))
        self.assertLessEqual(len(first["idempotency_key"]), 50)
        variants = [
            ("示例项目", "a" * 64, "user", "oc_demo"),
            ("示例项目", "a" * 64, "group", "oc_other"),
            ("示例项目", "b" * 64, "group", "oc_demo"),
            ("其他项目", "a" * 64, "group", "oc_demo"),
        ]
        keys = {
            first["idempotency_key"],
            *[
                self._ok(
                    "key",
                    "--project",
                    project,
                    "--content-hash",
                    content_hash,
                    "--target-type",
                    target_type,
                    "--target-id",
                    target_id,
                )["idempotency_key"]
                for project, content_hash, target_type, target_id in variants
            ],
        }
        self.assertEqual(len(keys), 5)

    def test_delivery_lifecycle_watermark_and_duplicate_guards(self):
        self._set_profile()
        common = [
            "--project",
            "示例项目",
            "--content-hash",
            "f" * 64,
            "--target-type",
            "group",
            "--target-id",
            "oc_demo",
        ]
        key = self._ok("key", *common)["idempotency_key"]
        self.assertEqual(
            self._ok("check-duplicate", *common)["duplicate"], False
        )
        pending = self._ok(
            "record",
            *common,
            "--idempotency-key",
            key,
            "--status",
            "pending",
            "--record-ids",
            "rec_demo_2",
            "--question-keys",
            "om_demo_9",
        )
        self.assertFalse(pending["idempotent"])
        self.assertEqual(
            self._ok("check-duplicate", *common)["status"], "pending"
        )
        pending_again = self._ok(
            "record",
            *common,
            "--idempotency-key",
            key,
            "--status",
            "pending",
        )
        self.assertTrue(pending_again["idempotent"])

        self.assertIn("message_id", self._err("record", *common, "--idempotency-key", key, "--status", "sent"))
        sent = self._ok(
            "record",
            *common,
            "--idempotency-key",
            key,
            "--status",
            "sent",
            "--message-id",
            "om_demo_100",
            "--chat-id",
            "oc_demo",
            "--target-label",
            "示例研发群",
            "--record-ids",
            "rec_demo_2",
        )
        self.assertEqual(sent["watermark_added"], ["rec_demo_2"])
        self.assertEqual(sent["delivery"]["status"], "sent")
        self.assertTrue(sent["delivery"]["sent_at"])

        duplicate = self._ok("check-duplicate", *common)
        self.assertTrue(duplicate["duplicate"])
        self.assertTrue(duplicate["blocked"])
        self.assertEqual(duplicate["status"], "sent")

        profile = self._ok("profile-get", "--project", "示例项目")["profile"]
        self.assertEqual(profile["notified_record_ids"], ["rec_demo_2"])
        status = self._ok("status")
        self.assertIn("示例项目", status["profiles"])
        self.assertEqual(status["profiles"]["示例项目"]["notified_count"], 1)
        self.assertIn("示例项目", status["last_notified_at"])
        targets = self._ok("targets")["last_targets"]
        self.assertEqual(targets[0]["target_id"], "oc_demo")
        self.assertEqual(targets[0]["target_label"], "示例研发群")

        before = self.home.joinpath("state.json").read_text(encoding="utf-8")
        repeated = self._ok(
            "record",
            *common,
            "--idempotency-key",
            key,
            "--status",
            "sent",
            "--message-id",
            "om_demo_100",
            "--record-ids",
            "rec_demo_2",
        )
        self.assertTrue(repeated["idempotent"])
        self.assertEqual(self.home.joinpath("state.json").read_text(encoding="utf-8"), before)

        self.assertIn(
            "成功回执",
            self._err(
                "record",
                *common,
                "--idempotency-key",
                key,
                "--status",
                "failed",
            ),
        )
        other_key = "dcn-manual-new-key-0001"
        self.assertIn(
            "不要换幂等键",
            self._err(
                "record",
                *common,
                "--idempotency-key",
                other_key,
                "--status",
                "pending",
            ),
        )

    def test_unknown_and_failed_transitions(self):
        self._set_profile()
        common = [
            "--project",
            "示例项目",
            "--content-hash",
            "e" * 64,
            "--target-type",
            "user",
            "--target-id",
            "ou_demo",
        ]
        key = self._ok("key", *common)["idempotency_key"]
        self._ok(
            "record",
            *common,
            "--idempotency-key",
            key,
            "--status",
            "unknown",
        )
        self.assertEqual(self._ok("check-duplicate", *common)["status"], "unknown")
        new_key = "dcn-manual-new-key-0002"
        self.assertIn(
            "不要换幂等键",
            self._err(
                "record",
                *common,
                "--idempotency-key",
                new_key,
                "--status",
                "pending",
            ),
        )
        resolved = self._ok(
            "record",
            *common,
            "--idempotency-key",
            key,
            "--status",
            "sent",
            "--message-id",
            "om_demo_200",
            "--chat-id",
            "oc_demo_p2p",
            "--record-ids",
            "rec_demo_7",
        )
        self.assertEqual(resolved["delivery"]["status"], "sent")
        self.assertEqual(resolved["watermark_added"], ["rec_demo_7"])

        failed_common = [
            "--project",
            "示例项目",
            "--content-hash",
            "d" * 64,
            "--target-type",
            "group",
            "--target-id",
            "oc_demo_failed",
        ]
        failed_key = self._ok("key", *failed_common)["idempotency_key"]
        self._ok(
            "record",
            *failed_common,
            "--idempotency-key",
            failed_key,
            "--status",
            "failed",
        )
        self.assertEqual(
            self._ok("check-duplicate", *failed_common)["duplicate"], False
        )
        retry = self._ok(
            "record",
            *failed_common,
            "--idempotency-key",
            failed_key,
            "--status",
            "pending",
            "--target-label",
            "示例项目群",
        )
        self.assertEqual(retry["delivery"]["status"], "pending")
        self.assertEqual(retry["delivery"]["target_label"], "示例项目群")

    def test_sent_requires_message_and_rejects_new_delivery_without_profile(self):
        common = [
            "--project",
            "无配置项目",
            "--content-hash",
            "c" * 64,
            "--target-type",
            "group",
            "--target-id",
            "oc_demo",
        ]
        key = self._ok("key", *common)["idempotency_key"]
        self._ok("record", *common, "--idempotency-key", key, "--status", "pending")
        error = self._err(
            "record",
            *common,
            "--idempotency-key",
            key,
            "--status",
            "sent",
            "--message-id",
            "om_demo_1",
            "--record-ids",
            "rec_demo_1",
        )
        self.assertIn("profile", error)
        state = notify_state.load_state()
        deliveries = [
            item for item in state["deliveries"] if item.get("project") == "无配置项目"
        ]
        self.assertEqual(len(deliveries), 1)
        self.assertEqual(deliveries[0]["status"], "pending")
        self.assertEqual(deliveries[0]["message_id"], "")
        # 未带 record_ids 的发送不要求 profile。
        ok = self._ok(
            "record",
            *common,
            "--idempotency-key",
            key,
            "--status",
            "sent",
            "--message-id",
            "om_demo_1",
        )
        self.assertEqual(ok["delivery"]["status"], "sent")

    def test_record_input_validation_and_last_targets_limit(self):
        bad = [
            ["record", "--project", "P", "--content-hash", "h", "--target-type", "group", "--target-id", "oc", "--idempotency-key", "k" * 51, "--status", "pending"],
            ["record", "--project", "P", "--content-hash", "h", "--target-type", "group", "--target-id", "oc", "--idempotency-key", "k", "--status", "bogus"],
            ["record", "--project", "P", "--content-hash", "h", "--target-type", "bogus", "--target-id", "oc", "--idempotency-key", "k", "--status", "pending"],
            ["record", "--project", "P", "--content-hash", "h", "--target-type", "group", "--target-id", "oc", "--idempotency-key", "k", "--status", "sent"],
        ]
        for argv in bad:
            self.assertTrue(self._err(*argv))
        for index in range(1, 7):
            self._ok(
                "record",
                "--project",
                "P",
                "--content-hash",
                f"{index:064d}",
                "--target-type",
                "group",
                "--target-id",
                f"oc_demo_{index}",
                "--idempotency-key",
                f"key_{index}",
                "--status",
                "pending",
            )
        self.assertEqual(len(self._ok("targets")["last_targets"]), 0)
        for index in range(1, 7):
            self._ok(
                "record",
                "--project",
                "P",
                "--content-hash",
                f"{index:064d}",
                "--target-type",
                "group",
                "--target-id",
                f"oc_demo_{index}",
                "--idempotency-key",
                f"key_{index}",
                "--status",
                "sent",
                "--message-id",
                f"om_{index}",
                "--target-label",
                f"群{index}",
            )
        targets = self._ok("targets")["last_targets"]
        self.assertEqual(len(targets), 5)
        self.assertEqual([t["target_id"] for t in targets], [f"oc_demo_{i}" for i in range(6, 1, -1)])


class DeployHookTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.hook_state = Path(self._tmp.name) / "hook-state"
        self._env = mock.patch.dict(
            os.environ,
            {
                "YANG_CHANGE_NOTIFICATION_HOOK_STATE": str(self.hook_state),
                "YANG_CHANGE_NOTIFICATION_HOME": str(Path(self._tmp.name) / "state"),
            },
            clear=False,
        )
        self._env.start()
        self.addCleanup(self._env.stop)

    def _hook_payload(self, **overrides):
        payload = {
            "hook_event_name": "PostToolUse",
            "tool_name": "Bash",
            "tool_input": {"command": "bash deploy/deploy.sh"},
            "tool_response": {"stdout": "部署成功\n0 failures"},
            "cwd": "D:\\demo",
            "session_id": "sess_1",
            "prompt_id": "prompt_1",
            "tool_use_id": "tool_1",
        }
        payload.update(overrides)
        return payload

    def test_find_deploy_command_matching(self):
        cases = [
            ("pwsh -File deploy/deploy.ps1", "deploy.ps1"),
            ("bash deploy/deploy-inventory-prod.sh --env prod", "deploy-inventory-prod.sh"),
            ("cd repo && pwsh ./deploy/deploy-blue-green.sh", "deploy-blue-green.sh"),
            ("& 'D:\\proj\\deploy\\deploy.ps1'", "deploy.ps1"),
            (".\\deploy\\deploy.ps1", "deploy.ps1"),
            ("cat log.txt && pwsh deploy/deploy.ps1", "deploy.ps1"),
            ("bash deploy/deploy.sh && echo done", "deploy.sh"),
            ("pwsh deploy/deploy.ps1 -WhatIf", None),
            ("bash deploy/deploy.sh --dry-run", None),
            ("Get-Content deploy/deploy.ps1", None),
            ("cat deploy/deploy.ps1", None),
            ("grep deploy deploy/deploy.sh", None),
            ("git show HEAD:deploy/deploy.ps1", None),
            ("echo deploy/deploy.ps1", None),
            ("python scripts/deploy_check.py", None),
            ("npm run deploy", None),
            ("make deploy", None),
            ("", None),
        ]
        for command, expected in cases:
            with self.subTest(command=command):
                self.assertEqual(deploy_notify_hook.find_deploy_command(command), expected)

    def test_failure_marker_and_response_failed(self):
        safe_lines = [
            "deployment successful",
            "0 errors, 0 failures",
            "no failures",
            "无异常，部署成功",
            "没有失败",
        ]
        for line in safe_lines:
            with self.subTest(line=line):
                self.assertFalse(deploy_notify_hook.find_failure_marker(line))
        failure_lines = [
            "ERROR: connection refused",
            "Traceback (most recent call last):",
            "部署失败，已回滚",
            "Failed to push image",
            "Deploy failed: timeout",
            "rollback completed",
        ]
        for line in failure_lines:
            with self.subTest(line=line):
                self.assertTrue(deploy_notify_hook.find_failure_marker(line))

        self.assertFalse(deploy_notify_hook.response_failed(None))
        self.assertFalse(deploy_notify_hook.response_failed({}))
        self.assertFalse(
            deploy_notify_hook.response_failed({"stdout": "部署成功\n0 failures"})
        )
        self.assertTrue(deploy_notify_hook.response_failed({"interrupted": True}))
        self.assertTrue(deploy_notify_hook.response_failed({"exit_code": 1}))
        self.assertFalse(deploy_notify_hook.response_failed({"exit_code": 0}))
        self.assertTrue(deploy_notify_hook.response_failed({"error": "oops"}))
        self.assertTrue(deploy_notify_hook.response_failed({"stdout": "ERROR boom"}))
        self.assertTrue(deploy_notify_hook.response_failed({"stderr": "部署失败"}))

    def test_process_hook_input_reminder_and_dedupe(self):
        output = deploy_notify_hook.process_hook_input(self._hook_payload())
        self.assertIsNotNone(output)
        hook_output = output["hookSpecificOutput"]
        self.assertEqual(hook_output["hookEventName"], "PostToolUse")
        context = hook_output["additionalContext"]
        self.assertIn("yang-change-notification", context)
        self.assertIn("deploy.sh", context)
        self.assertIn("D:\\demo", context)
        self.assertIn("AskUserQuestion", context)

        again = dict(
            self._hook_payload(),
            tool_use_id="tool_2",
            tool_input={"command": "pwsh -File deploy/deploy.ps1"},
        )
        self.assertIsNone(deploy_notify_hook.process_hook_input(again))
        new_prompt = dict(self._hook_payload(), prompt_id="prompt_2", tool_use_id="tool_3")
        self.assertIsNotNone(deploy_notify_hook.process_hook_input(new_prompt))
        new_session = dict(
            self._hook_payload(),
            session_id="sess_2",
            prompt_id="prompt_1",
            tool_use_id="tool_4",
        )
        self.assertIsNotNone(deploy_notify_hook.process_hook_input(new_session))

        no_prompt = self._hook_payload(session_id="sess_3", tool_use_id="t_a")
        no_prompt.pop("prompt_id")
        self.assertIsNotNone(deploy_notify_hook.process_hook_input(no_prompt))
        no_prompt_again = dict(no_prompt, tool_use_id="t_b")
        self.assertIsNone(deploy_notify_hook.process_hook_input(no_prompt_again))

    def test_process_hook_input_ignores_non_matches(self):
        self.assertIsNotNone(
            deploy_notify_hook.process_hook_input(
                self._hook_payload(
                    tool_name="PowerShell",
                    tool_input={"command": "pwsh -File deploy/deploy.ps1"},
                )
            )
        )
        session_index = 1
        cases = [
            ("non-read tool", {"tool_name": "Read"}),
            ("background", {"tool_input": {"command": "bash deploy/deploy.sh", "run_in_background": True}}),
            ("whatif", {"tool_input": {"command": "pwsh deploy/deploy.ps1 -WhatIf"}}),
            ("dry run", {"tool_input": {"command": "bash deploy/deploy.sh --dry-run"}}),
            ("read only", {"tool_input": {"command": "cat deploy/deploy.ps1"}}),
            ("git", {"tool_input": {"command": "git log -- deploy/deploy.ps1"}}),
            ("failed output", {"tool_response": {"stdout": "部署失败"}}),
            ("interrupted", {"tool_response": {"interrupted": True}}),
            ("non deploy", {"tool_input": {"command": "npm test"}}),
            ("stop event", {"hook_event_name": "Stop"}),
            ("missing command", {"tool_input": {}}),
            ("bad tool_input", {"tool_input": "bash deploy/deploy.sh"}),
        ]
        for label, overrides in cases:
            with self.subTest(label):
                payload = self._hook_payload(
                    session_id=f"sess_case_{session_index}", prompt_id="p", tool_use_id="t"
                )
                payload.update(overrides)
                session_index += 1
                self.assertIsNone(deploy_notify_hook.process_hook_input(payload))
        for malformed in (None, [], "text", {}, {"tool_name": "Bash"}):
            self.assertIsNone(deploy_notify_hook.process_hook_input(malformed))

    def test_hook_script_subprocess_exit_zero(self):
        script = SKILL_ROOT / "scripts" / "deploy_notify_hook.py"
        env = dict(os.environ)
        env["YANG_CHANGE_NOTIFICATION_HOOK_STATE"] = str(self.hook_state)
        payload = json.dumps(self._hook_payload(session_id="sub_sess", prompt_id="sub_p", tool_use_id="sub_t"), ensure_ascii=False)
        completed = subprocess.run(
            [sys.executable, str(script)],
            input=payload.encode("utf-8"),
            capture_output=True,
            env=env,
            timeout=30,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        output = json.loads(completed.stdout.decode("utf-8"))
        self.assertEqual(output["hookSpecificOutput"]["hookEventName"], "PostToolUse")
        self.assertIn("yang-change-notification", output["hookSpecificOutput"]["additionalContext"])

        bad = subprocess.run(
            [sys.executable, str(script)],
            input=b"not json",
            capture_output=True,
            env=env,
            timeout=30,
        )
        self.assertEqual(bad.returncode, 0)
        self.assertEqual(bad.stdout, b"")

        silent = subprocess.run(
            [sys.executable, str(script)],
            input=json.dumps({"tool_name": "Read"}).encode("utf-8"),
            capture_output=True,
            env=env,
            timeout=30,
        )
        self.assertEqual(silent.returncode, 0)
        self.assertEqual(silent.stdout, b"")


class RepoIntegrationTest(unittest.TestCase):
    def test_hooks_json_points_to_hook_script(self):
        config = json.loads(HOOKS_PATH.read_text(encoding="utf-8"))
        handlers = config["hooks"]["PostToolUse"]
        self.assertEqual(len(handlers), 1)
        self.assertEqual(handlers[0]["matcher"], "Bash|PowerShell")
        hook = handlers[0]["hooks"][0]
        self.assertEqual(hook["type"], "command")
        self.assertEqual(hook["timeout"], 15)
        self.assertIn("CLAUDE_PLUGIN_ROOT", hook["command"])
        self.assertIn(
            "skills/yang-change-notification/scripts/deploy_notify_hook.py",
            hook["command"],
        )
        self.assertTrue(
            (SKILL_ROOT / "scripts" / "deploy_notify_hook.py").is_file()
        )

    def test_evals_and_trigger_fixtures(self):
        evals = json.loads(
            (SKILL_ROOT / "evals" / "evals.json").read_text(encoding="utf-8")
        )
        self.assertEqual(evals["skill_name"], "yang-change-notification")
        self.assertEqual(len(evals["evals"]), 13)
        self.assertEqual(
            [item["id"] for item in evals["evals"]], list(range(13))
        )
        for item in evals["evals"]:
            self.assertTrue(item["prompt"].strip())
            self.assertTrue(item["expected_output"].strip())
            self.assertGreaterEqual(len(item["assertions"]), 4)
            self.assertTrue(all(assertion.strip() for assertion in item["assertions"]))

        triggers = json.loads(
            (SKILL_ROOT / "evals" / "trigger_queries.json").read_text(encoding="utf-8")
        )
        self.assertEqual(triggers["skill"], "yang-change-notification")
        queries = triggers["queries"]
        self.assertEqual(len(queries), 12)
        self.assertEqual(sum(1 for q in queries if q["should_trigger"]), 6)
        self.assertEqual(sum(1 for q in queries if not q["should_trigger"]), 6)
        for query in queries:
            self.assertTrue(query["query"].strip())
            self.assertIn(query["language"], ("zh", "en"))
            self.assertTrue(query["note"].strip())

    def test_readme_and_changelog_reference_new_skill(self):
        readme = (REPO_ROOT / "README.md").read_text(encoding="utf-8")
        changelog = (REPO_ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
        self.assertIn("yang-change-notification", readme)
        self.assertIn("## [1.4.0]", changelog)
        self.assertIn("yang-change-notification", changelog)


if __name__ == "__main__":
    unittest.main()
