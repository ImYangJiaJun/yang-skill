#!/bin/sh
# Shared POSIX entry for macOS/Linux: render the fixed change-notification card.

dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
[ -n "$dir" ] || exit 2
. "$dir/lib/posix.sh" || exit 2
dir=$(yang_script_dir "$0") || exit 2
[ -n "$dir" ] || exit 2

rc_error_exit() {
    printf 'render_card: %s\n' "$1" >&2
    exit 2
}

input=''
have_input=0
output=''
template=''
have_template=0

while [ $# -gt 0 ]; do
    case "$1" in
        --input)
            [ $# -ge 2 ] || rc_error_exit '--input 缺少参数值'
            input=$2
            have_input=1
            shift 2
            ;;
        --input=*)
            input=${1#*=}
            have_input=1
            shift
            ;;
        --output)
            [ $# -ge 2 ] || rc_error_exit '--output 缺少参数值'
            output=$2
            shift 2
            ;;
        --output=*)
            output=${1#*=}
            shift
            ;;
        --template)
            [ $# -ge 2 ] || rc_error_exit '--template 缺少参数值'
            template=$2
            have_template=1
            shift 2
            ;;
        --template=*)
            template=${1#*=}
            have_template=1
            shift
            ;;
        --help|-h)
            printf 'usage: render_card --input INPUT [--output OUTPUT] [--template TEMPLATE]\n'
            exit 0
            ;;
        *)
            rc_error_exit "未知参数: $1"
            ;;
    esac
done

[ "$have_input" -eq 1 ] || rc_error_exit '缺少必填参数 --input'

if [ "$have_template" -eq 0 ]; then
    skill_root=$(CDPATH= cd -- "$dir/.." && pwd -P) || skill_root=$dir/..
    template="$skill_root/assets/change-card.json"
fi

input_err=''
input_stdin=0
if [ "$input" = '-' ]; then
    input_stdin=1
else
    if [ -z "$input" ] || [ -d "$input" ]; then
        input_err=dir
    elif [ ! -e "$input" ]; then
        input_err=missing
    elif [ ! -r "$input" ]; then
        input_err=perm
    fi
fi

template_err=''
if [ -z "$template" ] || [ -d "$template" ]; then
    template_err=dir
elif [ ! -e "$template" ]; then
    template_err=missing
elif [ ! -r "$template" ]; then
    template_err=perm
fi

tmp_compact=$(yang_mktemp_file) || rc_error_exit '无法创建临时文件'
[ -n "$tmp_compact" ] || rc_error_exit '无法创建临时文件'
tmp_pretty=$(yang_mktemp_file) || rc_error_exit '无法创建临时文件'
[ -n "$tmp_pretty" ] || rc_error_exit '无法创建临时文件'
tmp_summary=$(yang_mktemp_file) || rc_error_exit '无法创建临时文件'
[ -n "$tmp_summary" ] || rc_error_exit '无法创建临时文件'

rc_cleanup() {
    rm -f -- "$tmp_compact" "$tmp_pretty" "$tmp_summary" 2>/dev/null || :
}
trap rc_cleanup 0
trap 'rc_cleanup; exit 2' 1 2 15

RC_INPUT_PATH=$input
RC_TEMPLATE_PATH=$template
RC_INPUT_ERR=$input_err
RC_TEMPLATE_ERR=$template_err
RC_INPUT_STDIN=$input_stdin
RC_OUTPUT_PATH=$output
RC_COMPACT=$tmp_compact
RC_PRETTY=$tmp_pretty
RC_SUMMARY=$tmp_summary
RC_PLATFORM=$(yang_platform)
export RC_INPUT_PATH RC_TEMPLATE_PATH RC_INPUT_ERR RC_TEMPLATE_ERR RC_INPUT_STDIN
export RC_OUTPUT_PATH RC_COMPACT RC_PRETTY RC_SUMMARY RC_PLATFORM

if [ "$input_stdin" -eq 1 ]; then
    LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/render_card.awk"
    rc=$?
elif [ -n "$input_err" ]; then
    LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/render_card.awk" </dev/null
    rc=$?
else
    LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/render_card.awk" < "$input"
    rc=$?
fi
[ "$rc" -eq 0 ] || exit "$rc"

if [ -z "$output" ]; then
    cat -- "$tmp_pretty" || exit 2
    exit 0
fi

parent=$(dirname -- "$output")
mkdir -p -- "$parent" 2>/dev/null || rc_error_exit '无法写入输出'
if ! cat -- "$tmp_pretty" > "$output" 2>/dev/null; then
    rc_error_exit '无法写入输出'
fi

hash=$(yang_sha256_file "$tmp_compact" 2>/dev/null) || rc_error_exit '无法计算内容哈希'
[ -n "$hash" ] || rc_error_exit '无法计算内容哈希'

RC_MODE=summary RC_HASH=$hash LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/render_card.awk"
exit $?
