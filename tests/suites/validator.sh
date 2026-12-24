# validate-skills native CLI tests on temp skill repositories.

VREPO=""
VALID_DESC="Use when validating skill fixtures in unit tests."

validator_setup_repo() {
    VREPO="$TEST_TMP/repo"
    mkdir -p "$VREPO/scripts/lib" "$VREPO/skills" || return 1
    for _f in validate-skills.ps1 validate-skills.cmd validate-skills.core.sh validate-skills.awk validate-skills.linux.sh validate-skills.mac.sh; do
        cp "$YANG_TEST_REPO/scripts/$_f" "$VREPO/scripts/" || return 1
    done
    for _f in posix.sh json.awk yang_common.ps1; do
        cp "$YANG_TEST_REPO/scripts/lib/$_f" "$VREPO/scripts/lib/" || return 1
    done
    return 0
}

validator_begin() {
    if ! validator_setup_repo; then
        _fail_assert "failed to copy validator scripts into temp repo"
        return 1
    fi
    return 0
}

run_validator() {
    run_tool_base "$VREPO/scripts/validate-skills" "$@"
}

v_write_default() {
    mkdir -p "$VREPO/skills/$1"
    {
        printf '%s\n' '---'
        printf 'name: %s\n' "$1"
        printf 'description: %s\n' "$VALID_DESC"
        printf '%s\n' '---'
        printf '%s\n' '# Demo'
    } > "$VREPO/skills/$1/SKILL.md"
}

v_write_skill_stdin() {
    mkdir -p "$VREPO/skills/$1"
    cat > "$VREPO/skills/$1/SKILL.md"
}

v_add_file_stdin() {
    _vaf_skill=$1
    _vaf_rel=$2
    mkdir -p "$VREPO/skills/$_vaf_skill/$(dirname "$_vaf_rel")"
    cat > "$VREPO/skills/$_vaf_skill/$_vaf_rel"
}

assert_validator_clean() {
    _avc_label=$1
    assert_exit "$_avc_label exit" 0 "$RUN_EXIT"
    assert_not_contains "$_avc_label no FAIL" "$RUN_OUT" "FAIL "
    assert_not_contains "$_avc_label no WARN" "$RUN_OUT" "WARN "
    assert_contains "$_avc_label summary" "$RUN_OUT" "errors: 0 | warnings: 0"
    assert_contains "$_avc_label passed" "$RUN_OUT" "validate-skills: passed"
}

test_validator_valid_skill_passes() {
    validator_begin || return
    v_write_default demo-skill
    run_validator
    assert_validator_clean "valid skill"
    assert_eq "valid skill stderr" "" "$RUN_ERR"

    run_validator --strict
    assert_exit "valid skill strict exit" 0 "$RUN_EXIT"
    assert_contains "valid skill strict passed" "$RUN_OUT" "validate-skills: passed"
}

test_validator_bom_and_eof_closing_delimiter() {
    validator_begin || return
    mkdir -p "$VREPO/skills/bom-skill"
    printf '\357\273\277---\nname: bom-skill\ndescription: Use when file has BOM and EOF closing delimiter.\n---' \
        > "$VREPO/skills/bom-skill/SKILL.md"
    run_validator
    assert_validator_clean "BOM skill"
}

test_validator_nested_metadata_does_not_shadow_top_level() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when checking top-level fields.
metadata:
  name: shadow-name
  description: shadow description
  short-description: 简短说明
---
# body
EOF
    run_validator
    assert_validator_clean "nested metadata"
}

test_validator_block_scalars_fold_and_strip() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: >
  Use when handling
  architecture debt.

  Keep concise.
license: |
  MIT
  Apache
allowed-tools: |-
  Bash
  Read
metadata:
  note: >-
    one
    two
---
# body
EOF
    run_validator
    assert_validator_clean "block scalars"
}

test_validator_quoted_values_with_colons_and_inner_quotes() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: "demo-skill"
description: 'Use when parsing: quoted: colons'
metadata:
  note: "ends with single quote'"
  single: 'ends with double quote"'
  wrapped: "'kept inner quotes'"
---
# body
EOF
    run_validator
    assert_validator_clean "quoted values"
}

test_validator_malformed_frontmatter_is_error() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
description: unquoted: colon
---
body
EOF
    run_validator
    assert_exit "unquoted colon exit" 1 "$RUN_EXIT"
    assert_contains "unquoted colon error" "$RUN_OUT" "缺少合法的 YAML frontmatter"

    mkdir -p "$VREPO/skills/demo-skill"
    printf '%s\n' '---' 'name: demo-skill' 'description: Use when open.' > "$VREPO/skills/demo-skill/SKILL.md"
    run_validator
    assert_exit "unclosed frontmatter exit" 1 "$RUN_EXIT"
    assert_contains "unclosed frontmatter error" "$RUN_OUT" "缺少合法的 YAML frontmatter"
}

test_validator_name_trailing_hyphen_rejected() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: foo-
description: Use when validating skill fixtures in unit tests.
---
# Demo
EOF
    run_validator
    assert_exit "trailing hyphen exit" 1 "$RUN_EXIT"
    assert_contains "trailing hyphen error" "$RUN_OUT" "foo-"
    assert_contains "trailing hyphen message" "$RUN_OUT" "FAIL "
}

test_validator_name_mismatch_is_error() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: other-skill
description: Use when validating skill fixtures in unit tests.
---
# Demo
EOF
    run_validator
    assert_exit "name mismatch exit" 1 "$RUN_EXIT"
    assert_contains "name mismatch error" "$RUN_OUT" "不一致"
    assert_not_contains "name mismatch not warning" "$RUN_OUT" "WARN "
}

test_validator_description_length_limits() {
    validator_begin || return
    for _len in 500 501 1024 1025; do
        _desc="Use when $(printf '%*s' "$((_len - 9))" '' | tr ' ' 'a')"
        mkdir -p "$VREPO/skills/demo-skill"
        {
            printf '%s\n' '---'
            printf '%s\n' 'name: demo-skill'
            printf 'description: %s\n' "$_desc"
            printf '%s\n' '---'
            printf '%s\n' '# Demo'
        } > "$VREPO/skills/demo-skill/SKILL.md"
        run_validator
        case "$_len" in
            500)
                assert_exit "len 500 exit" 0 "$RUN_EXIT"
                assert_not_contains "len 500 no warning" "$RUN_OUT" "WARN "
                assert_not_contains "len 500 no error" "$RUN_OUT" "FAIL "
                ;;
            501|1024)
                assert_exit "len $_len exit" 0 "$RUN_EXIT"
                assert_not_contains "len $_len no error" "$RUN_OUT" "FAIL "
                assert_contains "len $_len warning" "$RUN_OUT" "> 500"
                assert_not_contains "len $_len not over 1024" "$RUN_OUT" "1024 上限"
                ;;
            1025)
                assert_exit "len 1025 exit" 1 "$RUN_EXIT"
                assert_contains "len 1025 error" "$RUN_OUT" "1024 上限"
                assert_contains "len 1025 warning" "$RUN_OUT" "> 500"
                ;;
        esac
    done
    # --strict turns a warning-only skill into a failure.
    _desc="Use when $(printf '%*s' 492 '' | tr ' ' 'a')"
    {
        printf '%s\n' '---'
        printf '%s\n' 'name: demo-skill'
        printf 'description: %s\n' "$_desc"
        printf '%s\n' '---'
        printf '%s\n' '# Demo'
    } > "$VREPO/skills/demo-skill/SKILL.md"
    run_validator --strict
    assert_exit "strict warning exit" 1 "$RUN_EXIT"
    assert_contains "strict warning summary" "$RUN_OUT" "errors: 0 | warnings: 1"
    assert_contains "strict warning present" "$RUN_OUT" "WARN "
    assert_not_contains "strict no passed line" "$RUN_OUT" "validate-skills: passed"
}

test_validator_description_prefix_flow_and_angle_brackets() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Plain description with <tag> and step 1 wording.
---
# Demo
EOF
    run_validator
    assert_exit "banned description exit" 1 "$RUN_EXIT"
    assert_contains "angle bracket error" "$RUN_OUT" "不能包含 '<' 或 '>'"
    assert_contains "prefix warning" "$RUN_OUT" "开头"
    assert_contains "flow warning" "$RUN_OUT" "step 1"
}

test_validator_unknown_key_is_error() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
owner: nobody
---
# Demo
EOF
    run_validator
    assert_exit "unknown key exit" 1 "$RUN_EXIT"
    assert_contains "unknown key error" "$RUN_OUT" "owner"
    assert_contains "unknown key message" "$RUN_OUT" "未知字段"
}

test_validator_metadata_mapping_rules() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
metadata: not-a-map
---
# Demo
EOF
    run_validator
    assert_exit "metadata non-map exit" 1 "$RUN_EXIT"
    assert_contains "metadata non-map error" "$RUN_OUT" "metadata 必须是嵌套键值映射"

    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
metadata:
---
# Demo
EOF
    run_validator
    assert_exit "metadata empty block exit" 1 "$RUN_EXIT"
    assert_contains "metadata empty block error" "$RUN_OUT" "metadata"

    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
metadata: {}
---
# Demo
EOF
    run_validator
    assert_validator_clean "metadata explicit empty"
}

test_validator_flow_collection_description_is_error() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: [Use when checking flow collection]
---
# Demo
EOF
    run_validator
    assert_exit "flow collection description exit" 1 "$RUN_EXIT"
    assert_contains "flow collection description error" "$RUN_OUT" "description 必须是字符串"
}

test_validator_non_string_metadata_warns() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
metadata:
  count: 3
---
# Demo
EOF
    run_validator
    assert_exit "non-string metadata exit" 0 "$RUN_EXIT"
    assert_not_contains "non-string metadata no error" "$RUN_OUT" "FAIL "
    assert_contains "non-string metadata warning" "$RUN_OUT" "metadata.count"
    assert_contains "non-string metadata warn line" "$RUN_OUT" "WARN "
}

test_validator_compatibility_over_500_is_error() {
    validator_begin || return
    mkdir -p "$VREPO/skills/demo-skill"
    _compat=$(printf '%*s' 501 '' | tr ' ' 'x')
    {
        printf '%s\n' '---'
        printf '%s\n' 'name: demo-skill'
        printf '%s\n' 'description: Use when validating skill fixtures in unit tests.'
        printf 'compatibility: %s\n' "$_compat"
        printf '%s\n' '---'
        printf '%s\n' '# Demo'
    } > "$VREPO/skills/demo-skill/SKILL.md"
    run_validator
    assert_exit "compatibility 501 exit" 1 "$RUN_EXIT"
    assert_contains "compatibility 501 error" "$RUN_OUT" "compatibility"
}

test_validator_body_line_limit_excludes_frontmatter() {
    validator_begin || return
    for _lines in 500 501; do
        mkdir -p "$VREPO/skills/demo-skill"
        {
            printf '%s\n' '---'
            printf '%s\n' 'name: demo-skill'
            printf '%s\n' 'description: Use when validating skill fixtures in unit tests.'
            printf '%s\n' '---'
            awk -v n="$_lines" 'BEGIN { for (i = 0; i < n; i++) print "line " i }'
        } > "$VREPO/skills/demo-skill/SKILL.md"
        run_validator
        assert_exit "body $_lines exit" 0 "$RUN_EXIT"
        assert_not_contains "body $_lines no error" "$RUN_OUT" "FAIL "
        if [ "$_lines" = "500" ]; then
            assert_not_contains "body 500 no warning" "$RUN_OUT" "WARN "
        else
            assert_contains "body 501 warning" "$RUN_OUT" "正文"
            assert_contains "body 501 count" "$RUN_OUT" "501"
        fi
    done
}

test_validator_missing_reference_is_error() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
---
# Demo

[missing](references/missing.md)
EOF
    run_validator
    assert_exit "missing reference exit" 1 "$RUN_EXIT"
    assert_contains "missing reference name" "$RUN_OUT" "references/missing.md"
    assert_contains "missing reference msg" "$RUN_OUT" "不存在"
}

test_validator_path_traversal_reference_is_error() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
---
# Demo

[outside](../outside.md)
EOF
    printf '%s\n' '# Outside' > "$VREPO/skills/outside.md"
    run_validator
    assert_exit "path traversal exit" 1 "$RUN_EXIT"
    assert_contains "path traversal msg" "$RUN_OUT" "超出"
}

test_validator_internal_parent_reference_is_allowed() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
---
# Demo

[guide](references/../references/guide.md)
EOF
    v_add_file_stdin demo-skill references/guide.md <<'EOF'
# Guide
EOF
    run_validator
    assert_validator_clean "internal parent reference"
}

test_validator_directory_reference_is_error() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
---
# Demo

[dir](references)
EOF
    mkdir -p "$VREPO/skills/demo-skill/references"
    run_validator
    assert_exit "directory reference exit" 1 "$RUN_EXIT"
    assert_contains "directory reference name" "$RUN_OUT" "references"
    assert_contains "directory reference msg" "$RUN_OUT" "不存在"
}

test_validator_links_in_code_are_ignored() {
    validator_begin || return
    v_write_skill_stdin demo-skill <<'EOF'
---
name: demo-skill
description: Use when validating skill fixtures in unit tests.
---
# Demo

```markdown
[missing](references/missing.md)
```

Inline `[missing-inline](references/missing-inline.md)` is ignored.

[ok](references/guide.md)
EOF
    v_add_file_stdin demo-skill references/guide.md <<'EOF'
# Guide
EOF
    run_validator
    assert_validator_clean "code ignored links"
}

test_validator_links_in_nested_markdown_are_checked() {
    validator_begin || return
    v_write_default demo-skill
    v_add_file_stdin demo-skill references/guide.md <<'EOF'
# Guide

[bad](missing.md)
EOF
    run_validator
    assert_exit "nested markdown link exit" 1 "$RUN_EXIT"
    assert_contains "nested markdown source" "$RUN_OUT" "references/guide.md"
    assert_contains "nested markdown target" "$RUN_OUT" "missing.md"
}

test_validator_invalid_json_file_is_error() {
    validator_begin || return
    v_write_default demo-skill
    v_add_file_stdin demo-skill data.json <<'EOF'
{invalid
EOF
    run_validator
    assert_exit "invalid json exit" 1 "$RUN_EXIT"
    assert_contains "invalid json keyword" "$RUN_OUT" "JSON"
    assert_contains "invalid json filename" "$RUN_OUT" "data.json"
}

test_validator_non_text_extension_warns() {
    validator_begin || return
    v_write_default demo-skill
    v_add_file_stdin demo-skill assets/logo.png <<'EOF'
not-really-a-png
EOF
    run_validator
    assert_exit "non-text asset exit" 0 "$RUN_EXIT"
    assert_not_contains "non-text asset no error" "$RUN_OUT" "FAIL "
    assert_contains "non-text asset warning" "$RUN_OUT" "非文本"
    assert_contains "non-text asset filename" "$RUN_OUT" "logo.png"
}

test_validator_plugin_version_mismatch_warns() {
    validator_begin || return
    v_write_default demo-skill
    mkdir -p "$VREPO/.claude-plugin"
    cat > "$VREPO/.claude-plugin/plugin.json" <<'EOF'
{"name": "yang-skill", "version": "1.0.0"}
EOF
    cat > "$VREPO/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "yang-skill",
  "plugins": [
    {
      "name": "yang-skill",
      "version": "1.0.1",
      "source": "./"
    }
  ]
}
EOF
    run_validator
    assert_exit "plugin version mismatch exit" 0 "$RUN_EXIT"
    assert_not_contains "plugin version mismatch no error" "$RUN_OUT" "FAIL "
    assert_contains "plugin mismatch warning" "$RUN_OUT" "version '1.0.1'"
}

test_validator_plugin_manifest_requires_semver_and_matching_plugin() {
    validator_begin || return
    v_write_default demo-skill
    mkdir -p "$VREPO/.claude-plugin"
    cat > "$VREPO/.claude-plugin/plugin.json" <<'EOF'
{"name": "yang-skill", "version": "1.0"}
EOF
    cat > "$VREPO/.claude-plugin/marketplace.json" <<'EOF'
{"plugins": [{"name": "other-plugin"}]}
EOF
    run_validator
    assert_exit "plugin manifest invalid exit" 1 "$RUN_EXIT"
    assert_contains "plugin semver error" "$RUN_OUT" "semver"
    assert_contains "plugin missing name error" "$RUN_OUT" "缺少 'yang-skill'"
}

test_validator_plugin_semver_accepts_prerelease_and_build() {
    validator_begin || return
    v_write_default demo-skill
    mkdir -p "$VREPO/.claude-plugin"
    cat > "$VREPO/.claude-plugin/plugin.json" <<'EOF'
{"name": "yang-skill", "version": "1.0.0-alpha.1+build.5"}
EOF
    run_validator
    assert_exit "prerelease plugin version exit" 0 "$RUN_EXIT"
    assert_not_contains "prerelease plugin version no error" "$RUN_OUT" "FAIL "
}

test_validator_plugin_semver_rejects_bad_versions() {
    validator_begin || return
    v_write_default demo-skill
    mkdir -p "$VREPO/.claude-plugin"
    for _bad in "01.2.3" "1.0.0-alpha..1"; do
        printf '{"name": "yang-skill", "version": "%s"}\n' "$_bad" \
            > "$VREPO/.claude-plugin/plugin.json"
        run_validator
        assert_exit "bad semver $_bad exit" 1 "$RUN_EXIT"
        assert_contains "bad semver $_bad error" "$RUN_OUT" "semver"
    done
}

test_validator_rust_source_is_text() {
    validator_begin || return
    v_write_default demo-skill
    v_add_file_stdin demo-skill scripts/example.rs <<'EOF'
fn main() {}
EOF
    run_validator
    assert_exit "rust source exit" 0 "$RUN_EXIT"
    assert_not_contains "rust source no error" "$RUN_OUT" "FAIL "
    assert_not_contains "rust source no non-text warning" "$RUN_OUT" "非文本"
}

test_validator_cli_help_and_unknown_argument() {
    run_tool validate_skills --help
    assert_exit "validator --help exit" 0 "$RUN_EXIT"
    assert_contains "validator --help usage" "$RUN_OUT" "usage:"
    assert_contains "validator --help strict" "$RUN_OUT" "--strict"

    run_tool validate_skills --bogus
    assert_exit "validator unknown arg exit" 2 "$RUN_EXIT"
    assert_contains "validator unknown arg stderr" "$RUN_ERR" "unrecognized arguments: --bogus"

    run_tool validate_skills --strict=x
    assert_exit "validator explicit strict arg exit" 2 "$RUN_EXIT"
    assert_contains "validator explicit strict stderr" "$RUN_ERR" "ignored explicit argument 'x'"
}

test_validator_real_repo_strict() {
    run_tool validate_skills --strict
    assert_exit "real repo strict exit" 0 "$RUN_EXIT"
    assert_not_contains "real repo strict no FAIL" "$RUN_OUT" "FAIL "
    assert_not_contains "real repo strict no WARN" "$RUN_OUT" "WARN "
    assert_contains "real repo strict passed" "$RUN_OUT" "validate-skills: passed"
}

begin_suite validator
run_test valid_skill_passes test_validator_valid_skill_passes
run_test bom_eof_delimiter test_validator_bom_and_eof_closing_delimiter
run_test nested_metadata test_validator_nested_metadata_does_not_shadow_top_level
run_test block_scalars test_validator_block_scalars_fold_and_strip
run_test quoted_values test_validator_quoted_values_with_colons_and_inner_quotes
run_test malformed_frontmatter test_validator_malformed_frontmatter_is_error
run_test name_trailing_hyphen test_validator_name_trailing_hyphen_rejected
run_test name_mismatch test_validator_name_mismatch_is_error
run_test description_lengths test_validator_description_length_limits
run_test description_prefix_flow_angle test_validator_description_prefix_flow_and_angle_brackets
run_test unknown_key test_validator_unknown_key_is_error
run_test metadata_mapping test_validator_metadata_mapping_rules
run_test flow_collection_description test_validator_flow_collection_description_is_error
run_test non_string_metadata test_validator_non_string_metadata_warns
run_test compatibility_over_500 test_validator_compatibility_over_500_is_error
run_test body_line_limit test_validator_body_line_limit_excludes_frontmatter
run_test missing_reference test_validator_missing_reference_is_error
run_test path_traversal test_validator_path_traversal_reference_is_error
run_test internal_parent_reference test_validator_internal_parent_reference_is_allowed
run_test directory_reference test_validator_directory_reference_is_error
run_test links_in_code_ignored test_validator_links_in_code_are_ignored
run_test nested_markdown_links test_validator_links_in_nested_markdown_are_checked
run_test invalid_json_file test_validator_invalid_json_file_is_error
run_test non_text_warning test_validator_non_text_extension_warns
run_test plugin_version_mismatch test_validator_plugin_version_mismatch_warns
run_test plugin_manifest_errors test_validator_plugin_manifest_requires_semver_and_matching_plugin
run_test plugin_semver_prerelease test_validator_plugin_semver_accepts_prerelease_and_build
run_test plugin_semver_bad_versions test_validator_plugin_semver_rejects_bad_versions
run_test rust_source_text test_validator_rust_source_is_text
run_test cli_help_and_unknown test_validator_cli_help_and_unknown_argument
run_test real_repo_strict test_validator_real_repo_strict
end_suite
