#!/usr/bin/env bash
set -euo pipefail

# 把本仓库的 skills/* 以符号链接方式挂载到各 Agent 工具的技能目录。
# 约定：仓库是唯一事实源，工具目录只放符号链接，不放副本。

SCRIPT_DIR="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)"
DEFAULT_REPO="$(cd -- "$SCRIPT_DIR/.." >/dev/null 2>&1 && pwd -P)"

usage() {
  cat <<'EOF'
用法: sync-skills.sh [选项]

把本仓库 skills/* 以符号链接方式挂载到各 Agent 工具的技能目录。

选项:
  -t, --targets LIST     逗号分隔的目标列表（默认: claude,agents,gemini）
                         可选: claude, agents, gemini, codex
      --repo PATH        仓库根目录（默认: 脚本所在目录的上级）
      --create-targets   目标技能目录不存在时自动创建
      --remove           移除指向本仓库技能目录的符号链接
  -n, --dry-run          只打印计划动作，不做修改
  -h, --help             显示本帮助

目标目录:
  claude  $HOME/.claude/skills
  agents  $HOME/.agents/skills
  gemini  $HOME/.gemini/config/skills
  codex   ${CODEX_HOME:-$HOME/.codex}/skills
EOF
}

die_usage() {
  echo "错误：$1" >&2
  echo "使用 --help 查看用法。" >&2
  exit 2
}

target_root() {
  case "$1" in
    claude) printf '%s\n' "$HOME/.claude/skills" ;;
    agents) printf '%s\n' "$HOME/.agents/skills" ;;
    gemini) printf '%s\n' "$HOME/.gemini/config/skills" ;;
    codex)
      if [ -n "${CODEX_HOME:-}" ]; then
        printf '%s\n' "${CODEX_HOME%/}/skills"
      else
        printf '%s\n' "$HOME/.codex/skills"
      fi
      ;;
    *) return 1 ;;
  esac
}

resolve_dir() {
  local path="$1"
  local resolved=""

  if [ ! -d "$path" ]; then
    return 1
  fi
  if command -v realpath >/dev/null 2>&1; then
    if resolved="$(realpath "$path" 2>/dev/null)" && [ -n "$resolved" ]; then
      printf '%s\n' "$resolved"
      return 0
    fi
  fi
  if resolved="$(cd -- "$path" 2>/dev/null && pwd -P)" && [ -n "$resolved" ]; then
    printf '%s\n' "$resolved"
    return 0
  fi
  return 1
}

symlink_points_to() {
  local link_path="$1"
  local expected_dir="$2"
  local raw_target=""
  local combined=""
  local expected_real=""
  local target_real=""

  if [ ! -L "$link_path" ]; then
    return 1
  fi
  if ! raw_target="$(readlink "$link_path" 2>/dev/null)" || [ -z "$raw_target" ]; then
    return 1
  fi

  case "$raw_target" in
    /*) combined="$raw_target" ;;
    *) combined="$(dirname "$link_path")/$raw_target" ;;
  esac

  if ! expected_real="$(resolve_dir "$expected_dir")"; then
    return 1
  fi
  if ! target_real="$(resolve_dir "$combined")"; then
    return 1
  fi

  if [ "$expected_real" = "$target_real" ]; then
    return 0
  fi
  # realpath 不可用时，借助 inode 等价判断兜底（要求两侧路径真实存在）
  if [ "$expected_dir" -ef "$combined" ]; then
    return 0
  fi
  return 1
}

TARGETS_RAW="claude,agents,gemini"
REPO="$DEFAULT_REPO"
REMOVE=0
CREATE_TARGETS=0
DRY_RUN=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    -t|--targets)
      [ "$#" -ge 2 ] || die_usage "选项 $1 需要一个参数"
      TARGETS_RAW="$2"
      shift 2
      ;;
    --targets=*)
      TARGETS_RAW="${1#*=}"
      shift
      ;;
    --repo)
      [ "$#" -ge 2 ] || die_usage "选项 $1 需要一个参数"
      REPO="$2"
      shift 2
      ;;
    --repo=*)
      REPO="${1#*=}"
      shift
      ;;
    --remove)
      REMOVE=1
      shift
      ;;
    --create-targets)
      CREATE_TARGETS=1
      shift
      ;;
    -n|--dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -?*)
      die_usage "未知选项: $1"
      ;;
    *)
      die_usage "未知参数: $1"
      ;;
  esac
done
if [ "$#" -gt 0 ]; then
  die_usage "多余的参数: $*"
fi

if [ -z "$TARGETS_RAW" ]; then
  die_usage "--targets 不能为空"
fi
case "$TARGETS_RAW" in
  ,*|*,|*,,*)
    die_usage "--targets 格式无效: $TARGETS_RAW"
    ;;
esac

TARGETS=()
IFS=',' read -r -a TARGETS <<< "$TARGETS_RAW" || true
if [ "${#TARGETS[@]}" -eq 0 ]; then
  die_usage "--targets 不能为空"
fi
for target_name in "${TARGETS[@]}"; do
  case "$target_name" in
    claude|agents|gemini|codex) ;;
    *) die_usage "未知目标: $target_name（可选: claude, agents, gemini, codex）" ;;
  esac
done

REPO_INPUT="$REPO"
if [ ! -d "$REPO_INPUT" ]; then
  die_usage "仓库目录不存在: $REPO_INPUT"
fi
if ! RESOLVED_REPO="$(cd -- "$REPO_INPUT" 2>/dev/null && pwd -P)"; then
  die_usage "无法解析仓库目录: $REPO_INPUT"
fi
REPO="$RESOLVED_REPO"
if [ ! -r "$REPO" ]; then
  die_usage "仓库目录不可读: $REPO"
fi

SKILLS_DIR="$REPO/skills"
if [ ! -d "$SKILLS_DIR" ] || [ ! -r "$SKILLS_DIR" ]; then
  die_usage "找不到或无法读取技能目录: $SKILLS_DIR"
fi

SKILL_NAMES=()
SKILL_COUNT=0
for skill_dir in "$SKILLS_DIR"/*; do
  [ -d "$skill_dir" ] || continue
  [ -f "$skill_dir/SKILL.md" ] || continue
  SKILL_NAMES+=("${skill_dir##*/}")
  SKILL_COUNT=$((SKILL_COUNT + 1))
done

if [ "$SKILL_COUNT" -eq 0 ]; then
  echo "错误：$SKILLS_DIR 下没有任何包含 SKILL.md 的技能目录" >&2
  exit 2
fi

created=0
removed=0
skipped=0

for target in "${TARGETS[@]}"; do
  root="$(target_root "$target")"

  if [ ! -d "$root" ]; then
    if [ "$REMOVE" -eq 1 ]; then
      echo "[skip] 目标目录不存在: $root"
      skipped=$((skipped + 1))
      continue
    fi
    if [ "$CREATE_TARGETS" -eq 0 ]; then
      echo "[skip] 目标目录不存在: $root（可加 --create-targets 自动创建）"
      skipped=$((skipped + 1))
      continue
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "[dry-run] mkdir -p $root"
    else
      mkdir -p "$root"
      echo "[created] 目标目录 $root"
    fi
  fi

  for name in "${SKILL_NAMES[@]}"; do
    link_path="$root/$name"
    skill_path="$SKILLS_DIR/$name"

    if [ "$REMOVE" -eq 1 ]; then
      if [ ! -e "$link_path" ] && [ ! -L "$link_path" ]; then
        continue
      fi
      if symlink_points_to "$link_path" "$skill_path"; then
        if [ "$DRY_RUN" -eq 1 ]; then
          echo "[dry-run] rm $link_path"
        else
          rm "$link_path"
          echo "[removed] $link_path"
        fi
        removed=$((removed + 1))
      else
        echo "[keep] $link_path 未指向本仓库技能目录，跳过删除（请人工确认）"
        skipped=$((skipped + 1))
      fi
      continue
    fi

    if [ -e "$link_path" ] || [ -L "$link_path" ]; then
      if symlink_points_to "$link_path" "$skill_path"; then
        echo "[ok] $link_path 已指向本仓库"
      else
        echo "[warn] $link_path 已存在且未指向本仓库技能目录，跳过（请人工确认）"
        skipped=$((skipped + 1))
      fi
      continue
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
      echo "[dry-run] ln -s $skill_path $link_path"
    else
      ln -s "$skill_path" "$link_path"
      echo "[created] $link_path -> $skill_path"
    fi
    created=$((created + 1))
  done
done

echo ""
if [ "$DRY_RUN" -eq 1 ]; then
  echo "完成（dry-run，未做修改）：计划新建 $created，移除 $removed，跳过 $skipped"
else
  echo "完成：新建 $created，移除 $removed，跳过 $skipped"
fi
