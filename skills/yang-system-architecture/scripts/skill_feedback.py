"""yang-system-architecture Skill 自反馈机制（Python 3 标准库，无第三方依赖）。

只记录 Skill 自身问题；用户显式授权后通过 gh CLI 提交脱敏 GitHub issue。
本地数据默认在 ~/.yang-skill/feedback/，可用 YANG_SKILL_FEEDBACK_HOME 覆盖，
不写入目标项目或 Skill 安装目录。

子命令:
    report  [--json] [--dry-run] ...   记录一条反馈
    setup   --enable-auto              显式授权自动提交
    flush   [--dry-run]                重试待提交反馈
    status                             查看本地状态（只读、不联网）
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Sequence

DEFAULT_REPO = "ImYangJiaJun/yang-skill"
DEFAULT_MAX_ISSUES_PER_DAY = 10
GENERIC_BASENAMES = {"src", "app", "repo", "project", "workspace", "skills", "tests"}
CATEGORIES = (
    "false_positive", "false_negative", "script_error", "doc_conflict",
    "legacy_mapping", "template_gap", "user_correction", "other",
)
MODES = ("audit", "design", "implement", "verify", "skip", "other")
STATUSES = ("pending", "submitted", "duplicate")
TARGET_PROFILE_KEYS = ("backend", "db", "frontend", "package_manager", "legacy")
REPORT_JSON_KEYS = {"category", "summary", "expected", "actual", "evidence", "mode", "target_profile"}
CATEGORY_SET = frozenset(CATEGORIES)
MODE_SET = frozenset(MODES)
STATUS_SET = frozenset(STATUSES)
GUIDANCE = "自动提交未启用(auto_submit=false)；请运行 setup --enable-auto 授权，或稍后运行 flush 重试。"

REPO_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$")
TARGET_TOKEN_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.+-]{0,31}$")
EVIDENCE_RE = re.compile(r"^(?P<path>[^:]+?)(?::(?P<start>\d+)(?:-(?P<end>\d+))?)?$")
ISSUE_URL_RE = re.compile(r"https?://[^\s<>]+/issues/(\d+)")

_URL_CRED_RE = re.compile(r"(?i)\b([a-z][a-z0-9+.-]*://)([^\s/@]+)@")
_FEEDBACK_MARKER_RE = re.compile(r"(?is)<!--\s*yang-skill-feedback-id\s*:.*?-->")
_FILE_URL_RE = re.compile(r"(?i)\bfile://[^\s\"'<>]+")
_PATH_STOP = r'''\r\n"'`<>|*,;()\[\]{}，。；：！？'''
_TILDE_PATH_RE = re.compile(r"~[A-Za-z0-9._-]*(?:[\\/][^" + _PATH_STOP + r"]+)+")
_UNC_RE = re.compile(r"\\\\[A-Za-z0-9_.$-]+\\[^" + _PATH_STOP + r"]+")
_WIN_DRIVE_RE = re.compile(r"(?i)(?<![A-Za-z0-9])[A-Za-z]:[\\/][^" + _PATH_STOP + r"]+")
_UNIX_ABS_RE = re.compile(
    r"/(?:home|Users|root|tmp|var|opt|mnt|private|workspace|data|srv|Volumes)/[^"
    + _PATH_STOP + r"]+"
)
_UNIX_GENERIC_PATH_RE = re.compile(r"(?<![A-Za-z0-9_.:/-])/(?!/)[^" + _PATH_STOP + r"]+")
_GH_TOKEN_RE = re.compile(
    r"(?<![A-Za-z0-9_])(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+)"
    r"(?![A-Za-z0-9_])"
)
_AWS_KEY_RE = re.compile(r"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{8,}(?![A-Za-z0-9])")
_SK_KEY_RE = re.compile(r"(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{6,}(?![A-Za-z0-9_-])")
_JWT_RE = re.compile(
    r"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"
    r"(?![A-Za-z0-9_-])"
)
_BEARER_RE = re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+")
_ASSIGN_RE = re.compile(
    r"(?i)([\"']?(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key)"
    r"(?![A-Za-z0-9])[\"']?\s*[:=]\s*)(\"[^\"]*\"|'[^']*'|[^\s,;&]+)"
)
_EMAIL_RE = re.compile(
    r"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"
    r"(?![A-Za-z0-9.-])"
)


class FeedbackError(Exception):
    """可展示给用户的输入或状态错误（退出码 2）。"""


class SubmissionError(Exception):
    """gh 列表/创建失败（保留记录为 pending）。"""


class _Parser(argparse.ArgumentParser):
    def error(self, message: str) -> None:
        raise FeedbackError(message)


def _repo_root() -> Path:
    try:
        return Path(__file__).resolve().parents[3]
    except IndexError:
        return Path(__file__).resolve().parent


def _feedback_dir() -> Path:
    override = os.environ.get("YANG_SKILL_FEEDBACK_HOME")
    return Path(override).expanduser() if override else Path.home() / ".yang-skill" / "feedback"


def _config_path() -> Path:
    return _feedback_dir() / "config.json"


def _records_path() -> Path:
    return _feedback_dir() / "records.json"


@contextmanager
def _records_lock(wait_seconds: float = 60.0, stale_seconds: float = 300.0):
    """跨进程串行化 records.json 的读改写；锁文件仅含 PID，异常退出超过 stale_seconds 后可回收。"""
    lock_path = _feedback_dir() / "records.lock"
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + wait_seconds
    fd: int | None = None
    while fd is None:
        try:
            fd = os.open(str(lock_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.write(fd, f"{os.getpid()}\n".encode("ascii", "ignore"))
        except FileExistsError:
            try:
                if time.time() - lock_path.stat().st_mtime > stale_seconds:
                    lock_path.unlink(missing_ok=True)
                    continue
            except OSError:
                pass
            if time.monotonic() >= deadline:
                raise FeedbackError("records.json 正被其他进程写入，请稍后重试")
            time.sleep(0.05)
        except OSError as exc:
            if fd is not None:
                try:
                    os.close(fd)
                except OSError:
                    pass
                try:
                    lock_path.unlink(missing_ok=True)
                except OSError:
                    pass
                fd = None
            raise FeedbackError(f"无法创建反馈锁: {exc}") from exc
    def refresh() -> None:
        try:
            os.utime(lock_path, None)
        except OSError:
            pass

    try:
        yield refresh
    finally:
        try:
            os.close(fd)  # type: ignore[arg-type]
        except OSError:
            pass
        try:
            lock_path.unlink(missing_ok=True)
        except OSError:
            pass


def _utc_now_dt() -> datetime:
    return datetime.now(timezone.utc)


def _utc_now() -> str:
    return _utc_now_dt().isoformat()


def _parse_utc(value: Any) -> datetime | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


def _collapse_ws(text: str) -> str:
    return " ".join(text.split())


def _clip(text: str, limit: int) -> str:
    return text if len(text) <= limit else text[: max(1, limit - 1)].rstrip() + "…"


def _skill_version() -> str:
    try:
        plugin = json.loads((_repo_root() / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        version = plugin.get("version") if isinstance(plugin, dict) else None
        if isinstance(version, str) and version.strip():
            return version.strip()
    except (OSError, ValueError):
        pass
    return "unknown"


def _redact_cwd(text: str, cwd: Path | str | None) -> str:
    cwd_path = Path(cwd) if cwd is not None else Path.cwd()
    try:
        cwd_abs = cwd_path.absolute()
    except OSError:
        cwd_abs = cwd_path
    abs_str = str(cwd_abs).rstrip("\\/") or str(cwd_abs)
    if abs_str and abs_str != ".":
        for variant in {abs_str, abs_str.replace("\\", "/")}:
            text = re.sub(re.escape(variant), "[REDACTED]", text, flags=re.IGNORECASE)
    repo_root = _repo_root()
    try:
        same_as_repo = os.path.normcase(os.path.realpath(str(cwd_abs))) == os.path.normcase(
            os.path.realpath(str(repo_root))
        )
    except OSError:
        same_as_repo = False
    basename = re.split(r"[\\/]", abs_str.rstrip("\\/"))[-1]
    if not same_as_repo and basename and basename.lower() not in GENERIC_BASENAMES:
        text = re.sub(re.escape(basename), "[REDACTED]", text, flags=re.IGNORECASE)
    return text


def sanitize_text(text: str, *, cwd: Path | str | None = None) -> str:
    """脱敏用户文本：路径、项目名、凭据、邮箱等全部替换为 [REDACTED]。"""
    if not isinstance(text, str):
        text = str(text)
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = _FEEDBACK_MARKER_RE.sub("[REDACTED]", text)
    text = _URL_CRED_RE.sub(r"\1[REDACTED]@", text)
    text = _redact_cwd(text, cwd)
    text = _FILE_URL_RE.sub("[REDACTED]", text)
    for pattern in (_TILDE_PATH_RE, _UNC_RE, _WIN_DRIVE_RE, _UNIX_ABS_RE,
                    _UNIX_GENERIC_PATH_RE, _GH_TOKEN_RE, _AWS_KEY_RE, _SK_KEY_RE, _JWT_RE):
        text = pattern.sub("[REDACTED]", text)
    text = _BEARER_RE.sub("Bearer [REDACTED]", text)
    text = _ASSIGN_RE.sub(lambda match: match.group(1) + "[REDACTED]", text)
    return _EMAIL_RE.sub("[REDACTED]", text)


def _sanitize_error(message: str) -> str:
    return _clip(_collapse_ws(sanitize_text(str(message))), 500)


def _default_config() -> dict[str, Any]:
    return {"repo": DEFAULT_REPO, "auto_submit": False, "consent_at": None,
            "max_issues_per_day": DEFAULT_MAX_ISSUES_PER_DAY}


def _is_valid_repo(repo: Any) -> bool:
    return isinstance(repo, str) and len(repo) <= 140 and bool(REPO_RE.fullmatch(repo))


def _load_config() -> dict[str, Any]:
    """读取配置；缺失、损坏或 repo 非法时回落为未授权默认值。"""
    config = _default_config()
    try:
        data = json.loads(_config_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return config
    if not isinstance(data, dict):
        return config
    repo = data.get("repo", DEFAULT_REPO)
    if repo != DEFAULT_REPO or not _is_valid_repo(repo):
        return config
    config["repo"] = DEFAULT_REPO
    consent_at = data.get("consent_at")
    consent_valid = False
    if isinstance(consent_at, str) and consent_at.strip():
        normalized_consent = consent_at.strip()
        if _parse_utc(normalized_consent) is not None:
            config["consent_at"] = normalized_consent
            consent_valid = True
    config["auto_submit"] = data.get("auto_submit") is True and consent_valid
    max_daily = data.get("max_issues_per_day")
    if isinstance(max_daily, int) and not isinstance(max_daily, bool) and max_daily >= 0:
        config["max_issues_per_day"] = max_daily
    return config


def _atomic_write_json(path: Path, data: Any) -> None:
    """原子写入 UTF-8 LF JSON，并尽力设置 0600 权限。"""
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    fd, tmp_name = tempfile.mkstemp(prefix=path.name + ".", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        try:
            os.chmod(tmp_name, 0o600)
        except OSError:
            pass
        os.replace(tmp_name, path)
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _save_records(records: dict[str, Any]) -> None:
    _atomic_write_json(_records_path(), records)


def _load_records() -> dict[str, Any]:
    path = _records_path()
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise FeedbackError("records.json 无法读取或解析；为避免覆盖数据已停止。") from exc
    if not isinstance(data, dict):
        raise FeedbackError("records.json 结构错误；为避免覆盖数据已停止。")
    return data


def normalize_evidence(raw: str) -> str:
    """校验并规范化 Skill/仓库相对证据路径（可带 :line 或 :line-line）。"""
    if not isinstance(raw, str) or not raw:
        raise FeedbackError("证据路径不能为空")
    if any(ch.isspace() for ch in raw):
        raise FeedbackError("证据路径不能包含空白字符")
    normalized = raw.replace("\\", "/")
    if (normalized.startswith(("/", "~", "//")) or re.match(r"^[A-Za-z]:", normalized)):
        raise FeedbackError("证据路径必须是 Skill/仓库相对路径")
    match = EVIDENCE_RE.fullmatch(normalized)
    if not match:
        raise FeedbackError("证据路径格式无效（仅支持 :line 或 :line-line）")
    segments: list[str] = []
    for segment in match.group("path").split("/"):
        if segment in ("", ".."):
            raise FeedbackError("证据路径不允许空段或 .. 遍历")
        if segment == ".":
            continue
        if any(ord(ch) < 32 or ch in '<>:"|?*' for ch in segment):
            raise FeedbackError("证据路径包含非法字符")
        segments.append(segment)
    if not segments:
        raise FeedbackError("证据路径不能为空")
    suffix = ""
    start_raw, end_raw = match.group("start"), match.group("end")
    if start_raw:
        start, end = int(start_raw), int(end_raw) if end_raw else None
        if start < 1 or (end is not None and end < start):
            raise FeedbackError("证据行号无效")
        suffix = f":{start}" if end is None else f":{start}-{end}"
    return "/".join(segments) + suffix


def _prepare_evidence(items: Sequence[str]) -> list[str]:
    normalized: list[str] = []
    for item in items:
        value = _clip(sanitize_text(normalize_evidence(item)), 300)
        if value and value not in normalized:
            normalized.append(value)
    return normalized[:15]


def _coerce_target_profile(raw: Any) -> dict[str, Any]:
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        raise FeedbackError("target_profile 必须是 JSON 对象")
    if set(raw) - set(TARGET_PROFILE_KEYS):
        raise FeedbackError("target_profile 包含未知字段；允许: " + ", ".join(TARGET_PROFILE_KEYS))
    profile: dict[str, Any] = {}
    for key in TARGET_PROFILE_KEYS:
        if key not in raw:
            continue
        value = raw[key]
        if key == "legacy":
            if not isinstance(value, bool):
                raise FeedbackError("target_profile.legacy 必须是布尔值")
        elif not isinstance(value, str) or not TARGET_TOKEN_RE.fullmatch(value):
            raise FeedbackError(f"target_profile.{key} 必须是安全短 token")
        profile[key] = value
    return profile


def _parse_profile_flags(items: Sequence[str]) -> dict[str, Any]:
    """解析 --target-profile，支持重复 KEY=VALUE、逗号分隔 KEY=VALUE 或 JSON 对象。"""
    raw: dict[str, Any] = {}
    for item in items:
        if item.lstrip().startswith("{"):
            try:
                parsed = json.loads(item)
            except ValueError as exc:
                raise FeedbackError("--target-profile JSON 无法解析") from exc
            if not isinstance(parsed, dict):
                raise FeedbackError("--target-profile JSON 必须是对象")
            if set(raw) & set(parsed):
                raise FeedbackError("--target-profile 键重复")
            raw.update(parsed)
            continue
        pieces = [piece.strip() for piece in item.split(",")]
        if not pieces or any(not piece for piece in pieces):
            raise FeedbackError("--target-profile 需要 KEY=VALUE 格式")
        for piece in pieces:
            if "=" not in piece:
                raise FeedbackError("--target-profile 需要 KEY=VALUE 格式")
            key, value = piece.split("=", 1)
            key, value = key.strip(), value.strip()
            if key not in TARGET_PROFILE_KEYS:
                raise FeedbackError("target_profile 包含未知字段；允许: " + ", ".join(TARGET_PROFILE_KEYS))
            if key in raw:
                raise FeedbackError("--target-profile 键重复")
            if key == "legacy":
                lowered = value.lower()
                if lowered not in ("true", "false"):
                    raise FeedbackError("target_profile.legacy 必须是 true/false")
                raw[key] = lowered == "true"
            else:
                raw[key] = value
    return _coerce_target_profile(raw)


def _normalize_report_fields(category: Any, summary: Any, expected: Any, actual: Any,
                             evidence: Any, mode: Any, target_profile: Any) -> dict[str, Any]:
    if not isinstance(category, str) or category not in CATEGORY_SET:
        raise FeedbackError("category 无效；可选: " + ", ".join(CATEGORIES))
    if not isinstance(summary, str) or not summary.strip():
        raise FeedbackError("summary 不能为空")
    if not isinstance(mode, str) or mode not in MODE_SET:
        raise FeedbackError("mode 无效；可选: " + ", ".join(MODES))
    if not isinstance(expected, str):
        raise FeedbackError("expected 必须是字符串")
    if not isinstance(actual, str):
        raise FeedbackError("actual 必须是字符串")
    if not isinstance(evidence, list) or any(not isinstance(item, str) for item in evidence):
        raise FeedbackError("evidence 必须是字符串数组")
    profile = _coerce_target_profile(target_profile)
    return {
        "category": category,
        "summary": _clip(_collapse_ws(sanitize_text(summary)), 200),
        "expected": _clip(sanitize_text(expected).strip(), 1500),
        "actual": _clip(sanitize_text(actual).strip(), 1500),
        "evidence": _prepare_evidence(evidence),
        "mode": mode,
        "target_profile": profile,
    }


def compute_fingerprint(fields: dict[str, Any]) -> str:
    """基于规范化后的内容计算稳定 sha256 指纹（不含时间、次数、状态）。"""
    payload = {
        "category": fields["category"], "summary": fields["summary"],
        "expected": fields["expected"], "actual": fields["actual"],
        "evidence": sorted(fields["evidence"]), "mode": fields["mode"],
        "target_profile": fields["target_profile"],
    }
    encoded = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def _new_record(fields: dict[str, Any], now: str | None = None) -> dict[str, Any]:
    timestamp = now or _utc_now()
    return {
        "fingerprint": compute_fingerprint(fields), **fields,
        "skill_version": _skill_version(), "occurrences": 1,
        "first_seen_at": timestamp, "last_seen_at": timestamp,
        "status": "pending", "issue_url": None, "issue_number": None,
        "last_error": None, "last_attempt_at": None, "submitted_at": None,
    }


def _merge_record(existing: Any, fields: dict[str, Any], fingerprint: str, now: str) -> dict[str, Any]:
    old = existing if isinstance(existing, dict) else {}
    record = dict(old)
    record.update(fields)
    record["fingerprint"] = fingerprint
    record["skill_version"] = _skill_version()
    occurrences = old.get("occurrences")
    record["occurrences"] = occurrences + 1 if (
        isinstance(occurrences, int) and not isinstance(occurrences, bool) and occurrences > 0
    ) else 1
    first_seen = old.get("first_seen_at")
    record["first_seen_at"] = first_seen if isinstance(first_seen, str) else now
    record["last_seen_at"] = now
    status = old.get("status")
    record["status"] = status if status in STATUS_SET else "pending"
    for key in ("issue_url", "issue_number", "last_error", "last_attempt_at", "submitted_at"):
        record.setdefault(key, None)
    return record


def _title_for(record: dict[str, Any]) -> str:
    fingerprint = str(record.get("fingerprint", ""))
    summary = _clip(_collapse_ws(sanitize_text(str(record.get("summary", "")))), 200) or "未提供摘要"
    return f"[skill-feedback] {summary} ({fingerprint[:8]})"


def build_issue_body(record: dict[str, Any]) -> str:
    """生成脱敏后的 Markdown issue 正文；首行为固定指纹标记。"""
    fingerprint = str(record.get("fingerprint", ""))
    category = _clip(sanitize_text(str(record.get("category", "other"))), 60)
    version = _clip(sanitize_text(str(record.get("skill_version", "unknown"))), 60)
    mode = _clip(sanitize_text(str(record.get("mode", "other"))), 30)
    timestamp = _clip(sanitize_text(str(record.get("last_seen_at") or record.get("first_seen_at") or "")), 80)
    occurrences = record.get("occurrences")
    if isinstance(occurrences, bool) or not isinstance(occurrences, int) or occurrences < 1:
        occurrences = 1
    profile = record.get("target_profile")
    profile = profile if isinstance(profile, dict) else {}
    profile_text = _clip(sanitize_text(json.dumps(profile, ensure_ascii=False, sort_keys=True)), 300)
    summary = _clip(_collapse_ws(sanitize_text(str(record.get("summary", "")))), 200) or "（未提供）"
    expected = _clip(sanitize_text(str(record.get("expected", ""))).strip(), 1500)
    actual = _clip(sanitize_text(str(record.get("actual", ""))).strip(), 1500)
    raw_evidence = record.get("evidence")
    evidence = [
        _clip(sanitize_text(item), 300)
        for item in (raw_evidence[:15] if isinstance(raw_evidence, list) else [])
        if isinstance(item, str) and _clip(sanitize_text(item), 300)
    ]
    lines = [
        f"<!-- yang-skill-feedback-id: {fingerprint} -->", "",
        "## Skill 自反馈", "",
        f"- 类别: `{category}`", f"- Skill 版本: `{version}`", f"- 运行模式: `{mode}`",
        f"- 时间(UTC): `{timestamp}`", f"- 目标画像: `{profile_text}`",
        f"- 出现次数: `{occurrences}`", "",
        "### 症状/摘要", summary, "",
        "### 期望", expected or "（未提供）", "",
        "### 实际", actual or "（未提供）", "",
        "### 脱敏证据",
        *([f"- {item}" for item in evidence] if evidence else ["（无）"]),
        "", "---",
        "> 本 issue 由 yang-skill 自反馈机制生成，字段已自动脱敏；仅用于反馈 Skill 自身问题。",
    ]
    return "\n".join(lines) + "\n"


def _gh_available() -> bool:
    return shutil.which("gh") is not None


def _gh_run(args: Sequence[str], *, stdin_text: str | None = None,
            timeout: int = 20) -> subprocess.CompletedProcess[str]:
    """执行 gh 子命令（参数列表、无 shell、默认 20 秒超时）。"""
    return subprocess.run(
        ["gh", *args], input=stdin_text, capture_output=True, text=True, encoding="utf-8",
        errors="replace", timeout=timeout, check=False, shell=False,
    )


def _gh_error_text(prefix: str, result: subprocess.CompletedProcess[str]) -> str:
    detail = _sanitize_error((result.stderr or result.stdout or "").strip())
    return f"{prefix}: {detail}" if detail else prefix


def _gh_list_issues(repo: str, search: str | None = None) -> list[dict[str, Any]]:
    args = ["issue", "list", "--repo", repo, "--state", "all"]
    if search:
        args += ["--search", search, "--limit", "50"]
    else:
        args += ["--limit", "1000"]
    args += ["--json", "number,url,body"]
    try:
        result = _gh_run(args)
    except Exception as exc:  # 超时、网络、环境异常均保持非阻塞
        raise SubmissionError(_sanitize_error(f"gh issue list 执行失败: {exc}")) from exc
    if result.returncode != 0:
        raise SubmissionError(_gh_error_text("gh issue list 失败", result))
    try:
        data = json.loads(result.stdout or "[]")
    except ValueError as exc:
        raise SubmissionError("gh issue list 输出无法解析为 JSON") from exc
    if not isinstance(data, list):
        raise SubmissionError("gh issue list 输出格式异常")
    return [item for item in data if isinstance(item, dict)]


def _gh_create_issue(repo: str, title: str, body: str) -> tuple[str, int]:
    try:
        result = _gh_run(
            ["issue", "create", "--repo", repo, "--title", title, "--body-file", "-"],
            stdin_text=body,
        )
    except Exception as exc:  # 超时、网络、环境异常均保持非阻塞
        raise SubmissionError(_sanitize_error(f"gh issue create 执行失败: {exc}")) from exc
    if result.returncode != 0:
        raise SubmissionError(_gh_error_text("gh issue create 失败", result))
    match = ISSUE_URL_RE.search(result.stdout or "")
    if not match:
        raise SubmissionError("无法从 gh issue create 输出解析 issue URL")
    return match.group(0), int(match.group(1))


def _find_remote_duplicate(issues: Sequence[dict[str, Any]], fingerprint: str) -> dict[str, Any] | None:
    marker = f"<!-- yang-skill-feedback-id: {fingerprint} -->"
    for item in issues:
        body = item.get("body")
        if isinstance(body, str) and marker in body:
            return item
    return None


def _extract_issue_fields(item: dict[str, Any], repo: str) -> tuple[str | None, int | None]:
    raw_url = item.get("url")
    url = raw_url.strip() if isinstance(raw_url, str) else ""
    number = item.get("number")
    if isinstance(number, str) and number.isdigit():
        number = int(number)
    if isinstance(number, bool) or not isinstance(number, int):
        number = None
    if not url and number is not None:
        url = f"https://github.com/{repo}/issues/{number}"
    if url and number is None:
        match = re.search(r"/issues/(\d+)", url)
        number = int(match.group(1)) if match else None
    return (url or None, number)


def _submitted_today(records: dict[str, Any]) -> int:
    today = _utc_now_dt().date()
    count = 0
    for record in records.values():
        if not isinstance(record, dict) or record.get("status") != "submitted":
            continue
        submitted = _parse_utc(record.get("submitted_at"))
        if submitted is not None and submitted.date() == today:
            count += 1
    return count


def _attempt_submit(record: dict[str, Any], config: dict[str, Any], records: dict[str, Any]) -> None:
    """尝试提交单条 pending 记录；任何失败只写入脱敏 last_error，不抛异常。"""
    if record.get("status") != "pending":
        return
    if not config.get("auto_submit"):
        record["last_error"] = GUIDANCE
        return
    if not _gh_available():
        record["last_error"] = "未找到 gh CLI；已保留本地待提交"
        return
    repo = str(config.get("repo") or DEFAULT_REPO)
    record["last_attempt_at"] = _utc_now()
    fingerprint = str(record.get("fingerprint", ""))
    search = f'"{fingerprint[:8]}" in:title' if fingerprint else None
    try:
        issues = _gh_list_issues(repo, search)
    except SubmissionError as exc:
        record["last_error"] = _sanitize_error(str(exc))
        return
    duplicate = _find_remote_duplicate(issues, str(record.get("fingerprint", "")))
    if duplicate is not None:
        url, number = _extract_issue_fields(duplicate, repo)
        record.update(status="duplicate", issue_url=url, issue_number=number, last_error=None)
        return
    limit = config.get("max_issues_per_day", DEFAULT_MAX_ISSUES_PER_DAY)
    if _submitted_today(records) >= limit:
        record["last_error"] = f"已达到每日提交上限（{limit} 条）；已保留本地待提交"
        return
    try:
        url, number = _gh_create_issue(repo, _title_for(record), build_issue_body(record))
    except SubmissionError as exc:
        record["last_error"] = _sanitize_error(str(exc))
        return
    record.update(status="submitted", issue_url=url, issue_number=number,
                  submitted_at=_utc_now(), last_error=None)


def _build_parser() -> argparse.ArgumentParser:
    parser = _Parser(prog="skill_feedback.py",
                     description="yang-skill 自反馈：记录 Skill 自身问题并在授权后提交脱敏 GitHub issue。")
    subparsers = parser.add_subparsers(dest="command", required=True, parser_class=_Parser)
    report = subparsers.add_parser("report", help="记录一条 Skill 自身问题")
    report.add_argument("--json", action="store_true", help="从 stdin 读取 JSON 对象")
    report.add_argument("--dry-run", action="store_true", help="仅校验、脱敏并打印标题/正文")
    report.add_argument("--category", metavar="CATEGORY", help="问题类别: " + ", ".join(CATEGORIES))
    report.add_argument("--summary", help="问题摘要（必填）")
    report.add_argument("--expected", help="期望行为")
    report.add_argument("--actual", help="实际行为")
    report.add_argument("--evidence", action="append", metavar="PATH", help="Skill/仓库相对证据路径，可重复")
    report.add_argument("--mode", metavar="MODE", help="运行模式: " + ", ".join(MODES))
    report.add_argument("--target-profile", action="append", metavar="KEY=VALUE", help="目标画像键值；支持逗号分隔或重复传入")
    setup = subparsers.add_parser("setup", help="显式授权自动提交")
    setup.add_argument("--enable-auto", action="store_true", help="启用自动提交（必须显式提供）")
    flush = subparsers.add_parser("flush", help="重试待提交反馈")
    flush.add_argument("--dry-run", action="store_true", help="仅打印待提交载荷，不写入不联网")
    subparsers.add_parser("status", help="查看本地反馈状态（只读）")
    return parser


def _report_fields_from_args(args: argparse.Namespace) -> dict[str, Any]:
    if args.json:
        if (args.category is not None or args.summary is not None or args.expected is not None
                or args.actual is not None or args.evidence or args.mode is not None
                or args.target_profile):
            raise FeedbackError("--json 不能与 report 字段参数同时使用")
        try:
            data = json.loads(sys.stdin.read())
        except ValueError as exc:
            raise FeedbackError("stdin 不是有效 JSON") from exc
        if not isinstance(data, dict):
            raise FeedbackError("JSON 顶层必须是对象")
        if set(data) - REPORT_JSON_KEYS:
            raise FeedbackError("JSON 包含未知字段；允许: " + ", ".join(sorted(REPORT_JSON_KEYS)))
        if "category" not in data or "summary" not in data:
            raise FeedbackError("JSON 缺少必填字段: category, summary")
        return _normalize_report_fields(
            data.get("category"), data.get("summary"),
            "" if data.get("expected") is None else data.get("expected"),
            "" if data.get("actual") is None else data.get("actual"),
            [] if data.get("evidence") is None else data.get("evidence"),
            "other" if data.get("mode") is None else data.get("mode"),
            {} if data.get("target_profile") is None else data.get("target_profile"),
        )
    if args.category is None or args.summary is None:
        raise FeedbackError("report 需要 --category 与 --summary（或使用 --json）")
    return _normalize_report_fields(
        args.category, args.summary,
        "" if args.expected is None else args.expected,
        "" if args.actual is None else args.actual,
        args.evidence or [], "other" if args.mode is None else args.mode,
        _parse_profile_flags(args.target_profile or []),
    )


def _cmd_report(args: argparse.Namespace) -> int:
    fields = _report_fields_from_args(args)
    now = _utc_now()
    if args.dry_run:
        record = _new_record(fields, now)
        print(_title_for(record))
        print()
        print(build_issue_body(record), end="")
        return 0
    with _records_lock():
        config, records = _load_config(), _load_records()
        fingerprint = compute_fingerprint(fields)
        existing = records.get(fingerprint)
        record = _new_record(fields, now) if existing is None else _merge_record(existing, fields, fingerprint, now)
        records[fingerprint] = record
        _attempt_submit(record, config, records)
        _save_records(records)
    print(f"反馈状态: {record['status']}")
    print(f"指纹: {fingerprint}")
    print(f"出现次数: {record['occurrences']}")
    if record.get("issue_url"):
        print(f"Issue: {record['issue_url']}")
    if record.get("status") == "pending" and record.get("last_error"):
        print(f"说明: {_sanitize_error(str(record['last_error']))}")
    return 0


def _cmd_setup(args: argparse.Namespace) -> int:
    if not args.enable_auto:
        raise FeedbackError("setup 需要显式 --enable-auto 才会启用自动提交")
    current = _load_config()
    config = {"repo": DEFAULT_REPO, "auto_submit": True, "consent_at": _utc_now(),
              "max_issues_per_day": current["max_issues_per_day"]}
    path = _config_path()
    _atomic_write_json(path, config)
    print(f"已启用自动提交(auto_submit=true)（仓库: {config['repo']}）")
    print(f"配置文件: {path}")
    return 0


def _cmd_flush(args: argparse.Namespace) -> int:
    if args.dry_run:
        records = _load_records()
        pending_keys = [key for key, value in records.items()
                        if isinstance(value, dict) and value.get("status") == "pending"]
        if not pending_keys:
            print("没有待提交反馈。")
            return 0
        for index, key in enumerate(pending_keys):
            if index:
                print()
            print(_title_for(records[key]))
            print()
            print(build_issue_body(records[key]), end="")
        return 0
    with _records_lock() as refresh:
        records = _load_records()
        pending_keys = [key for key, value in records.items()
                        if isinstance(value, dict) and value.get("status") == "pending"]
        if not pending_keys:
            print("没有待提交反馈。")
            return 0
        config = _load_config()
        if not config["auto_submit"]:
            print(
                f"自动提交未启用(auto_submit=false)，保留 {len(pending_keys)} 条 pending。"
                "运行 setup --enable-auto 授权。"
            )
            return 0
        submitted = duplicate = 0
        for key in pending_keys:
            record = records.get(key)
            if not isinstance(record, dict):
                continue
            before = record.get("status")
            refresh()
            _attempt_submit(record, config, records)
            after = record.get("status")
            if after == "submitted" and before != "submitted":
                submitted += 1
            elif after == "duplicate" and before != "duplicate":
                duplicate += 1
        _save_records(records)
        remaining = sum(1 for value in records.values()
                        if isinstance(value, dict) and value.get("status") == "pending")
    print(f"flush 完成: submitted={submitted} duplicate={duplicate} pending={remaining}")
    return 0


def _cmd_status(args: argparse.Namespace) -> int:
    config = _load_config()
    warning: str | None = None
    try:
        records = _load_records()
    except FeedbackError as exc:
        records, warning = {}, str(exc)
    counts = {status: 0 for status in STATUSES}
    pending: list[tuple[str, dict[str, Any], str]] = []
    for key, record in records.items():
        if not isinstance(record, dict):
            continue
        status = record.get("status") if record.get("status") in STATUS_SET else "pending"
        counts[status] += 1
        if status == "pending":
            raw = record.get("summary")
            summary = _clip(_collapse_ws(sanitize_text(raw if isinstance(raw, str) else "")), 80)
            pending.append((key, record, summary))
    print(f"反馈目录(feedback_dir): {_feedback_dir()}")
    print(f"仓库(repo): {config['repo']}")
    print(f"自动提交(auto_submit): {'已启用' if config['auto_submit'] else '未启用'}")
    print(f"授权时间(consent_at): {config['consent_at'] or '未授权'}")
    print(f"每日上限(max_issues_per_day): {config['max_issues_per_day']}")
    print(f"状态统计: pending={counts['pending']} submitted={counts['submitted']} "
          f"duplicate={counts['duplicate']}")
    if warning:
        print(f"警告: {warning}")
    if not pending:
        print("待提交: 无")
        return 0
    print("待提交:")
    for key, record, summary in pending:
        fingerprint = str(record.get("fingerprint") or key)[:8]
        category = sanitize_text(str(record.get("category", "other")))
        occurrences = record.get("occurrences")
        if isinstance(occurrences, bool) or not isinstance(occurrences, int):
            occurrences = 1
        print(f"  - {fingerprint} [{category}] {summary} (occurrences={occurrences})")
    return 0


def main(argv: Sequence[str] | None = None) -> int:
    parser = _build_parser()
    try:
        args = parser.parse_args(list(argv) if argv is not None else None)
    except FeedbackError as exc:
        print(_sanitize_error(str(exc)), file=sys.stderr)
        return 2
    except SystemExit as exc:
        if isinstance(exc.code, int):
            return exc.code
        return 0 if exc.code is None else 2
    try:
        if args.command == "report":
            return _cmd_report(args)
        if args.command == "setup":
            return _cmd_setup(args)
        if args.command == "flush":
            return _cmd_flush(args)
        if args.command == "status":
            return _cmd_status(args)
        raise FeedbackError("未知子命令")
    except FeedbackError as exc:
        print(_sanitize_error(str(exc)), file=sys.stderr)
        return 2
    except Exception as exc:  # 避免向用户泄露堆栈或原始路径/凭据
        print(_sanitize_error(f"操作失败: {type(exc).__name__}: {exc}"), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
