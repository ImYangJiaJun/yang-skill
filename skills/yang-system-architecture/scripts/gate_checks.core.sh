#!/bin/sh
# POSIX shell+awk entry for yang-system-architecture gate checks.
# Sourced helper lib/posix.sh; no Python/Perl/Node runtime dependency.

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
. "$SCRIPT_DIR/lib/posix.sh"
SCRIPT_DIR=$(yang_script_dir "$0")
AWK_SCRIPT="$SCRIPT_DIR/gate_checks.awk"
AUX_SENTINEL=$(printf '\001')

print_help() {
    cat <<'EOF'
usage: gate_checks.py [-h] [--self-test]

yang-system-architecture 架构门禁参考实现自测

options:
  -h, --help   show this help message and exit
  --self-test  运行内置断言自测
EOF
}

explicit_error() {
    printf 'usage: gate_checks.py [-h] [--self-test]\n' >&2
    printf "gate_checks.py: error: argument %s: ignored explicit argument '%s'\n" "$1" "$2" >&2
    exit 2
}

unrecognized_error() {
    printf 'usage: gate_checks.py [-h] [--self-test]\n' >&2
    printf 'gate_checks.py: error: unrecognized arguments: %s\n' "$1" >&2
    exit 2
}

ambiguous_error() {
    printf 'usage: gate_checks.py [-h] [--self-test]\n' >&2
    printf 'gate_checks.py: error: ambiguous option: %s could match --help, --self-test\n' "$1" >&2
    exit 2
}

selftest_fail() {
    msg=$1
    printf 'Traceback (most recent call last):\n' >&2
    printf 'AssertionError: %s\n' "$msg" >&2
    printf 'gate_checks self-test: FAILED (%s)\n' "$msg" >&2
    exit 1
}

awk_file_mode() {
    awk_mode=$1
    awk_file=$2
    { cat "$awk_file"; printf '\001'; } | LC_ALL=C awk -v BINMODE=3 -v mode="$awk_mode" -v sent="$AUX_SENTINEL" -f "$AWK_SCRIPT"
}

check_registered_migrations() {
    root=$1
    migrations_dir=$root/migrations
    [ -d "$migrations_dir" ] || return 0

    sql_rel_file=$TMP_WORK/sql_rel.txt
    src_rel_file=$TMP_WORK/src_rel.txt
    lit_file=$TMP_WORK/lits.txt

    (cd "$migrations_dir" && find . -type f -name '*.sql' -print | sed 's|^\./||' | LC_ALL=C sort) > "$sql_rel_file" || return 1
    if [ ! -s "$sql_rel_file" ]; then
        return 0
    fi

    : > "$src_rel_file"
    if [ -d "$root/src" ]; then
        (cd "$root" && find src -type f \( -name 'migrate.rs' -o -name 'migrations.rs' -o -path '*/migrate/mod.rs' \) -print | LC_ALL=C sort -u) > "$src_rel_file" || return 1
    fi
    src_found=$(wc -l < "$src_rel_file" | tr -d ' ')
    src_found=${src_found:-0}

    : > "$lit_file"
    if [ "$src_found" -gt 0 ]; then
        while IFS= read -r src_rel; do
            [ -n "$src_rel" ] || continue
            awk_file_mode migrate-lits "$root/$src_rel" >> "$lit_file" || return 1
        done < "$src_rel_file"
    fi

    LC_ALL=C GC_SQL_FILE="$sql_rel_file" GC_LIT_FILE="$lit_file" GC_SOURCE_COUNT="$src_found" awk -v BINMODE=3 -v mode=migrate-check -f "$AWK_SCRIPT" </dev/null
}

st_write_file() {
    st_path=$1
    mkdir -p "$(dirname "$st_path")" || selftest_fail "mkdir failed: $st_path"
    cat > "$st_path" || selftest_fail "write failed: $st_path"
}

st_expect_empty_errors() {
    st_out=$(check_registered_migrations "$1") || selftest_fail "check_registered_migrations failed: $1"
    [ -z "$st_out" ] || selftest_fail "expected no errors for $1, got: $st_out"
}

st_expect_errors() {
    st_root=$1
    st_expected=$2
    st_out=$(check_registered_migrations "$st_root") || selftest_fail "check_registered_migrations failed: $st_root"
    [ "$st_out" = "$st_expected" ] || selftest_fail "expected errors [$st_expected], got [$st_out]"
}

st_unregistered_error() {
    printf 'migrations/%s: SQL 迁移文件未在 migrate 源中登记，启动时会被静默漏执行' "$1"
}

run_selftest() {
    if [ ! -f "$AWK_SCRIPT" ]; then
        selftest_fail "missing awk implementation: $AWK_SCRIPT"
    fi
    TMP_WORK=$(yang_mktemp_dir) || selftest_fail "failed to create temp dir"
    trap 'rm -rf "$TMP_WORK"' EXIT HUP INT TERM

    # Core lexer/path/super/ratchet assertions run inside POSIX awk.
    if ! LC_ALL=C awk -v BINMODE=3 -v mode=selftest -f "$AWK_SCRIPT" </dev/null 2>"$TMP_WORK/awk.err"; then
        awk_err=$(cat "$TMP_WORK/awk.err")
        selftest_fail "$awk_err"
    fi
    [ ! -s "$TMP_WORK/awk.err" ] || selftest_fail "$(cat "$TMP_WORK/awk.err")"

    missing_src_err='migrations/: 发现 SQL 迁移文件但找不到 migrate 源（src/**/migrate.rs | src/**/migrations.rs | src/**/migrate/mod.rs），拒绝静默返回空结果'

    # 1. Empty repo / absent migrations dir / migrations not a directory.
    root="$TMP_WORK/repo_empty"
    mkdir -p "$root"
    st_expect_empty_errors "$root"

    root="$TMP_WORK/repo_empty_migrations"
    mkdir -p "$root/migrations"
    st_expect_empty_errors "$root"

    root="$TMP_WORK/repo_migrations_file"
    mkdir -p "$root"
    printf 'not a dir' > "$root/migrations"
    st_expect_empty_errors "$root"

    # 2. SQL exists but no migrate source discovered: refuse silent empty result.
    root="$TMP_WORK/repo_no_source"
    st_write_file "$root/migrations/001_init.sql" <<'EOF'
SELECT 1;
EOF
    st_expect_errors "$root" "$missing_src_err"

    # 3. Comments/char/unrelated strings mentioning filename are not registrations.
    root="$TMP_WORK/repo_comments"
    st_write_file "$root/migrations/001_init.sql" <<'EOF'
SELECT 1;
EOF
    st_write_file "$root/src/migrate.rs" <<'EOF'
// "001_init.sql"
/* "001_init.sql" /* r#"001_init.sql"# */ */
const Q: char = '0';
const S: &str = "unrelated.sql";
EOF
    st_expect_errors "$root" "$(st_unregistered_error '001_init.sql')"

    # 4. Substring is not a match: 01_init.sql must not satisfy init.sql.
    root="$TMP_WORK/repo_substring"
    st_write_file "$root/migrations/init.sql" <<'EOF'
SELECT 1;
EOF
    st_write_file "$root/src/migrate.rs" <<'EOF'
const FILES: &[&str] = &["01_init.sql"];
EOF
    st_expect_errors "$root" "$(st_unregistered_error 'init.sql')"

    # 5. Recursive migrations + src/infrastructure/migrate.rs + raw/normal strings + backslash normalization.
    root="$TMP_WORK/repo_recursive"
    st_write_file "$root/migrations/001_init.sql" <<'EOF'
SELECT 1;
EOF
    st_write_file "$root/migrations/sub/002_ext.sql" <<'EOF'
SELECT 2;
EOF
    st_write_file "$root/migrations/deep/003_more.sql" <<'EOF'
SELECT 3;
EOF
    st_write_file "$root/src/infrastructure/migrate.rs" <<'EOF'
const A: &str = r#"001_init.sql"#;
const B: &str = "sub\\002_ext.sql";
const C: &str = r#"migrations/deep/003_more.sql"#;
EOF
    st_expect_empty_errors "$root"

    # 6. Unique basename can register a nested file (bare filename only).
    root="$TMP_WORK/repo_unique_basename"
    st_write_file "$root/migrations/sub/002_ext.sql" <<'EOF'
SELECT 2;
EOF
    st_write_file "$root/src/infrastructure/migrate.rs" <<'EOF'
const B: &str = "002_ext.sql";
EOF
    st_expect_empty_errors "$root"

    # 7. Directory-bearing registration must match the exact path, not basename.
    root="$TMP_WORK/repo_wrong_dir"
    st_write_file "$root/migrations/sub/init.sql" <<'EOF'
SELECT 1;
EOF
    st_write_file "$root/src/migrate.rs" <<'EOF'
const S: &str = "wrong/init.sql";
EOF
    st_expect_errors "$root" "$(st_unregistered_error 'sub/init.sql')"
    st_write_file "$root/src/migrate.rs" <<'EOF'
const S: &str = "sub/init.sql";
EOF
    st_expect_empty_errors "$root"

    # 8. Duplicate basenames require full relative paths; src/**/migrate/mod.rs discovery.
    root="$TMP_WORK/repo_duplicate_basename"
    st_write_file "$root/migrations/a/dup.sql" <<'EOF'
SELECT 1;
EOF
    st_write_file "$root/migrations/b/dup.sql" <<'EOF'
SELECT 2;
EOF
    st_write_file "$root/src/infrastructure/migrate/mod.rs" <<'EOF'
const A: &str = "dup.sql";
EOF
    st_expect_errors "$root" "$(printf '%s\n%s' "$(st_unregistered_error 'a/dup.sql')" "$(st_unregistered_error 'b/dup.sql')")"
    st_write_file "$root/src/infrastructure/migrate/mod.rs" <<'EOF'
const A: &str = "a/dup.sql";
const B: &str = "migrations/b/dup.sql";
EOF
    st_expect_empty_errors "$root"

    # 9. src/**/migrations.rs also counts as a migrate source (nested + ./migrations prefix normalization).
    root="$TMP_WORK/repo_migrations_rs"
    st_write_file "$root/migrations/001.sql" <<'EOF'
SELECT 1;
EOF
    st_write_file "$root/src/migrations.rs" <<'EOF'
const M: &str = r#"001.sql"#;
EOF
    st_expect_empty_errors "$root"
    st_write_file "$root/src/nested/migrations.rs" <<'EOF'
const M: &str = "./migrations/001.sql";
EOF
    st_expect_empty_errors "$root"
}

is_help_prefix() {
    case "$1" in
        --h|--he|--hel|--help) return 0 ;;
        *) return 1 ;;
    esac
}

is_self_test_prefix() {
    case "$1" in
        --s|--se|--sel|--self|--self-|--self-t|--self-te|--self-tes|--self-test) return 0 ;;
        *) return 1 ;;
    esac
}

SELF=0
END_OF_OPTIONS=0
EXTRA_SEEN=0
EXTRA=""

append_extra() {
    if [ "$EXTRA_SEEN" -eq 0 ]; then
        EXTRA=$1
        EXTRA_SEEN=1
    else
        EXTRA="$EXTRA $1"
    fi
}

while [ $# -gt 0 ]; do
    arg=$1
    shift
    if [ "$END_OF_OPTIONS" -eq 1 ]; then
        append_extra "$arg"
        continue
    fi
    case "$arg" in
        --)
            append_extra "$arg"
            END_OF_OPTIONS=1
            ;;
        --*=*)
            name=${arg%%=*}
            val=${arg#*=}
            if [ "$name" = "--" ]; then
                ambiguous_error "$arg"
            elif is_help_prefix "$name"; then
                explicit_error "-h/--help" "$val"
            elif is_self_test_prefix "$name"; then
                explicit_error "--self-test" "$val"
            else
                append_extra "$arg"
            fi
            ;;
        --h|--he|--hel|--help)
            print_help
            exit 0
            ;;
        --s|--se|--sel|--self|--self-|--self-t|--self-te|--self-tes|--self-test)
            SELF=1
            ;;
        -h*)
            rest=${arg#-h}
            case "$rest" in
                =*) explicit_error "-h/--help" "${rest#=}" ;;
                *) print_help; exit 0 ;;
            esac
            ;;
        *)
            append_extra "$arg"
            ;;
    esac
done

if [ "$EXTRA_SEEN" -eq 1 ]; then
    unrecognized_error "$EXTRA"
fi

if [ "$SELF" -ne 1 ]; then
    print_help
    exit 2
fi

run_selftest
printf 'gate_checks self-test: OK\n'
exit 0
