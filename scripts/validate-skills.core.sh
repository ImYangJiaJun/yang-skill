#!/bin/sh
# Native POSIX shell + POSIX awk implementation of scripts/validate-skills.py.
# No Python/Perl/Node dependency at runtime.

set -u

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
. "$SCRIPT_DIR/lib/posix.sh"

PROG=${YANG_VALIDATE_PROG:-$(basename -- "$0")}

usage_text() {
    printf 'usage: %s [-h] [--strict]\n' "$PROG"
}

print_help() {
    printf 'usage: %s [-h] [--strict]\n' "$PROG"
    printf '\n'
    printf 'options:\n'
    printf '  -h, --help  show this help message and exit\n'
    printf '  --strict    把警告也视为失败\n'
}

cli_error() {
    usage_text >&2
    printf '%s: error: %s\n' "$PROG" "$1" >&2
    exit 2
}

add_unrec() {
    if [ -z "$UNREC" ]; then UNREC=$1; else UNREC="$UNREC $1"; fi
}

long_matches() {
    # $1 = option name without leading --, $2 = canonical option name
    [ "${#1}" -gt 0 ] || return 1
    [ "${#1}" -le "${#2}" ] || return 1
    [ "${2#"$1"}" != "$2" ]
}

STRICT=0
UNREC=""
seen_dashdash=0
for arg in "$@"; do
    if [ "$seen_dashdash" = 1 ]; then
        add_unrec "$arg"
        continue
    fi
    case "$arg" in
        --)
            add_unrec "$arg"
            seen_dashdash=1
            ;;
        --*=*)
            name=${arg%%=*}
            val=${arg#*=}
            bare=${name#--}
            if long_matches "$bare" "help"; then
                cli_error "argument -h/--help: ignored explicit argument '$val'"
            elif long_matches "$bare" "strict"; then
                cli_error "argument --strict: ignored explicit argument '$val'"
            elif [ -z "$bare" ]; then
                cli_error "ambiguous option: $arg could match --help, --strict"
            else
                add_unrec "$arg"
            fi
            ;;
        --*)
            bare=${arg#--}
            if long_matches "$bare" "help"; then
                print_help
                exit 0
            elif long_matches "$bare" "strict"; then
                STRICT=1
            else
                add_unrec "$arg"
            fi
            ;;
        -?*)
            if [ "${arg#-h}" != "$arg" ]; then
                print_help
                exit 0
            fi
            add_unrec "$arg"
            ;;
        *)
            add_unrec "$arg"
            ;;
    esac
done

if [ -n "$UNREC" ]; then
    cli_error "unrecognized arguments: $UNREC"
fi

ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd -P)
SKILLS="$ROOT/skills"

case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) WIN=1 ;;
    *) WIN=0 ;;
esac

TMPD=$(yang_mktemp_dir) || exit 1
trap 'rm -rf "$TMPD"' EXIT HUP INT TERM
MANIFEST="$TMPD/manifest"
: > "$MANIFEST"

{
    if [ "$WIN" = 1 ]; then
        printf 'MODE\twin\n'
    else
        printf 'MODE\tposix\n'
    fi
    printf 'STRICT\t%s\n' "$STRICT"
} >> "$MANIFEST"

if [ ! -d "$SKILLS" ]; then
    if [ "$WIN" = 1 ] && command -v cygpath >/dev/null 2>&1; then
        MISSING_DISPLAY=$(cygpath -w "$SKILLS")
    else
        MISSING_DISPLAY=$SKILLS
    fi
    printf 'MISSING\t1\t%s\n' "$MISSING_DISPLAY" >> "$MANIFEST"
    printf 'SKILL_COUNT\t0\n' >> "$MANIFEST"
else
    SKILL_COUNT=0
    idx=0
    # Enumerate immediate subdirectories (including hidden) using POSIX globs.
    for entry in "$SKILLS"/* "$SKILLS"/.[!.]* "$SKILLS"/..?*; do
        [ -d "$entry" ] || continue
        SKILL_COUNT=$((SKILL_COUNT + 1))
        idx=$((idx + 1))
        name=$(basename -- "$entry")
        abs="$SKILLS/$name"
        printf 'SKILL\t%s\t%s\t%s\n' "$idx" "$name" "$abs" >> "$MANIFEST"
        if [ -f "$entry/SKILL.md" ]; then
            mdpath="$entry/SKILL.md"
            printf 'SKILLMD\t%s\t%s\n' "$idx" "$mdpath" >> "$MANIFEST"
            filelist="$TMPD/files.$idx"
            find "$entry" \( -type f -o -type l \) -print > "$filelist" 2>/dev/null
            while IFS= read -r p; do
                [ -n "$p" ] || continue
                [ -f "$p" ] || continue
                rel=${p#"$entry"/}
                [ "$rel" != "$p" ] || continue
                printf 'FILE\t%s\t%s\t%s\n' "$idx" "$rel" "$p" >> "$MANIFEST"
            done < "$filelist"
        fi
    done
    printf 'SKILL_COUNT\t%s\n' "$SKILL_COUNT" >> "$MANIFEST"
fi

if [ -f "$ROOT/.claude-plugin/plugin.json" ]; then
    printf 'PLUGIN\t%s\n' "$ROOT/.claude-plugin/plugin.json" >> "$MANIFEST"
fi
if [ -f "$ROOT/.claude-plugin/marketplace.json" ]; then
    printf 'MARKET\t%s\n' "$ROOT/.claude-plugin/marketplace.json" >> "$MANIFEST"
fi

LC_ALL=C awk -f "$SCRIPT_DIR/lib/json.awk" -f "$SCRIPT_DIR/validate-skills.awk" "$MANIFEST"
status=$?
exit "$status"
