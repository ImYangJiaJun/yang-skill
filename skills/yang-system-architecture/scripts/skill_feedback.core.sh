#!/bin/sh
# POSIX sh + awk implementation of skill_feedback.py (macOS/Linux).
# Keeps parity with the Python reference without Python/Perl/Node at runtime.

dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || {
    printf '%s\n' '操作失败: 无法定位脚本目录' >&2
    exit 1
}
if [ ! -f "$dir/lib/posix.sh" ]; then
    printf '%s\n' '操作失败: 缺少 lib/posix.sh' >&2
    exit 1
fi
. "$dir/lib/posix.sh"
awk_script="$dir/skill_feedback.awk"
json_awk="$dir/lib/json.awk"
if [ ! -f "$awk_script" ] || [ ! -f "$json_awk" ]; then
    printf '%s\n' '操作失败: 缺少 awk 脚本' >&2
    exit 1
fi

replace_file() {
    chmod 600 "$1" 2>/dev/null
    if mv -f -- "$1" "$2" 2>/dev/null; then
        chmod 600 "$2" 2>/dev/null
        return 0
    fi
    return 1
}

# ---- internal helpers invoked from awk -----------------------------------
case "${1:-}" in
    __sha256_file)
        yang_sha256_file "$2"
        exit $?
        ;;
    __replace_file)
        replace_file "$2" "$3"
        exit $?
        ;;
    __touch)
        touch -- "$2" 2>/dev/null
        exit 0
        ;;
    __gh_run)
        # __gh_run ARGS_FILE STDIN_FILE|- STDOUT_FILE STDERR_FILE RC_FILE TIMEOUT
        gh_args_file=$2
        gh_stdin_file=$3
        gh_out_file=$4
        gh_err_file=$5
        gh_rc_file=$6
        gh_timeout=${7:-20}
        : > "$gh_out_file" 2>/dev/null
        : > "$gh_err_file" 2>/dev/null
        rm -f -- "$gh_rc_file" 2>/dev/null
        set --
        if [ -f "$gh_args_file" ]; then
            while IFS= read -r gh_line || [ -n "$gh_line" ]; do
                set -- "$@" "$gh_line"
            done < "$gh_args_file"
        fi
        if [ "$gh_stdin_file" = "-" ] || [ -z "$gh_stdin_file" ]; then
            ( gh "$@" </dev/null >"$gh_out_file" 2>"$gh_err_file"; gh_rc=$?; printf '%s\n' "$gh_rc" > "$gh_rc_file" ) &
        else
            ( gh "$@" <"$gh_stdin_file" >"$gh_out_file" 2>"$gh_err_file"; gh_rc=$?; printf '%s\n' "$gh_rc" > "$gh_rc_file" ) &
        fi
        gh_pid=$!
        gh_start=$(date +%s)
        while [ ! -s "$gh_rc_file" ]; do
            gh_elapsed=$(( $(date +%s) - gh_start ))
            if [ "$gh_elapsed" -ge "$gh_timeout" ]; then
                kill "$gh_pid" 2>/dev/null
                if command -v pkill >/dev/null 2>&1; then
                    pkill -P "$gh_pid" 2>/dev/null
                fi
                wait "$gh_pid" 2>/dev/null
                printf '%s\n' '124' > "$gh_rc_file"
                break
            fi
            sleep 0.1 2>/dev/null || sleep 1
        done
        wait "$gh_pid" 2>/dev/null
        if [ ! -s "$gh_rc_file" ]; then
            printf '%s\n' '125' > "$gh_rc_file"
        fi
        exit 0
        ;;
esac

# ---- path and environment resolution --------------------------------------
expand_user() {
    __p=$1
    case "$__p" in
        "~") printf '%s' "${HOME:-}" ;;
        "~/"*)
            __rest=${__p#??}
            __h=${HOME:-}
            if [ -z "$__h" ]; then
                printf '%s' "$__p"
            elif [ "${__h%/}" != "$__h" ]; then
                printf '%s%s' "$__h" "$__rest"
            else
                printf '%s/%s' "$__h" "$__rest"
            fi
            ;;
        *) printf '%s' "$__p" ;;
    esac
}

normalize_path() {
    __raw=$1
    [ -n "$__raw" ] || { printf '.'; return; }
    __abs=0
    case "$__raw" in
        /*)
            __abs=1
            while [ "${__raw#/}" != "$__raw" ]; do __raw=${__raw#/}; done
            ;;
    esac
    __res=''
    __oldifs=$IFS
    IFS=/
    set -f
    for __part in $__raw; do
        case "$__part" in
            ''|'.') continue ;;
        esac
        if [ -z "$__res" ]; then
            __res=$__part
        else
            __res="$__res/$__part"
        fi
    done
    set +f
    IFS=$__oldifs
    if [ "$__abs" -eq 1 ]; then
        if [ -z "$__res" ]; then printf '/'; else printf '/%s' "$__res"; fi
    else
        if [ -z "$__res" ]; then printf '.'; else printf '%s' "$__res"; fi
    fi
}

join_path() {
    __base=$1
    __leaf=$2
    case "$__base" in
        ''|'.') printf '%s' "$__leaf" ;;
        '/') printf '/%s' "$__leaf" ;;
        */) printf '%s%s' "$__base" "$__leaf" ;;
        *) printf '%s/%s' "$__base" "$__leaf" ;;
    esac
}

strip_trailing_slashes() {
    __s=$1
    while [ "${__s%/}" != "$__s" ] && [ "$__s" != "/" ]; do
        __s=${__s%/}
    done
    printf '%s' "$__s"
}

# Resolve feedback home.
if [ -n "${YANG_SKILL_FEEDBACK_HOME:-}" ]; then
    raw_dir=$(expand_user "$YANG_SKILL_FEEDBACK_HOME")
    feedback_dir=$(normalize_path "$raw_dir")
else
    home_dir=$(expand_user "~")
    [ -n "$home_dir" ] || home_dir='/'
    feedback_dir=$(normalize_path "$(join_path "$home_dir" '.yang-skill/feedback')")
fi
config_path=$(join_path "$feedback_dir" 'config.json')
records_path=$(join_path "$feedback_dir" 'records.json')
lock_path=$(join_path "$feedback_dir" 'records.lock')

# Repo root is three directories above scripts/.
repo_root=$(CDPATH= cd -- "$dir/../../.." && pwd -P)
plugin_json=$(join_path "$repo_root" '.claude-plugin/plugin.json')

cwd_raw=$(pwd -P 2>/dev/null || pwd)
cwd_raw=$(strip_trailing_slashes "$cwd_raw")
[ -n "$cwd_raw" ] || cwd_raw='/'
if [ -d "$cwd_raw" ]; then
    cwd_real=$(CDPATH= cd -- "$cwd_raw" && pwd -P)
else
    cwd_real=$cwd_raw
fi
if [ -d "$repo_root" ]; then
    repo_real=$(CDPATH= cd -- "$repo_root" && pwd -P)
else
    repo_real=$repo_root
fi
if [ "$cwd_real" = "$repo_real" ]; then
    same_as_repo=1
else
    same_as_repo=0
fi

if command -v gh >/dev/null 2>&1; then
    gh_available=1
else
    gh_available=0
fi

now=$(yang_utc_now 2>/dev/null) || now=''
if [ -z "$now" ]; then
    # yang_utc_now already retries; last-resort fallback.
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)
fi

# ---- temp workdir, cleanup and locking ------------------------------------
workdir=''
lock_held=0
feedback_tmp=''

cleanup() {
    if [ "$lock_held" -eq 1 ] && [ -n "$lock_path" ]; then
        rm -rf -- "$lock_path" 2>/dev/null
        lock_held=0
    fi
    if [ -n "$feedback_tmp" ]; then
        rm -f -- "$feedback_tmp" 2>/dev/null
    fi
    if [ -n "$workdir" ] && [ -d "$workdir" ]; then
        rm -rf -- "$workdir" 2>/dev/null
    fi
    return 0
}
trap cleanup 0
trap 'cleanup; exit 130' 1 2 15

workdir=$(yang_mktemp_dir 2>/dev/null) || workdir=$(yang_mktemp_dir 2>/dev/null) || workdir=''
if [ -z "$workdir" ] || [ ! -d "$workdir" ]; then
    printf '%s\n' '操作失败: 无法创建临时目录' >&2
    exit 1
fi
case "$workdir" in
    /*) ;;
    *) workdir="$(pwd -P 2>/dev/null || pwd)/$workdir" ;;
esac

export YANG_PLATFORM="${YANG_PLATFORM:-linux}"
export YANG_SCRIPT_DIR="$dir"
export YANG_CORE_SH="$dir/skill_feedback.core.sh"
export YANG_WORKDIR="$workdir"
export YANG_FEEDBACK_DIR="$feedback_dir"
export YANG_CONFIG_PATH="$config_path"
export YANG_RECORDS_PATH="$records_path"
export YANG_LOCK_PATH="$lock_path"
export YANG_PLUGIN_JSON="$plugin_json"
export YANG_CWD_ENV="$cwd_raw"
export YANG_SAME_AS_REPO="$same_as_repo"
export YANG_GH_AVAILABLE="$gh_available"
export YANG_NOW="$now"

run_awk() {
    __m=$1
    shift
    LC_ALL=C awk -f "$json_awk" -f "$awk_script" -v mode="$__m" -v BINMODE=3 </dev/null
}

awk_print_error() {
    __msg=$1
    __code=$2
    if [ -n "${workdir:-}" ] && [ -d "$workdir" ]; then
        { printf '%s' "$__msg"; printf '\037'; } > "$workdir/err.msg" 2>/dev/null
        YANG_ERR_FILE="$workdir/err.msg" LC_ALL=C awk -f "$json_awk" -f "$awk_script" -v mode=print-error -v BINMODE=3 </dev/null >&2
    else
        printf '%s\n' "$__msg" >&2
    fi
    exit "$__code"
}

put_file() {
    { printf '%s' "$2"; printf '\037'; } > "$workdir/$1" 2>/dev/null || \
        awk_print_error "操作失败: 无法写入临时文件" 1
}

acquire_lock() {
    if ! mkdir -p -- "$feedback_dir" 2>/dev/null; then
        awk_print_error "操作失败: 无法创建反馈目录" 1
    fi
    __start=$(date +%s)
    while :; do
        if mkdir -- "$lock_path" 2>/dev/null; then
            printf '%s\n' "$$" > "$lock_path/pid" 2>/dev/null
            lock_held=1
            return 0
        fi
        # A stale regular lock file can be left by the Python implementation,
        # or a stale lock directory by an interrupted POSIX run.
        if [ -f "$lock_path" ]; then
            __mtime=$(stat -c %Y -- "$lock_path" 2>/dev/null || stat -f %m -- "$lock_path" 2>/dev/null || true)
            __now=$(date +%s)
            if [ -n "$__mtime" ] && [ $((__now - __mtime)) -gt 300 ]; then
                rm -f -- "$lock_path" 2>/dev/null
                continue
            fi
        elif [ -d "$lock_path" ]; then
            __mtime=$(stat -c %Y -- "$lock_path" 2>/dev/null || stat -f %m -- "$lock_path" 2>/dev/null || true)
            __now=$(date +%s)
            if [ -n "$__mtime" ] && [ $((__now - __mtime)) -gt 300 ]; then
                rm -rf -- "$lock_path" 2>/dev/null
                continue
            fi
        fi
        __elapsed=$(( $(date +%s) - __start ))
        if [ "$__elapsed" -ge 60 ]; then
            awk_print_error "records.json 正被其他进程写入，请稍后重试" 2
        fi
        sleep 0.05 2>/dev/null || sleep 1
    done
}

refresh_lock() {
    if [ "$lock_held" -eq 1 ] && [ -d "$lock_path" ]; then
        touch -- "$lock_path" 2>/dev/null
    fi
}

# ---- help text -------------------------------------------------------------
show_help_top() {
    cat <<'EOF'
usage: skill_feedback.py [-h] {report,setup,flush,status} ...

yang-skill 自反馈：记录 Skill 自身问题并在授权后提交脱敏 GitHub issue。

positional arguments:
  {report,setup,flush,status}
    report              记录一条 Skill 自身问题
    setup               显式授权自动提交
    flush               重试待提交反馈
    status              查看本地反馈状态（只读）

options:
  -h, --help            show this help message and exit
EOF
}

show_help_report() {
    cat <<'EOF'
usage: skill_feedback.py report [-h] [--json] [--dry-run]
                                [--category CATEGORY] [--summary SUMMARY]
                                [--expected EXPECTED] [--actual ACTUAL]
                                [--evidence PATH] [--mode MODE]
                                [--target-profile KEY=VALUE]

options:
  -h, --help            show this help message and exit
  --json                从 stdin 读取 JSON 对象
  --dry-run             仅校验、脱敏并打印标题/正文
  --category CATEGORY   问题类别: false_positive, false_negative, script_error,
                        doc_conflict, legacy_mapping, template_gap,
                        user_correction, other
  --summary SUMMARY     问题摘要（必填）
  --expected EXPECTED   期望行为
  --actual ACTUAL       实际行为
  --evidence PATH       Skill/仓库相对证据路径，可重复
  --mode MODE           运行模式: audit, design, implement, verify, skip, other
  --target-profile KEY=VALUE
                        目标画像键值；支持逗号分隔或重复传入
EOF
}

show_help_setup() {
    cat <<'EOF'
usage: skill_feedback.py setup [-h] [--enable-auto]

options:
  -h, --help     show this help message and exit
  --enable-auto  启用自动提交（必须显式提供）
EOF
}

show_help_flush() {
    cat <<'EOF'
usage: skill_feedback.py flush [-h] [--dry-run]

options:
  -h, --help  show this help message and exit
  --dry-run   仅打印待提交载荷，不写入不联网
EOF
}

show_help_status() {
    cat <<'EOF'
usage: skill_feedback.py status [-h]

options:
  -h, --help  show this help message and exit
EOF
}

# ---- option helpers --------------------------------------------------------
EXTRA_SEEN=0
EXTRA=''
RESOLVED=''
OPT_VALUE=''
TOOK=0
END_OPTS=0

append_extra() {
    if [ "$EXTRA_SEEN" -eq 0 ]; then
        EXTRA=$1
        EXTRA_SEEN=1
    else
        EXTRA="$EXTRA $1"
    fi
}

list_opts() {
    case "$1" in
        report)
            printf '%s' '--json --dry-run --category --summary --expected --actual --evidence --mode --target-profile --help'
            ;;
        setup)
            printf '%s' '--enable-auto --help'
            ;;
        flush)
            printf '%s' '--dry-run --help'
            ;;
        status)
            printf '%s' '--help'
            ;;
    esac
}

resolve_long_opt() {
    __opt=$1
    __cmd=$2
    __list=$(list_opts "$__cmd")
    for __o in $__list; do
        if [ "$__opt" = "$__o" ]; then
            RESOLVED=$__o
            return 0
        fi
    done
    case "$__opt" in
        --?*)
            __count=0
            __matches=''
            for __o in $__list; do
                case "$__o" in
                    "$__opt"*)
                        __count=$((__count + 1))
                        if [ -z "$__matches" ]; then
                            __matches=$__o
                        else
                            __matches="$__matches, $__o"
                        fi
                        ;;
                esac
            done
            if [ "$__count" -eq 1 ]; then
                RESOLVED=$__matches
                return 0
            fi
            if [ "$__count" -gt 1 ]; then
                awk_print_error "ambiguous option: $__opt could match $__matches" 2
            fi
            ;;
    esac
    return 1
}

take_value() {
    __opt=$1
    shift
    if [ "$#" -eq 0 ]; then
        awk_print_error "argument $__opt: expected one argument" 2
    fi
    __val=$1
    case "$__val" in
        -?*)
            awk_print_error "argument $__opt: expected one argument" 2
            ;;
    esac
    OPT_VALUE=$__val
    TOOK=1
}

check_ignored_explicit() {
    if [ "$EXPLICIT" -eq 1 ]; then
        awk_print_error "argument $1: ignored explicit argument '$EXPLICIT_VAL'" 2
    fi
}

# ---- command: report -------------------------------------------------------
parse_report_opts() {
    R_JSON=0
    R_DRY=0
    R_HAS_CAT=0
    R_HAS_SUM=0
    R_HAS_EXP=0
    R_HAS_ACT=0
    R_HAS_MODE=0
    R_EV_COUNT=0
    R_PROF_COUNT=0
    while [ "$#" -gt 0 ]; do
        arg=$1
        shift
        if [ "$END_OPTS" -eq 1 ]; then
            append_extra "$arg"
            continue
        fi
        EXPLICIT=0
        EXPLICIT_VAL=''
        case "$arg" in
            --)
                append_extra "--"
                END_OPTS=1
                continue
                ;;
            --*=*)
                opt_in=${arg%%=*}
                EXPLICIT_VAL=${arg#*=}
                EXPLICIT=1
                ;;
            --*)
                opt_in=$arg
                ;;
            -h)
                show_help_report
                exit 0
                ;;
            -*)
                append_extra "$arg"
                continue
                ;;
            *)
                append_extra "$arg"
                continue
                ;;
        esac
        if ! resolve_long_opt "$opt_in" report; then
            append_extra "$arg"
            continue
        fi
        opt=$RESOLVED
        case "$opt" in
            --help)
                check_ignored_explicit "$opt"
                show_help_report
                exit 0
                ;;
            --json)
                check_ignored_explicit "$opt"
                R_JSON=1
                ;;
            --dry-run)
                check_ignored_explicit "$opt"
                R_DRY=1
                ;;
            --category|--summary|--expected|--actual|--mode|--evidence|--target-profile)
                if [ "$EXPLICIT" -eq 1 ]; then
                    OPT_VALUE=$EXPLICIT_VAL
                else
                    TOOK=0
                    take_value "$opt" "$@"
                    if [ "$TOOK" -eq 1 ]; then
                        shift
                    fi
                fi
                case "$opt" in
                    --category)
                        put_file arg.category "$OPT_VALUE"
                        R_HAS_CAT=1
                        ;;
                    --summary)
                        put_file arg.summary "$OPT_VALUE"
                        R_HAS_SUM=1
                        ;;
                    --expected)
                        put_file arg.expected "$OPT_VALUE"
                        R_HAS_EXP=1
                        ;;
                    --actual)
                        put_file arg.actual "$OPT_VALUE"
                        R_HAS_ACT=1
                        ;;
                    --mode)
                        put_file arg.mode "$OPT_VALUE"
                        R_HAS_MODE=1
                        ;;
                    --evidence)
                        R_EV_COUNT=$((R_EV_COUNT + 1))
                        put_file "evidence.$R_EV_COUNT" "$OPT_VALUE"
                        ;;
                    --target-profile)
                        R_PROF_COUNT=$((R_PROF_COUNT + 1))
                        put_file "profile.$R_PROF_COUNT" "$OPT_VALUE"
                        ;;
                esac
                ;;
        esac
    done
    if [ "$EXTRA_SEEN" -eq 1 ]; then
        awk_print_error "unrecognized arguments: $EXTRA" 2
    fi
}

cmd_report() {
    parse_report_opts "$@"
    export YANG_EVIDENCE_COUNT="$R_EV_COUNT"
    export YANG_PROFILE_COUNT="$R_PROF_COUNT"
    if [ "$R_JSON" -eq 1 ]; then
        if [ "$R_HAS_CAT" -eq 1 ] || [ "$R_HAS_SUM" -eq 1 ] || [ "$R_HAS_EXP" -eq 1 ] || \
           [ "$R_HAS_ACT" -eq 1 ] || [ "$R_HAS_MODE" -eq 1 ] || \
           [ "$R_EV_COUNT" -gt 0 ] || [ "$R_PROF_COUNT" -gt 0 ]; then
            awk_print_error "--json 不能与 report 字段参数同时使用" 2
        fi
        export YANG_REPORT_JSON=1
        { cat; printf '\037'; } > "$workdir/stdin.json" 2>/dev/null || \
            awk_print_error "操作失败: 无法读取标准输入" 1
    else
        if [ "$R_HAS_CAT" -eq 0 ] || [ "$R_HAS_SUM" -eq 0 ]; then
            awk_print_error "report 需要 --category 与 --summary（或使用 --json）" 2
        fi
        export YANG_REPORT_JSON=0
        export YANG_HAS_EXPECTED="$R_HAS_EXP"
        export YANG_HAS_ACTUAL="$R_HAS_ACT"
        export YANG_HAS_MODE="$R_HAS_MODE"
    fi
    run_awk report-prepare
    __rc=$?
    [ "$__rc" -eq 0 ] || exit "$__rc"
    fp=$(yang_sha256_file "$workdir/fp.payload" 2>/dev/null) || fp=''
    case "$fp" in
        ''|*[!0-9a-f]*)
            awk_print_error "操作失败: 缺少可用的 SHA-256 工具" 1
            ;;
    esac
    if [ "${#fp}" -ne 64 ]; then
        awk_print_error "操作失败: SHA-256 输出长度异常" 1
    fi
    export YANG_FINGERPRINT="$fp"
    if [ "$R_DRY" -eq 1 ]; then
        run_awk report-dry
        exit $?
    fi
    acquire_lock
    if [ -e "$records_path" ]; then export YANG_RECORDS_EXISTS=1; else export YANG_RECORDS_EXISTS=0; fi
    feedback_tmp=$(mktemp "$feedback_dir/records.json.XXXXXX" 2>/dev/null) || \
        awk_print_error "操作失败: 无法创建临时文件" 1
    export YANG_RECORDS_TMP="$feedback_tmp"
    rm -f -- "$workdir/save.flag" 2>/dev/null
    run_awk report-main
    __rc=$?
    [ "$__rc" -eq 0 ] || exit "$__rc"
    if [ -f "$workdir/save.flag" ]; then
        if ! replace_file "$feedback_tmp" "$records_path"; then
            awk_print_error "操作失败: 无法写入 records.json" 1
        fi
        feedback_tmp=''
    fi
    exit 0
}

# ---- command: setup --------------------------------------------------------
parse_setup_opts() {
    S_ENABLE=0
    while [ "$#" -gt 0 ]; do
        arg=$1
        shift
        if [ "$END_OPTS" -eq 1 ]; then
            append_extra "$arg"
            continue
        fi
        EXPLICIT=0
        EXPLICIT_VAL=''
        case "$arg" in
            --)
                append_extra "--"
                END_OPTS=1
                continue
                ;;
            --*=*)
                opt_in=${arg%%=*}
                EXPLICIT_VAL=${arg#*=}
                EXPLICIT=1
                ;;
            --*)
                opt_in=$arg
                ;;
            -h)
                show_help_setup
                exit 0
                ;;
            -*)
                append_extra "$arg"
                continue
                ;;
            *)
                append_extra "$arg"
                continue
                ;;
        esac
        if ! resolve_long_opt "$opt_in" setup; then
            append_extra "$arg"
            continue
        fi
        opt=$RESOLVED
        case "$opt" in
            --help)
                check_ignored_explicit "$opt"
                show_help_setup
                exit 0
                ;;
            --enable-auto)
                check_ignored_explicit "$opt"
                S_ENABLE=1
                ;;
        esac
    done
    if [ "$EXTRA_SEEN" -eq 1 ]; then
        awk_print_error "unrecognized arguments: $EXTRA" 2
    fi
}

cmd_setup() {
    parse_setup_opts "$@"
    if [ "$S_ENABLE" -ne 1 ]; then
        awk_print_error "setup 需要显式 --enable-auto 才会启用自动提交" 2
    fi
    max_daily=$(run_awk config-max 2>/dev/null) || max_daily=''
    case "$max_daily" in
        ''|*[!0-9]*) max_daily=10 ;;
    esac
    if ! mkdir -p -- "$feedback_dir" 2>/dev/null; then
        awk_print_error "操作失败: 无法创建反馈目录" 1
    fi
    feedback_tmp=$(mktemp "$config_path.XXXXXX" 2>/dev/null) || \
        awk_print_error "操作失败: 无法创建临时文件" 1
    {
        printf '{\n'
        printf '  "repo": "ImYangJiaJun/yang-skill",\n'
        printf '  "auto_submit": true,\n'
        printf '  "consent_at": "%s",\n' "$now"
        printf '  "max_issues_per_day": %s\n' "$max_daily"
        printf '}\n'
    } > "$feedback_tmp" 2>/dev/null || awk_print_error "操作失败: 无法写入 config.json" 1
    if ! replace_file "$feedback_tmp" "$config_path"; then
        awk_print_error "操作失败: 无法写入 config.json" 1
    fi
    feedback_tmp=''
    printf '已启用自动提交(auto_submit=true)（仓库: ImYangJiaJun/yang-skill）\n'
    printf '配置文件: %s\n' "$config_path"
    exit 0
}

# ---- command: flush --------------------------------------------------------
parse_flush_opts() {
    F_DRY=0
    while [ "$#" -gt 0 ]; do
        arg=$1
        shift
        if [ "$END_OPTS" -eq 1 ]; then
            append_extra "$arg"
            continue
        fi
        EXPLICIT=0
        EXPLICIT_VAL=''
        case "$arg" in
            --)
                append_extra "--"
                END_OPTS=1
                continue
                ;;
            --*=*)
                opt_in=${arg%%=*}
                EXPLICIT_VAL=${arg#*=}
                EXPLICIT=1
                ;;
            --*)
                opt_in=$arg
                ;;
            -h)
                show_help_flush
                exit 0
                ;;
            -*)
                append_extra "$arg"
                continue
                ;;
            *)
                append_extra "$arg"
                continue
                ;;
        esac
        if ! resolve_long_opt "$opt_in" flush; then
            append_extra "$arg"
            continue
        fi
        opt=$RESOLVED
        case "$opt" in
            --help)
                check_ignored_explicit "$opt"
                show_help_flush
                exit 0
                ;;
            --dry-run)
                check_ignored_explicit "$opt"
                F_DRY=1
                ;;
        esac
    done
    if [ "$EXTRA_SEEN" -eq 1 ]; then
        awk_print_error "unrecognized arguments: $EXTRA" 2
    fi
}

cmd_flush() {
    parse_flush_opts "$@"
    export YANG_RECORDS_TMP=''
    if [ "$F_DRY" -eq 1 ]; then
        if [ -e "$records_path" ]; then export YANG_RECORDS_EXISTS=1; else export YANG_RECORDS_EXISTS=0; fi
        run_awk flush-dry
        exit $?
    fi
    acquire_lock
    if [ -e "$records_path" ]; then export YANG_RECORDS_EXISTS=1; else export YANG_RECORDS_EXISTS=0; fi
    feedback_tmp=$(mktemp "$feedback_dir/records.json.XXXXXX" 2>/dev/null) || \
        awk_print_error "操作失败: 无法创建临时文件" 1
    export YANG_RECORDS_TMP="$feedback_tmp"
    rm -f -- "$workdir/save.flag" 2>/dev/null
    run_awk flush-main
    __rc=$?
    [ "$__rc" -eq 0 ] || exit "$__rc"
    if [ -f "$workdir/save.flag" ]; then
        if ! replace_file "$feedback_tmp" "$records_path"; then
            awk_print_error "操作失败: 无法写入 records.json" 1
        fi
        feedback_tmp=''
    fi
    exit 0
}

# ---- command: status -------------------------------------------------------
parse_status_opts() {
    while [ "$#" -gt 0 ]; do
        arg=$1
        shift
        if [ "$END_OPTS" -eq 1 ]; then
            append_extra "$arg"
            continue
        fi
        EXPLICIT=0
        EXPLICIT_VAL=''
        case "$arg" in
            --)
                append_extra "--"
                END_OPTS=1
                continue
                ;;
            --*=*)
                opt_in=${arg%%=*}
                EXPLICIT_VAL=${arg#*=}
                EXPLICIT=1
                ;;
            --*)
                opt_in=$arg
                ;;
            -h)
                show_help_status
                exit 0
                ;;
            -*)
                append_extra "$arg"
                continue
                ;;
            *)
                append_extra "$arg"
                continue
                ;;
        esac
        if ! resolve_long_opt "$opt_in" status; then
            append_extra "$arg"
            continue
        fi
        opt=$RESOLVED
        case "$opt" in
            --help)
                check_ignored_explicit "$opt"
                show_help_status
                exit 0
                ;;
        esac
    done
    if [ "$EXTRA_SEEN" -eq 1 ]; then
        awk_print_error "unrecognized arguments: $EXTRA" 2
    fi
}

cmd_status() {
    parse_status_opts "$@"
    if [ -e "$records_path" ]; then export YANG_RECORDS_EXISTS=1; else export YANG_RECORDS_EXISTS=0; fi
    run_awk status
    exit $?
}

# ---- top-level dispatch ----------------------------------------------------
if [ "$#" -eq 0 ]; then
    awk_print_error "the following arguments are required: command" 2
fi
cmd=$1
shift
case "$cmd" in
    -h|--help)
        show_help_top
        exit 0
        ;;
    report)
        cmd_report "$@"
        ;;
    setup)
        cmd_setup "$@"
        ;;
    flush)
        cmd_flush "$@"
        ;;
    status)
        cmd_status "$@"
        ;;
    -*)
        awk_print_error "the following arguments are required: command" 2
        ;;
    *)
        awk_print_error "argument command: invalid choice: '$cmd' (choose from 'report', 'setup', 'flush', 'status')" 2
        ;;
esac
exit 0
