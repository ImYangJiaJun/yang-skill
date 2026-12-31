# Shared POSIX shell helpers sourced by *.core.sh scripts.
# Compatible with macOS BSD userland and GNU/Linux; no Python/Perl/Node needed.

yang_script_dir() {
    # dirname of the running script (pass $0)
    CDPATH= cd -- "$(dirname -- "$1")" && pwd -P
}

yang_sha256_stdin() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 | awk '{print $NF}'
    else
        echo "缺少 SHA-256 工具（需要 sha256sum、shasum 或 openssl）" >&2
        return 1
    fi
}

yang_sha256_text() {
    printf '%s' "$1" | yang_sha256_stdin
}

yang_sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum < "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 < "$1" | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 < "$1" | awk '{print $NF}'
    else
        echo "缺少 SHA-256 工具（需要 sha256sum、shasum 或 openssl）" >&2
        return 1
    fi
}

yang_utc_now() {
    date -u '+%Y-%m-%dT%H:%M:%SZ'
}

yang_platform() {
    if [ -n "${YANG_PLATFORM:-}" ]; then
        printf '%s' "$YANG_PLATFORM"
        return
    fi
    case "$(uname -s 2>/dev/null)" in
        Darwin) printf '%s' mac ;;
        Linux) printf '%s' linux ;;
        MINGW*|MSYS*|CYGWIN*) printf '%s' windows ;;
        *) printf '%s' unknown ;;
    esac
}

yang_mktemp_dir() {
    tmpbase=${TMPDIR:-/tmp}
    tmpbase=${tmpbase%/}
    mktemp -d "$tmpbase/yang.XXXXXX"
}

yang_mktemp_file() {
    tmpbase=${TMPDIR:-/tmp}
    tmpbase=${tmpbase%/}
    mktemp "$tmpbase/yang.XXXXXX"
}
