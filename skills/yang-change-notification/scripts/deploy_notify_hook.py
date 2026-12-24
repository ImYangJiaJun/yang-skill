#!/usr/bin/env python3
"""Claude Code PostToolUse hook: remind after a deploy command succeeds.

The hook only injects an additionalContext reminder; it never sends messages,
never asks the user directly, never blocks, and always exits 0. On Windows,
invoke with python and read stdin as UTF-8 bytes to avoid codepage issues.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import sys
import time
from pathlib import Path
from typing import Any

REMINDER = (
    "检测到部署脚本 {script} 执行成功（目录：{cwd}）。"
    "请使用 yang-change-notification 技能整理本次部署已完成的需求和已处理的问题："
    "先生成 draft 预览，再用 AskUserQuestion 询问用户是否发送部署完成通知卡片以及发给谁"
    "（私聊或群聊；最近使用过的对象可优先列出）。"
    "用户未在本轮明确授权前，不要调用发送命令，也不要写需求表。"
)

DEPLOY_RE = re.compile(
    r"(?:^|[\s/\\\"'&.(])(deploy[A-Za-z0-9._-]*\.(?:ps1|sh))(?=$|[\s\\\"';&|)])",
    re.IGNORECASE,
)
DRY_RUN_RE = re.compile(r"(?i)(?:^|\s)-whatif\b|(?:^|\s)--dry-run\b")
SPLIT_RE = re.compile(r"&&|\|\||;|\r?\n")

READ_ONLY_COMMANDS = {
    "cat",
    "type",
    "get-content",
    "gc",
    "grep",
    "egrep",
    "fgrep",
    "rg",
    "select-string",
    "sls",
    "head",
    "tail",
    "less",
    "more",
    "sed",
    "awk",
    "echo",
    "write-output",
    "write-host",
    "printf",
    "print",
    "ls",
    "dir",
    "get-childitem",
    "gci",
    "test-path",
    "where",
    "where.exe",
    "which",
    "get-command",
    "gcm",
    "git",
    "copy",
    "cp",
    "copy-item",
    "move",
    "mv",
    "move-item",
    "diff",
    "compare-object",
    "findstr",
    "file",
    "stat",
    "get-item",
    "gi",
    "resolve-path",
    "rvpa",
    "get-filehash",
    "sha256sum",
    "md5sum",
}

GOOD_LINE_RE = re.compile(
    r"(?i)\b(?:0|no)\s+(?:errors?|failures?|failed)\b|无异常|无失败|没有失败"
)
FAILURE_PATTERNS = (
    re.compile(r"(?im)^\s*\[?(?:error|fatal|exception|panic|traceback)\]?\b"),
    re.compile(r"(?i)\b(?:deploy(?:ment)?|build|release|rollback)\s+(?:failed|failure)\b"),
    re.compile(r"(?i)\bfailed\s+to\b"),
    re.compile(r"(?i)\brollback(?:ed|ing)?\b"),
    re.compile(r"部署失败|发布失败|执行失败|启动失败|构建失败|上线失败|回滚"),
)
MAX_MARKER_AGE_SECONDS = 7 * 24 * 60 * 60


def _first_command(segment: str) -> str:
    tokens = segment.strip().split()
    while tokens and tokens[0] in ("&", "."):
        tokens = tokens[1:]
    if not tokens:
        return ""
    return tokens[0].strip("\"'").lower()


def find_deploy_command(command: str) -> str | None:
    """Return the matched deploy script name when the command executes one."""
    for segment in SPLIT_RE.split(command):
        segment = segment.strip()
        if not segment:
            continue
        first = _first_command(segment)
        if first in READ_ONLY_COMMANDS:
            continue
        if DRY_RUN_RE.search(segment):
            continue
        match = DEPLOY_RE.search(segment)
        if match:
            return match.group(1)
    return None


def find_failure_marker(text: str) -> bool:
    for line in text.splitlines():
        if GOOD_LINE_RE.search(line):
            continue
        for pattern in FAILURE_PATTERNS:
            if pattern.search(line):
                return True
    return False


def response_failed(response: Any) -> bool:
    """Best-effort success check: PostToolUse only fires after success."""
    if isinstance(response, dict):
        if response.get("interrupted") is True:
            return True
        exit_code = response.get("exit_code")
        if isinstance(exit_code, int) and exit_code != 0:
            return True
        error = response.get("error")
        if isinstance(error, str) and error.strip():
            return True
        chunks = []
        for key in ("stdout", "stderr", "output", "content"):
            value = response.get(key)
            if isinstance(value, str):
                chunks.append(value)
        text = "\n".join(chunks)
    elif isinstance(response, str):
        text = response
    else:
        text = ""
    return bool(text.strip()) and find_failure_marker(text)


def _marker_dir() -> Path:
    override = os.environ.get("YANG_CHANGE_NOTIFICATION_HOOK_STATE")
    if override:
        return Path(override).expanduser()
    plugin_data = os.environ.get("CLAUDE_PLUGIN_DATA")
    if plugin_data:
        return Path(plugin_data) / "change-notification-hooks"
    state_home = os.environ.get("YANG_CHANGE_NOTIFICATION_HOME")
    if state_home:
        return Path(state_home).expanduser() / "hook-reminders"
    if os.name == "nt":
        base = os.environ.get("LOCALAPPDATA")
        root = Path(base) if base else Path.home() / "AppData" / "Local"
        return root / "yang-skill" / "change-notification" / "hook-reminders"
    xdg = os.environ.get("XDG_STATE_HOME")
    root = Path(xdg).expanduser() if xdg else Path.home() / ".local" / "state"
    return root / "yang-skill" / "change-notification" / "hook-reminders"


def _prune_old_markers(directory: Path, now: float) -> None:
    try:
        for entry in directory.iterdir():
            if not entry.is_file():
                continue
            try:
                if now - entry.stat().st_mtime > MAX_MARKER_AGE_SECONDS:
                    entry.unlink()
            except OSError:
                continue
    except OSError:
        return


def mark_once(session_id: str, prompt_id: str, tool_use_id: str) -> bool:
    """Return True when this session/prompt has not been reminded yet."""
    if prompt_id:
        identity = f"{session_id or 'nosession'}|{prompt_id}"
    elif session_id:
        identity = f"{session_id}|no-prompt"
    elif tool_use_id:
        identity = f"nosession|{tool_use_id}"
    else:
        return True
    digest = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:16]
    directory = _marker_dir()
    try:
        directory.mkdir(parents=True, exist_ok=True)
        _prune_old_markers(directory, time.time())
        marker = directory / f"{digest}.reminded"
        if marker.exists():
            return False
        marker.write_text(str(int(time.time())), encoding="utf-8")
    except OSError:
        return True
    return True


def process_hook_input(data: Any) -> dict[str, Any] | None:
    """Return the hook output payload, or None when no reminder is due."""
    if not isinstance(data, dict):
        return None
    event_name = data.get("hook_event_name")
    if event_name is not None and event_name != "PostToolUse":
        return None
    if data.get("tool_name") not in ("Bash", "PowerShell"):
        return None
    tool_input = data.get("tool_input")
    if not isinstance(tool_input, dict):
        return None
    if tool_input.get("run_in_background") is True:
        return None
    command = tool_input.get("command")
    if not isinstance(command, str) or not command.strip():
        return None
    script = find_deploy_command(command)
    if not script:
        return None
    if response_failed(data.get("tool_response")):
        return None

    session_id = data.get("session_id") if isinstance(data.get("session_id"), str) else ""
    prompt_id = data.get("prompt_id") if isinstance(data.get("prompt_id"), str) else ""
    tool_use_id = data.get("tool_use_id") if isinstance(data.get("tool_use_id"), str) else ""
    if not mark_once(session_id, prompt_id, tool_use_id):
        return None

    cwd = data.get("cwd") if isinstance(data.get("cwd"), str) and data.get("cwd") else "未知"
    context = REMINDER.format(script=script, cwd=cwd)
    return {
        "hookSpecificOutput": {
            "hookEventName": "PostToolUse",
            "additionalContext": context,
        }
    }


def main() -> int:
    try:
        raw = sys.stdin.buffer.read().decode("utf-8", errors="replace")
        data = json.loads(raw) if raw.strip() else None
    except Exception:
        return 0
    try:
        output = process_hook_input(data)
    except Exception:
        return 0
    if output is not None:
        try:
            sys.stdout.write(json.dumps(output, ensure_ascii=True) + "\n")
            sys.stdout.flush()
        except Exception:
            return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
