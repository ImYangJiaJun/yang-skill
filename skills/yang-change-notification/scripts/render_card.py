#!/usr/bin/env python3
"""Render the fixed Feishu Card 2.0 change-notification template.

The agent prepares a small JSON payload from read-only sources; this script
fills the fixed template and enforces deterministic safety checks. It never
calls Feishu or reads chat/table data itself.

Usage:
    python render_card.py --input payload.json --output card.json
    python render_card.py --input payload.json            # print card JSON
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlsplit

SKILL_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_TEMPLATE = SKILL_ROOT / "assets" / "change-card.json"

MAX_ITEMS = 10
MAX_ITEM_CHARS = 100
MAX_SOURCE_NAME_CHARS = 40
MAX_ELEMENTS = 200
MAX_CARD_BYTES = 30 * 1024
MAX_PROJECT_CHARS = 80
MAX_TIME_CHARS = 40
MAX_DEPLOY_INFO_CHARS = 160
MAX_SYSTEM_URL_CHARS = 500

PLACEHOLDER_RE = re.compile(r"\{\{([a-z0-9_]+)\}\}")
ELEMENT_ID_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_]{0,19}$")
CONTROL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
AT_MENTION_RE = re.compile(r"<(?=/?at\b)", re.IGNORECASE)
RECORD_URL_CHARS_RE = re.compile(r"^[A-Za-z0-9._~:/?&=+%-]+$")
RECORD_URL_PATH_RE = re.compile(r"^/base/[A-Za-z0-9_-]+$")
SYSTEM_URL_CHARS_RE = re.compile(r"^[A-Za-z0-9._~:/?#@!$&*+,;=%-]+$")
SENSITIVE_URL_QUERY_RE = re.compile(
    r"(?:^|[?&])(?:access_token|token|password|passwd|secret|signature)=",
    re.IGNORECASE,
)
FEISHU_HOST_SUFFIXES = ("feishu.cn", "larksuite.com", "larkoffice.com")
MARKDOWN_ESCAPES = {
    "&": "&#38;",
    "<": "&#60;",
    ">": "&#62;",
    "*": "&#42;",
    "~": "&#126;",
    "[": "&#91;",
    "]": "&#93;",
    "(": "&#40;",
    ")": "&#41;",
    "#": "&#35;",
    ":": "&#58;",
    "_": "&#95;",
    "`": "&#96;",
}

SECRET_PATTERNS = (
    ("私钥", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("API 密钥", re.compile(r"\b(?:sk|rk)-[A-Za-z0-9_-]{16,}\b")),
    (
        "GitHub 令牌",
        re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b"),
    ),
    ("Slack 令牌", re.compile(r"\bxox[abprs]-[A-Za-z0-9-]{10,}\b")),
    ("云访问密钥", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    (
        "JWT",
        re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"),
    ),
    ("飞书令牌", re.compile(r"\b[tu]-[A-Za-z0-9]{20,}\b")),
)

PAYLOAD_KEYS = {
    "project_name",
    "deploy_time",
    "deploy_info",
    "scope",
    "allow_private_in_group",
    "system_url",
    "completed",
    "questions",
}


class RenderError(ValueError):
    """The payload or template cannot be rendered safely."""


def _collapse(text: str) -> str:
    return " ".join(text.split())


def sanitize_text(text: str) -> str:
    """Normalize user/table text for plain_text insertion."""
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = CONTROL_RE.sub("", text)
    text = _collapse(text)
    # Neutralize Feishu mention markup while keeping the visible characters.
    return AT_MENTION_RE.sub("< ", text)


def _truncate(text: str, limit: int = MAX_ITEM_CHARS) -> str:
    if len(text) <= limit:
        return text
    return text[: limit - 1].rstrip() + "…"


def _markdown_escape(text: str) -> str:
    return "".join(MARKDOWN_ESCAPES.get(char, char) for char in text)


def _is_feishu_host(host: str) -> bool:
    lowered = host.lower()
    return any(
        lowered == suffix or lowered.endswith("." + suffix)
        for suffix in FEISHU_HOST_SUFFIXES
    )


def validate_record_url(value: Any, where: str) -> str:
    """Validate an optional Feishu Base record link; empty means no link."""
    if not isinstance(value, str):
        raise RenderError(f"{where} 必须是字符串")
    url = value.strip()
    if not url:
        return ""
    if len(url) > 500:
        raise RenderError(f"{where} 超过 500 字符上限")
    if not RECORD_URL_CHARS_RE.fullmatch(url):
        raise RenderError(f"{where} 含有不允许的字符，必须是规范的飞书记录链接")
    try:
        parts = urlsplit(url)
    except ValueError as exc:
        raise RenderError(f"{where} 不是合法 URL") from exc
    host = (parts.hostname or "").lower()
    if (
        parts.scheme != "https"
        or not host
        or parts.netloc.lower() != host
        or parts.username is not None
        or parts.password is not None
        or not _is_feishu_host(host)
    ):
        raise RenderError(f"{where} 必须是 https://<飞书域名>/base/... 的链接")
    if not RECORD_URL_PATH_RE.fullmatch(parts.path) or parts.fragment:
        raise RenderError(f"{where} 必须是飞书 Base 记录链接")
    params = parse_qs(parts.query, keep_blank_values=False)
    if (
        len(params.get("table", [])) != 1
        or len(params.get("record", [])) != 1
        or ("view" in params and len(params["view"]) != 1)
    ):
        raise RenderError(f"{where} 必须包含唯一的 table 与 record 参数")
    return url


def validate_system_url(value: Any, where: str) -> str:
    """Validate an optional system access URL; empty means no link."""
    if not isinstance(value, str):
        raise RenderError(f"{where} 必须是字符串")
    url = value.strip()
    if not url:
        return ""
    if len(url) > MAX_SYSTEM_URL_CHARS:
        raise RenderError(f"{where} 超过 {MAX_SYSTEM_URL_CHARS} 字符上限")
    if not SYSTEM_URL_CHARS_RE.fullmatch(url):
        raise RenderError(f"{where} 含有不允许的字符，必须是规范的 http(s) 链接")
    try:
        parts = urlsplit(url)
    except ValueError as exc:
        raise RenderError(f"{where} 不是合法 URL") from exc
    if (
        parts.scheme.lower() not in ("http", "https")
        or not parts.hostname
        or parts.username is not None
        or parts.password is not None
    ):
        raise RenderError(
            f"{where} 必须是 http:// 或 https:// 开头的系统访问地址，且不能包含账号密码"
        )
    if SENSITIVE_URL_QUERY_RE.search(parts.query):
        raise RenderError(f"{where} 不能包含令牌、密码或签名参数")
    return url


def _require_string(
    value: Any,
    name: str,
    *,
    max_len: int | None = None,
    allow_empty: bool = False,
) -> str:
    if not isinstance(value, str):
        raise RenderError(f"{name} 必须是字符串")
    cleaned = sanitize_text(value)
    if not cleaned:
        if allow_empty:
            return ""
        raise RenderError(f"{name} 不能为空")
    if max_len is not None and len(cleaned) > max_len:
        raise RenderError(f"{name} 超过 {max_len} 字符上限")
    return cleaned


def _find_secret(text: str) -> str | None:
    for name, pattern in SECRET_PATTERNS:
        if pattern.search(text):
            return name
    return None


def validate_payload(payload: Any) -> dict[str, Any]:
    """Validate and normalize the renderer payload."""
    if not isinstance(payload, dict):
        raise RenderError("payload 必须是 JSON 对象")
    extra = sorted(set(payload) - PAYLOAD_KEYS)
    if extra:
        raise RenderError(f"payload 包含未知字段: {', '.join(extra)}")

    project_name = _require_string(
        payload.get("project_name"), "project_name", max_len=MAX_PROJECT_CHARS
    )
    deploy_time = _require_string(
        payload.get("deploy_time"), "deploy_time", max_len=MAX_TIME_CHARS
    )
    deploy_info = _require_string(
        payload.get("deploy_info", ""), "deploy_info", allow_empty=True
    )
    if len(deploy_info) > MAX_DEPLOY_INFO_CHARS:
        deploy_info = _truncate(deploy_info, MAX_DEPLOY_INFO_CHARS)
    if not deploy_info:
        deploy_info = "未提供"

    system_url = ""
    if payload.get("system_url") is not None:
        system_url = validate_system_url(payload.get("system_url"), "system_url")

    scope = payload.get("scope")
    if scope not in ("user", "group"):
        raise RenderError("scope 必须是 'user' 或 'group'")
    allow_private = payload.get("allow_private_in_group", False)
    if not isinstance(allow_private, bool):
        raise RenderError("allow_private_in_group 必须是布尔值")

    completed_raw = payload.get("completed", [])
    if not isinstance(completed_raw, list):
        raise RenderError("completed 必须是数组")
    completed: list[dict[str, str]] = []
    for index, item in enumerate(completed_raw, 1):
        where = f"completed[{index}]"
        if not isinstance(item, dict):
            raise RenderError(f"{where} 必须是对象")
        item_extra = sorted(set(item) - {"title", "record_id", "record_url"})
        if item_extra:
            raise RenderError(f"{where} 包含未知字段: {', '.join(item_extra)}")
        title = _require_string(item.get("title"), f"{where}.title")
        record_id = ""
        if "record_id" in item:
            record_id = _require_string(item.get("record_id"), f"{where}.record_id")
        record_url = ""
        if item.get("record_url") is not None:
            record_url = validate_record_url(
                item.get("record_url"), f"{where}.record_url"
            )
        completed.append(
            {"title": title, "record_id": record_id, "record_url": record_url}
        )

    questions_raw = payload.get("questions", [])
    if not isinstance(questions_raw, list):
        raise RenderError("questions 必须是数组")
    questions: list[dict[str, str]] = []
    for index, item in enumerate(questions_raw, 1):
        where = f"questions[{index}]"
        if not isinstance(item, dict):
            raise RenderError(f"{where} 必须是对象")
        item_extra = sorted(set(item) - {"text", "source", "message_id", "source_name"})
        if item_extra:
            raise RenderError(f"{where} 包含未知字段: {', '.join(item_extra)}")
        text = _require_string(item.get("text"), f"{where}.text")
        source = item.get("source")
        if source not in ("group", "private"):
            raise RenderError(f"{where}.source 必须是 'group' 或 'private'")
        message_id = ""
        if "message_id" in item:
            message_id = _require_string(item.get("message_id"), f"{where}.message_id")
        source_name = ""
        if item.get("source_name") is not None:
            source_name = _require_string(
                item.get("source_name"), f"{where}.source_name", allow_empty=True
            )
            if len(source_name) > MAX_SOURCE_NAME_CHARS:
                source_name = _truncate(source_name, MAX_SOURCE_NAME_CHARS)
        questions.append(
            {
                "text": text,
                "source": source,
                "message_id": message_id,
                "source_name": source_name,
            }
        )

    if not completed and not questions:
        raise RenderError("没有可通知的已完成需求或已处理问题，不渲染空卡片。")

    if (
        scope == "group"
        and not allow_private
        and any(item["source"] == "private" for item in questions)
    ):
        raise RenderError(
            "群聊卡片默认不能包含私聊来源的问题；请先从群聊卡片移除，"
            "仅在用户明确确认共享后才设置 allow_private_in_group=true。"
        )

    dynamic_texts = [project_name, deploy_time, deploy_info]
    if system_url:
        dynamic_texts.append(system_url)
    dynamic_texts.extend(item["title"] for item in completed)
    dynamic_texts.extend(item["text"] for item in questions)
    dynamic_texts.extend(item["source_name"] for item in questions if item["source_name"])
    dynamic_texts.extend(
        value
        for item in completed
        for value in (item["record_id"], item["record_url"])
        if value
    )
    dynamic_texts.extend(
        value
        for item in questions
        for value in (item["message_id"],)
        if value
    )
    for text in dynamic_texts:
        found = _find_secret(text)
        if found:
            raise RenderError(f"检测到疑似敏感凭据（{found}），已拒绝渲染；请移除敏感内容。")

    return {
        "project_name": project_name,
        "deploy_time": deploy_time,
        "deploy_info": deploy_info,
        "system_url": system_url,
        "scope": scope,
        "allow_private_in_group": allow_private,
        "completed": completed,
        "questions": questions,
    }


def _format_items(
    completed: list[dict[str, str]], questions: list[dict[str, str]]
) -> tuple[str, str]:
    completed_lines: list[str] = []
    for index, item in enumerate(completed[:MAX_ITEMS], 1):
        title = _markdown_escape(_truncate(item["title"]))
        if item.get("record_url"):
            label = f"[{title}]({item['record_url']})"
        else:
            label = title
        completed_lines.append(f"{index}. {label}")
    if len(completed) > MAX_ITEMS:
        completed_lines.append(f"另有 {len(completed) - MAX_ITEMS} 项未展示")
    completed_text = "\n".join(completed_lines) if completed_lines else ""

    question_lines: list[str] = []
    for index, item in enumerate(questions[:MAX_ITEMS], 1):
        source_tag = "群聊" if item["source"] == "group" else "私聊"
        if item.get("source_name"):
            source_tag = f"{source_tag}·{item['source_name']}"
        question_lines.append(f"{index}. [{source_tag}] {_truncate(item['text'])}")
    if len(questions) > MAX_ITEMS:
        question_lines.append(f"另有 {len(questions) - MAX_ITEMS} 项未展示")
    questions_text = "\n".join(question_lines) if question_lines else ""
    return completed_text, questions_text


def _summary_content(project_name: str, completed_count: int, question_count: int) -> str:
    if completed_count:
        detail = f"本次完成 {completed_count} 项需求"
        if question_count:
            detail += f"、处理 {question_count} 个问题"
    else:
        detail = f"本次处理 {question_count} 个问题"
    return f"部署完成通知：{project_name} {detail}"


def _hide_empty_sections(
    card: dict[str, Any],
    has_completed: bool,
    has_questions: bool,
    has_system_url: bool,
) -> None:
    """Drop empty stat tiles, section headings/items, and empty system link."""
    body = card.get("body")
    elements = body.get("elements") if isinstance(body, dict) else None
    if not isinstance(elements, list):
        raise RenderError("卡片 body.elements 无效")
    stats = next(
        (
            element
            for element in elements
            if isinstance(element, dict) and element.get("element_id") == "stats_block"
        ),
        None,
    )
    columns = stats.get("columns") if isinstance(stats, dict) else None
    if isinstance(columns, list) and len(columns) == 2:
        if not has_completed:
            stats["columns"] = [columns[1]]
        elif not has_questions:
            stats["columns"] = [columns[0]]
    hidden_ids: set[str] = set()
    if not has_completed:
        hidden_ids.update(("completed_title", "completed_items"))
    if not has_questions:
        hidden_ids.update(("questions_title", "questions_items"))
    if not has_system_url:
        hidden_ids.add("system_link")
    if hidden_ids:
        body["elements"] = [
            element
            for element in elements
            if not (
                isinstance(element, dict)
                and element.get("element_id") in hidden_ids
            )
        ]


def _fill_string(text: str, values: dict[str, str], seen: set[str]) -> str:
    def replace(match: re.Match[str]) -> str:
        key = match.group(1)
        if key not in values:
            raise RenderError(f"模板包含未知占位符: {key}")
        seen.add(key)
        return values[key]

    return PLACEHOLDER_RE.sub(replace, text)


def _fill_node(node: Any, values: dict[str, str], seen: set[str]) -> Any:
    if isinstance(node, dict):
        return {key: _fill_node(value, values, seen) for key, value in node.items()}
    if isinstance(node, list):
        return [_fill_node(value, values, seen) for value in node]
    if isinstance(node, str):
        return _fill_string(node, values, seen)
    return node


def _walk_components(elements: Any):
    if not isinstance(elements, list):
        return
    for element in elements:
        if not isinstance(element, dict):
            continue
        yield element
        for key in ("elements", "columns"):
            yield from _walk_components(element.get(key))


def _iter_strings(node: Any):
    if isinstance(node, dict):
        for value in node.values():
            yield from _iter_strings(value)
    elif isinstance(node, list):
        for value in node:
            yield from _iter_strings(value)
    elif isinstance(node, str):
        yield node


def _contains_markdown_tag(node: Any) -> bool:
    if isinstance(node, dict):
        if node.get("tag") == "lark_md":
            return True
        return any(_contains_markdown_tag(value) for value in node.values())
    if isinstance(node, list):
        return any(_contains_markdown_tag(value) for value in node)
    return False


def validate_card(card: Any) -> dict[str, Any]:
    """Validate the rendered card against the fixed Card 2.0 constraints."""
    if not isinstance(card, dict):
        raise RenderError("卡片必须是 JSON 对象")
    if card.get("schema") != "2.0":
        raise RenderError("卡片 schema 必须是字符串 '2.0'")
    for key in ("header", "body"):
        if not isinstance(card.get(key), dict):
            raise RenderError(f"卡片缺少 {key}")
    header = card["header"]
    title = header.get("title")
    if not isinstance(title, dict) or not isinstance(title.get("content"), str):
        raise RenderError("卡片缺少 header.title.content")
    if not title["content"].strip():
        raise RenderError("卡片标题不能为空")
    body = card["body"]
    elements = body.get("elements")
    if not isinstance(elements, list) or not elements:
        raise RenderError("卡片 body.elements 不能为空")

    seen_ids: set[str] = set()
    count = 0
    for element in _walk_components(elements):
        count += 1
        element_id = element.get("element_id")
        if element_id is None:
            continue
        if not isinstance(element_id, str) or not ELEMENT_ID_RE.fullmatch(element_id):
            raise RenderError(f"非法 element_id: {element_id!r}")
        if element_id in seen_ids:
            raise RenderError(f"element_id 重复: {element_id}")
        seen_ids.add(element_id)
    if count > MAX_ELEMENTS:
        raise RenderError(f"卡片元素数 {count} 超过上限 {MAX_ELEMENTS}")

    for text in _iter_strings(card):
        if "{{" in text or "}}" in text:
            raise RenderError("卡片仍包含双花括号，可能存在未替换占位符或非法动态内容")
    if _contains_markdown_tag(card):
        raise RenderError(
            "卡片不得使用 lark_md 标签；动态文本只能放入 plain_text 或固定 completed_items / system_link markdown 组件"
        )

    compact = json.dumps(card, ensure_ascii=False, separators=(",", ":"))
    size = len(compact.encode("utf-8"))
    if size > MAX_CARD_BYTES:
        raise RenderError(f"卡片大小 {size} 字节超过上限 {MAX_CARD_BYTES}")

    return {
        "elements": count,
        "bytes": size,
        "content_hash": hashlib.sha256(compact.encode("utf-8")).hexdigest(),
    }


def render_card(template: Any, payload: Any) -> tuple[dict[str, Any], dict[str, Any]]:
    """Render the template with payload and return (card, summary)."""
    if not isinstance(template, dict):
        raise RenderError("模板必须是 JSON 对象")
    normalized = validate_payload(payload)
    completed_text, questions_text = _format_items(
        normalized["completed"], normalized["questions"]
    )
    values = {
        "project_name": normalized["project_name"],
        "deploy_time": normalized["deploy_time"],
        "deploy_info": normalized["deploy_info"],
        "completed_count": str(len(normalized["completed"])),
        "question_count": str(len(normalized["questions"])),
        "completed_items": completed_text,
        "questions_items": questions_text,
        "system_link": (
            f"系统访问地址：[打开系统]({normalized['system_url']})"
            if normalized["system_url"]
            else ""
        ),
        "summary_content": _summary_content(
            normalized["project_name"],
            len(normalized["completed"]),
            len(normalized["questions"]),
        ),
    }
    template_keys = set(PLACEHOLDER_RE.findall(json.dumps(template, ensure_ascii=False)))
    unknown = sorted(template_keys - set(values))
    missing = sorted(set(values) - template_keys)
    if unknown:
        raise RenderError(f"模板包含未知占位符: {', '.join(unknown)}")
    if missing:
        raise RenderError(f"模板缺少占位符: {', '.join(missing)}")

    seen: set[str] = set()
    card = _fill_node(template, values, seen)
    if seen != set(values):
        raise RenderError("模板占位符未被完整替换")
    _hide_empty_sections(
        card,
        bool(normalized["completed"]),
        bool(normalized["questions"]),
        bool(normalized["system_url"]),
    )
    stats = validate_card(card)
    summary = {
        "ok": True,
        "project_name": normalized["project_name"],
        "scope": normalized["scope"],
        "completed_count": len(normalized["completed"]),
        "question_count": len(normalized["questions"]),
        "elements": stats["elements"],
        "bytes": stats["bytes"],
        "content_hash": stats["content_hash"],
    }
    return card, summary


def load_json_file(path_text: str) -> Any:
    if path_text == "-":
        raw = sys.stdin.read()
    else:
        path = Path(path_text)
        raw = path.read_text(encoding="utf-8-sig")
    return json.loads(raw)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="渲染固定飞书 Card 2.0 部署完成通知卡片")
    parser.add_argument("--input", required=True, help="payload JSON 文件路径，或 - 读取 stdin")
    parser.add_argument("--output", help="输出卡片 JSON 文件路径；省略则打印卡片 JSON")
    parser.add_argument("--template", default=str(DEFAULT_TEMPLATE), help="卡片模板路径")
    args = parser.parse_args(argv)
    try:
        payload = load_json_file(args.input)
        template = json.loads(
            Path(args.template).read_text(encoding="utf-8-sig")
        )
        card, summary = render_card(template, payload)
    except RenderError as exc:
        print(f"render_card: {exc}", file=sys.stderr)
        return 2
    except (OSError, json.JSONDecodeError) as exc:
        print(f"render_card: 无法读取输入: {exc}", file=sys.stderr)
        return 2

    if not args.output:
        print(json.dumps(card, ensure_ascii=False, indent=2))
        return 0
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(
        json.dumps(card, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    summary["output"] = str(output)
    print(json.dumps(summary, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
