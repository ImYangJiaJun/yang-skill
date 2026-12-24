#!/usr/bin/env python3
"""Private ledger, requirement-table profile, and watermark helper.

State lives outside the skill repository (LOCALAPPDATA on Windows, XDG state
on POSIX; override with YANG_CHANGE_NOTIFICATION_HOME). This script performs
local bookkeeping only: it never calls Feishu and never writes requirements.

Usage examples:
    python notify_state.py profile-set --project demo --json @profile.json
    python notify_state.py profile-get --project demo
    python notify_state.py pending --project demo --records records.json
    python notify_state.py key --project demo --content-hash H --target-type group --target-id oc_demo
    python notify_state.py check-duplicate --project demo --content-hash H --target-type group --target-id oc_demo
    python notify_state.py record --project demo --content-hash H --target-type group --target-id oc_demo \
        --idempotency-key KEY --status pending
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from urllib.parse import urlencode, urlsplit

STATE_ENV = "YANG_CHANGE_NOTIFICATION_HOME"
STATUSES = ("pending", "sent", "unknown", "failed")
TARGET_TYPES = ("user", "group")
COMPLETION_KINDS = ("checkbox", "select", "text")
MAX_TARGETS = 5
MAX_KEY_CHARS = 50
MAX_SYSTEM_URL_CHARS = 500
SYSTEM_URL_CHARS_RE = re.compile(r"^[A-Za-z0-9._~:/?#@!$&*+,;=%-]+$")
SENSITIVE_URL_QUERY_RE = re.compile(
    r"(?:^|[?&])(?:access_token|token|password|passwd|secret|signature)=",
    re.IGNORECASE,
)
FEISHU_HOST_SUFFIXES = ("feishu.cn", "larksuite.com", "larkoffice.com")
ORIGIN_RE = re.compile(
    r"^https://([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?"
    r"(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+)$"
)
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9_-]+$")

PROFILE_KEYS = {
    "source_kind",
    "locator",
    "title_field",
    "completion_field",
    "completion_kind",
    "completion_value",
    "notes",
    "system_url",
}
PROFILE_READONLY_KEYS = {"notified_record_ids", "created_at", "updated_at"}


class StateError(ValueError):
    """Invalid input or inconsistent state."""


def state_dir() -> Path:
    override = os.environ.get(STATE_ENV)
    if override:
        return Path(override).expanduser()
    if os.name == "nt":
        base = os.environ.get("LOCALAPPDATA")
        root = Path(base) if base else Path.home() / "AppData" / "Local"
        return root / "yang-skill" / "change-notification"
    xdg = os.environ.get("XDG_STATE_HOME")
    root = Path(xdg).expanduser() if xdg else Path.home() / ".local" / "state"
    return root / "yang-skill" / "change-notification"


def state_path() -> Path:
    return state_dir() / "state.json"


def _empty_state() -> dict[str, Any]:
    return {
        "schema": 1,
        "profiles": {},
        "deliveries": [],
        "last_targets": [],
        "last_notified_at": {},
    }


def load_state() -> dict[str, Any]:
    path = state_path()
    if not path.exists():
        return _empty_state()
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise StateError(f"无法读取状态文件 {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise StateError("状态文件格式无效：根节点必须是对象")
    for key, value in _empty_state().items():
        data.setdefault(key, value)
    if (
        not isinstance(data.get("profiles"), dict)
        or not isinstance(data.get("deliveries"), list)
        or not isinstance(data.get("last_targets"), list)
        or not isinstance(data.get("last_notified_at"), dict)
    ):
        raise StateError("状态文件结构无效")
    return data


def save_state(state: dict[str, Any]) -> None:
    directory = state_dir()
    directory.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix="state.", suffix=".tmp", dir=str(directory))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            json.dump(state, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        try:
            os.chmod(tmp_name, 0o600)
        except OSError:
            pass
        os.replace(tmp_name, state_path())
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def utc_now() -> str:
    return (
        datetime.now(timezone.utc)
        .replace(microsecond=0)
        .isoformat()
        .replace("+00:00", "Z")
    )


def _nonempty(value: Any, name: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise StateError(f"{name} 必须是非空字符串")
    return value.strip()


def _optional_str(value: Any, name: str) -> str:
    if value is None:
        return ""
    if not isinstance(value, str):
        raise StateError(f"{name} 必须是字符串")
    return value.strip()


def _split_csv(value: Any) -> list[str]:
    if value is None:
        return []
    items = value if isinstance(value, list) else str(value).split(",")
    result: list[str] = []
    for item in items:
        if not isinstance(item, str):
            raise StateError("列表项必须是字符串")
        cleaned = item.strip()
        if cleaned and cleaned not in result:
            result.append(cleaned)
    return result


def _target_type(value: Any) -> str:
    if value not in TARGET_TYPES:
        raise StateError("target_type 必须是 'user' 或 'group'")
    return value


def _is_feishu_host(host: str) -> bool:
    lowered = host.lower()
    return any(
        lowered == suffix or lowered.endswith("." + suffix)
        for suffix in FEISHU_HOST_SUFFIXES
    )


def _valid_origin(value: Any) -> bool:
    if not isinstance(value, str):
        return False
    match = ORIGIN_RE.fullmatch(value)
    return bool(match) and _is_feishu_host(match.group(1))


def build_record_url(profile: Any, record_id: str) -> str | None:
    """Build a Feishu Base record link when the profile has enough info."""
    if not isinstance(profile, dict) or profile.get("source_kind") != "base":
        return None
    if not isinstance(record_id, str) or not SAFE_ID_RE.fullmatch(record_id):
        return None
    locator = profile.get("locator")
    if not isinstance(locator, dict):
        return None
    origin = locator.get("origin")
    base_token = locator.get("base_token")
    table_id = locator.get("table_id")
    view_id = locator.get("view_id")
    if not all(
        isinstance(value, str) and value
        for value in (origin, base_token, table_id)
    ):
        return None
    if not _valid_origin(origin):
        return None
    if not SAFE_ID_RE.fullmatch(base_token) or not SAFE_ID_RE.fullmatch(table_id):
        return None
    if view_id is not None and (
        not isinstance(view_id, str) or not SAFE_ID_RE.fullmatch(view_id)
    ):
        return None
    query = [("table", table_id)]
    if view_id:
        query.append(("view", view_id))
    query.append(("record", record_id))
    return f"{origin}/base/{base_token}?{urlencode(query)}"


def validate_system_url(value: Any, name: str = "system_url") -> str:
    """Validate an optional project system access URL."""
    if value is None:
        return ""
    if not isinstance(value, str):
        raise StateError(f"{name} 必须是字符串")
    url = value.strip()
    if not url:
        return ""
    if len(url) > MAX_SYSTEM_URL_CHARS:
        raise StateError(f"{name} 超过 {MAX_SYSTEM_URL_CHARS} 字符上限")
    if not SYSTEM_URL_CHARS_RE.fullmatch(url):
        raise StateError(f"{name} 含有不允许的字符，必须是规范的 http(s) 链接")
    try:
        parts = urlsplit(url)
    except ValueError as exc:
        raise StateError(f"{name} 不是合法 URL") from exc
    if (
        parts.scheme.lower() not in ("http", "https")
        or not parts.hostname
        or parts.username is not None
        or parts.password is not None
    ):
        raise StateError(
            f"{name} 必须是 http:// 或 https:// 开头的系统访问地址，且不能包含账号密码"
        )
    if SENSITIVE_URL_QUERY_RE.search(parts.query):
        raise StateError(f"{name} 不能包含令牌、密码或签名参数")
    return url


def validate_profile(config: Any) -> dict[str, Any]:
    if not isinstance(config, dict):
        raise StateError("profile 必须是 JSON 对象")
    extra = sorted(set(config) - PROFILE_KEYS - PROFILE_READONLY_KEYS)
    if extra:
        raise StateError(f"profile 包含未知字段: {', '.join(extra)}")

    source_kind = _nonempty(config.get("source_kind"), "source_kind")
    locator_raw = config.get("locator", {})
    if locator_raw is None:
        locator_raw = {}
    if not isinstance(locator_raw, dict):
        raise StateError("locator 必须是对象")
    locator: dict[str, str] = {}
    for key, value in locator_raw.items():
        if not isinstance(key, str) or not key.strip():
            raise StateError("locator 的键必须是非空字符串")
        if not isinstance(value, str):
            raise StateError(f"locator.{key} 必须是字符串")
        if value.strip():
            locator[key.strip()] = value.strip()
    if source_kind == "base":
        for required in ("base_token", "table_id"):
            if not locator.get(required):
                raise StateError(f"source_kind=base 时 locator 必须包含 {required}")
        if "origin" in locator and not _valid_origin(locator["origin"]):
            raise StateError(
                "locator.origin 必须是 https://<飞书租户域名>（仅协议与域名，不含路径或查询参数）"
            )
        if "view_id" in locator and not SAFE_ID_RE.fullmatch(locator["view_id"]):
            raise StateError("locator.view_id 只能包含字母、数字、下划线和连字符")
    elif source_kind == "sheet":
        for required in ("spreadsheet_token", "sheet_id"):
            if not locator.get(required):
                raise StateError(f"source_kind=sheet 时 locator 必须包含 {required}")

    if source_kind == "manual":
        title_field = _optional_str(config.get("title_field"), "title_field") or "需求标题"
        completion_field = _optional_str(config.get("completion_field"), "completion_field") or "完成"
        kind = config.get("completion_kind") or "checkbox"
    else:
        title_field = _nonempty(config.get("title_field"), "title_field")
        completion_field = _nonempty(config.get("completion_field"), "completion_field")
        kind = config.get("completion_kind")
    if kind not in COMPLETION_KINDS:
        raise StateError("completion_kind 必须是 checkbox、select 或 text")
    value = config.get("completion_value", "")
    if kind == "checkbox":
        if value is None or (isinstance(value, str) and not value.strip()):
            value = "true"
        if not isinstance(value, str):
            raise StateError("completion_value 必须是字符串")
        value = value.strip().lower()
    else:
        value = _nonempty(value, "completion_value")
    notes = _optional_str(config.get("notes"), "notes")
    system_url = validate_system_url(config.get("system_url"), "system_url")
    return {
        "source_kind": source_kind,
        "locator": locator,
        "title_field": title_field,
        "completion_field": completion_field,
        "completion_kind": kind,
        "completion_value": value,
        "notes": notes,
        "system_url": system_url,
    }


def load_json_arg(value: str) -> Any:
    if value == "-":
        raw = sys.stdin.read()
    elif value.startswith("@"):
        raw = Path(value[1:]).read_text(encoding="utf-8-sig")
    else:
        raw = value
    return json.loads(raw)


def load_json_file(value: str) -> Any:
    if value == "-":
        raw = sys.stdin.read()
    else:
        raw = Path(value).read_text(encoding="utf-8-sig")
    return json.loads(raw)


def _delivery_matches(delivery: dict[str, Any], key: tuple[str, str, str, str]) -> bool:
    project, content_hash, target_type, target_id = key
    return (
        delivery.get("project") == project
        and delivery.get("content_hash") == content_hash
        and delivery.get("target_type") == target_type
        and delivery.get("target_id") == target_id
    )


def cmd_status(_args: argparse.Namespace) -> dict[str, Any]:
    state = load_state()
    profiles: dict[str, Any] = {}
    for project, profile in sorted(state["profiles"].items()):
        if not isinstance(profile, dict):
            continue
        summary = {
            key: profile.get(key)
            for key in (
                "source_kind",
                "locator",
                "title_field",
                "completion_field",
                "completion_kind",
                "completion_value",
                "notes",
                "system_url",
            )
        }
        watermark = profile.get("notified_record_ids")
        summary["notified_count"] = len(watermark) if isinstance(watermark, list) else 0
        summary["updated_at"] = profile.get("updated_at")
        profiles[project] = summary
    return {
        "ok": True,
        "state_dir": str(state_dir()),
        "profiles": profiles,
        "delivery_count": len(state["deliveries"]),
        "last_targets": state["last_targets"],
        "last_notified_at": state["last_notified_at"],
    }


def cmd_profile_get(args: argparse.Namespace) -> dict[str, Any]:
    project = _nonempty(args.project, "project")
    state = load_state()
    profile = state["profiles"].get(project)
    if not isinstance(profile, dict):
        return {"ok": True, "found": False, "project": project}
    return {"ok": True, "found": True, "project": project, "profile": profile}


def cmd_profile_set(args: argparse.Namespace) -> dict[str, Any]:
    project = _nonempty(args.project, "project")
    config = validate_profile(load_json_arg(args.json))
    state = load_state()
    existing = state["profiles"].get(project)
    kept: list[str] = []
    if isinstance(existing, dict) and not args.reset_watermark:
        kept = _split_csv(existing.get("notified_record_ids", []))
    now = utc_now()
    profile = dict(config)
    profile["notified_record_ids"] = kept
    profile["created_at"] = (
        existing.get("created_at", now) if isinstance(existing, dict) else now
    )
    profile["updated_at"] = now
    state["profiles"][project] = profile
    save_state(state)
    return {
        "ok": True,
        "project": project,
        "profile": profile,
        "watermark_kept": len(kept),
        "watermark_reset": bool(args.reset_watermark),
    }


def cmd_baseline(args: argparse.Namespace) -> dict[str, Any]:
    project = _nonempty(args.project, "project")
    state = load_state()
    profile = state["profiles"].get(project)
    if not isinstance(profile, dict):
        raise StateError(f"项目尚无 profile: {project}")
    current = _split_csv(profile.get("notified_record_ids", []))
    added: list[str] = []
    for record_id in _split_csv(args.record_ids):
        if record_id not in current:
            current.append(record_id)
            added.append(record_id)
    profile["notified_record_ids"] = current
    profile["updated_at"] = utc_now()
    save_state(state)
    return {
        "ok": True,
        "project": project,
        "added": added,
        "notified_count": len(current),
    }


def cmd_pending(args: argparse.Namespace) -> dict[str, Any]:
    project = _nonempty(args.project, "project")
    state = load_state()
    profile = state["profiles"].get(project)
    if not isinstance(profile, dict):
        raise StateError(f"项目尚无 profile: {project}")
    records = load_json_file(args.records)
    if not isinstance(records, list):
        raise StateError("records 必须是 JSON 数组")
    notified = set(_split_csv(profile.get("notified_record_ids", [])))
    completed_count = 0
    already_notified = 0
    pending: list[dict[str, str]] = []
    for index, item in enumerate(records, 1):
        where = f"records[{index}]"
        if not isinstance(item, dict):
            raise StateError(f"{where} 必须是对象")
        record_id = _nonempty(item.get("record_id"), f"{where}.record_id")
        title = item.get("title")
        if not isinstance(title, str):
            raise StateError(f"{where}.title 必须是字符串")
        completed = item.get("completed")
        if not isinstance(completed, bool):
            raise StateError(f"{where}.completed 必须是布尔值")
        if not completed:
            continue
        completed_count += 1
        if record_id in notified:
            already_notified += 1
            continue
        entry = {"record_id": record_id, "title": title}
        record_url = build_record_url(profile, record_id)
        if record_url:
            entry["record_url"] = record_url
        pending.append(entry)
    system_url = profile.get("system_url", "")
    return {
        "ok": True,
        "project": project,
        "system_url": system_url if isinstance(system_url, str) else "",
        "completed_count": completed_count,
        "already_notified_count": already_notified,
        "pending_count": len(pending),
        "pending": pending,
    }


def _key_args(args: argparse.Namespace) -> tuple[str, str, str, str]:
    project = _nonempty(args.project, "project")
    content_hash = _nonempty(args.content_hash, "content_hash")
    target_type = _target_type(args.target_type)
    target_id = _nonempty(args.target_id, "target_id")
    return project, content_hash, target_type, target_id


def cmd_key(args: argparse.Namespace) -> dict[str, Any]:
    project, content_hash, target_type, target_id = _key_args(args)
    digest = hashlib.sha256(
        "\x00".join([project, content_hash, target_type, target_id]).encode("utf-8")
    ).hexdigest()[:20]
    key = f"dcn-{digest}"
    return {"ok": True, "idempotency_key": key, "length": len(key)}


def cmd_check_duplicate(args: argparse.Namespace) -> dict[str, Any]:
    project, content_hash, target_type, target_id = _key_args(args)
    state = load_state()
    needle = (project, content_hash, target_type, target_id)
    matches = [
        item
        for item in state["deliveries"]
        if isinstance(item, dict)
        and _delivery_matches(item, needle)
        and item.get("status") != "failed"
    ]
    delivery = matches[-1] if matches else None
    return {
        "ok": True,
        "duplicate": delivery is not None,
        "blocked": delivery is not None,
        "status": delivery.get("status") if delivery is not None else None,
        "delivery": delivery,
    }


def cmd_record(args: argparse.Namespace) -> dict[str, Any]:
    project, content_hash, target_type, target_id = _key_args(args)
    status = args.status
    if status not in STATUSES:
        raise StateError("status 必须是 pending、sent、unknown 或 failed")
    key = _nonempty(args.idempotency_key, "idempotency_key")
    if len(key) > MAX_KEY_CHARS:
        raise StateError(f"idempotency_key 超过 {MAX_KEY_CHARS} 字符上限")
    message_id = _optional_str(args.message_id, "message_id")
    chat_id = _optional_str(args.chat_id, "chat_id")
    target_label = _optional_str(args.target_label, "target_label")
    if status == "sent" and not message_id:
        raise StateError("status=sent 时必须提供 message_id")
    record_ids = _split_csv(args.record_ids)
    question_keys = _split_csv(args.question_keys)

    state = load_state()
    now = utc_now()
    needle = (project, content_hash, target_type, target_id)
    existing: dict[str, Any] | None = None
    for item in state["deliveries"]:
        if (
            isinstance(item, dict)
            and _delivery_matches(item, needle)
            and item.get("idempotency_key") == key
        ):
            existing = item
    idempotent = False
    watermark_added: list[str] = []

    if existing is not None:
        previous = existing.get("status")
        if previous == "sent":
            if status == "sent" and message_id == existing.get("message_id"):
                return {
                    "ok": True,
                    "idempotent": True,
                    "delivery": existing,
                    "watermark_added": [],
                }
            raise StateError("该目标已有成功回执，禁止覆盖或重复记录")
        if status == "pending" and previous == "pending":
            idempotent = True
        merged_record_ids = _split_csv(existing.get("record_ids", []))
        for record_id in record_ids:
            if record_id not in merged_record_ids:
                merged_record_ids.append(record_id)
        merged_question_keys = _split_csv(existing.get("question_keys", []))
        for question_key in question_keys:
            if question_key not in merged_question_keys:
                merged_question_keys.append(question_key)
        if not idempotent:
            existing["status"] = status
            existing["updated_at"] = now
            if message_id:
                existing["message_id"] = message_id
            if chat_id:
                existing["chat_id"] = chat_id
            if target_label:
                existing["target_label"] = target_label
            existing["record_ids"] = merged_record_ids
            existing["question_keys"] = merged_question_keys
            if status == "sent":
                existing["sent_at"] = now
        record = existing
        all_record_ids = merged_record_ids
        all_question_keys = merged_question_keys
    else:
        for item in state["deliveries"]:
            if (
                isinstance(item, dict)
                and _delivery_matches(item, needle)
                and item.get("status") != "failed"
            ):
                raise StateError(
                    "该内容与目标已有 pending/unknown/sent 记录；请先核对，不要换幂等键重复登记"
                )
        record = {
            "project": project,
            "content_hash": content_hash,
            "target_type": target_type,
            "target_id": target_id,
            "target_label": target_label,
            "idempotency_key": key,
            "status": status,
            "message_id": message_id,
            "chat_id": chat_id,
            "record_ids": record_ids,
            "question_keys": question_keys,
            "created_at": now,
            "updated_at": now,
        }
        if status == "sent":
            record["sent_at"] = now
        state["deliveries"].append(record)
        all_record_ids = record_ids
        all_question_keys = question_keys

    if status == "sent":
        profile = state["profiles"].get(project)
        if all_record_ids and not isinstance(profile, dict):
            raise StateError(
                "项目尚无需求表 profile，无法登记已完成需求水位；请先配置 profile"
            )
        if isinstance(profile, dict):
            current = _split_csv(profile.get("notified_record_ids", []))
            for record_id in all_record_ids:
                if record_id not in current:
                    current.append(record_id)
                    watermark_added.append(record_id)
            profile["notified_record_ids"] = current
            profile["updated_at"] = now
        state["last_notified_at"][project] = now

        previous_label = ""
        for item in state["last_targets"]:
            if (
                isinstance(item, dict)
                and item.get("target_type") == target_type
                and item.get("target_id") == target_id
                and isinstance(item.get("target_label"), str)
            ):
                previous_label = item["target_label"]
        remaining = [
            item
            for item in state["last_targets"]
            if not (
                isinstance(item, dict)
                and item.get("target_type") == target_type
                and item.get("target_id") == target_id
            )
        ]
        remaining.insert(
            0,
            {
                "target_type": target_type,
                "target_id": target_id,
                "target_label": target_label or previous_label,
                "project": project,
                "used_at": now,
            },
        )
        state["last_targets"] = remaining[:MAX_TARGETS]

    save_state(state)
    return {
        "ok": True,
        "idempotent": idempotent,
        "delivery": record,
        "watermark_added": watermark_added,
    }


def cmd_targets(_args: argparse.Namespace) -> dict[str, Any]:
    state = load_state()
    return {"ok": True, "last_targets": state["last_targets"]}


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="管理部署完成通知的私有状态、需求表 profile 与通知水位"
    )
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("status", help="查看状态摘要")

    profile_get = sub.add_parser("profile-get", help="读取某项目的需求表配置")
    profile_get.add_argument("--project", required=True)

    profile_set = sub.add_parser("profile-set", help="保存某项目的需求表配置")
    profile_set.add_argument("--project", required=True)
    profile_set.add_argument("--json", required=True, help="profile JSON、@文件路径或 -")
    profile_set.add_argument(
        "--reset-watermark", action="store_true", help="清空已通知记录水位"
    )

    baseline = sub.add_parser("baseline", help="登记历史已完成记录，避免首次全部重复通知")
    baseline.add_argument("--project", required=True)
    baseline.add_argument("--record-ids", required=True, help="逗号分隔的稳定记录标识")

    pending = sub.add_parser("pending", help="按水位筛出本次待通知的已完成记录")
    pending.add_argument("--project", required=True)
    pending.add_argument("--records", required=True, help="规范化 records JSON 文件路径或 -")

    for name in ("key", "check-duplicate"):
        helper = sub.add_parser(name)
        helper.add_argument("--project", required=True)
        helper.add_argument("--content-hash", required=True)
        helper.add_argument("--target-type", required=True)
        helper.add_argument("--target-id", required=True)

    record = sub.add_parser("record", help="登记投递状态、回执与水位")
    record.add_argument("--project", required=True)
    record.add_argument("--content-hash", required=True)
    record.add_argument("--target-type", required=True)
    record.add_argument("--target-id", required=True)
    record.add_argument("--idempotency-key", required=True)
    record.add_argument("--status", required=True)
    record.add_argument("--message-id", default="")
    record.add_argument("--chat-id", default="")
    record.add_argument("--target-label", default="")
    record.add_argument("--record-ids", default="")
    record.add_argument("--question-keys", default="")

    sub.add_parser("targets", help="查看最近使用过的发送对象")
    return parser


HANDLERS = {
    "status": cmd_status,
    "profile-get": cmd_profile_get,
    "profile-set": cmd_profile_set,
    "baseline": cmd_baseline,
    "pending": cmd_pending,
    "key": cmd_key,
    "check-duplicate": cmd_check_duplicate,
    "record": cmd_record,
    "targets": cmd_targets,
}


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        result = HANDLERS[args.command](args)
    except StateError as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 2
    except (OSError, json.JSONDecodeError) as exc:
        print(
            json.dumps({"ok": False, "error": f"无法读取输入: {exc}"}, ensure_ascii=False),
            file=sys.stderr,
        )
        return 2
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
