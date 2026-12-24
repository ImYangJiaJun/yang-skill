#!/usr/bin/env bash
# Ported from tests/test_change_notification.py (render_card, notify_state,
# deploy_notify_hook and repository integration checks).

CN_SKILL="$YANG_TEST_REPO/skills/yang-change-notification"
CN_SCRIPTS="$CN_SKILL/scripts"
CN_TEMPLATE="$CN_SKILL/assets/change-card.json"

cn_file_text() {
    tr -d '\r' < "$1"
}

cn_write_demo_payload() {
    cat > "$1" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [
    {"title": "导出订单支持按签收日期筛选", "record_id": "rec_demo_1"}
  ],
  "questions": [
    {"text": "跨月订单默认按签收月展示", "source": "group", "message_id": "om_demo_1"}
  ]
}
EOF
}

cn_write_system_url_payload() {
    # cn_write_system_url_payload <file> <raw JSON value or empty for absent>
    _csw_file=$1
    _csw_val=$2
    if [ -n "$_csw_val" ]; then
        cat > "$_csw_file" <<EOF
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "system_url": $_csw_val,
  "completed": [{"title": "需求", "record_id": "rec_demo_1"}],
  "questions": []
}
EOF
    else
        cat > "$_csw_file" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [{"title": "需求", "record_id": "rec_demo_1"}],
  "questions": []
}
EOF
    fi
}

cn_write_record_url_payload() {
    # cn_write_record_url_payload <file> <raw JSON value>
    _crw_file=$1
    _crw_val=$2
    cat > "$_crw_file" <<EOF
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [{"title": "需求", "record_id": "rec_demo_2", "record_url": $_crw_val}],
  "questions": []
}
EOF
}

cn_render_ok() {
    _cro_label=$1
    _cro_in=$2
    _cro_out=$3
    rm -f "$_cro_out"
    run_tool render_card --input "$_cro_in" --output "$_cro_out"
    assert_exit "render $_cro_label exit" 0 "$RUN_EXIT"
    assert_file "render $_cro_label card file" "$_cro_out"
}

cn_render_ok_stdin() {
    _cro_label=$1
    _cro_in="$TEST_TMP/payload-stdin-$_cro_label.json"
    cat > "$_cro_in"
    cn_render_ok "$_cro_label" "$_cro_in" "$TEST_TMP/card-$_cro_label.json"
}

cn_expect_render_error_file() {
    _cere_label=$1
    _cere_in=$2
    shift 2
    _cere_out="$TEST_TMP/error-$_cere_label.json"
    rm -f "$_cere_out"
    run_tool render_card --input "$_cere_in" --output "$_cere_out" "$@"
    assert_exit "render error $_cere_label exit" 2 "$RUN_EXIT"
    assert_contains "render error $_cere_label stderr prefix" "$RUN_ERR" "render_card:"
    assert_not_file "render error $_cere_label no card" "$_cere_out"
}

cn_expect_render_error_stdin() {
    _cere_label=$1
    _cere_in="$TEST_TMP/error-payload-$_cere_label.json"
    cat > "$_cere_in"
    cn_expect_render_error_file "$_cere_label" "$_cere_in"
}

# ---------------------------------------------------------------------------
# render_card
# ---------------------------------------------------------------------------

test_cn_template_structure() {
    assert_json_eq "template schema" "schema" "2.0" "$CN_TEMPLATE"
    _tpl=$(cn_file_text "$CN_TEMPLATE")
    _found=$(printf '%s\n' "$_tpl" | grep -o '{{[a-z0-9_]*}}' | sort -u)
    _expected=$(printf '%s\n' \
        '{{completed_count}}' '{{completed_items}}' '{{deploy_info}}' '{{deploy_time}}' \
        '{{project_name}}' '{{question_count}}' '{{questions_items}}' '{{summary_content}}' \
        '{{system_link}}' | sort -u)
    assert_eq "template placeholders" "$_expected" "$_found"
    assert_json_eq "completed_items tag" "@completed_items.tag" "markdown" "$CN_TEMPLATE"
    assert_json_eq "completed_items content" "@completed_items.content" "{{completed_items}}" "$CN_TEMPLATE"
    assert_json_eq "system_link tag" "@system_link.tag" "markdown" "$CN_TEMPLATE"
    assert_json_eq "system_link content" "@system_link.content" "{{system_link}}" "$CN_TEMPLATE"
    assert_not_contains "template has no lark_md" "$_tpl" "lark_md"
}

test_cn_render_valid_card() {
    cn_write_demo_payload "$TEST_TMP/payload.json"
    cn_render_ok "valid" "$TEST_TMP/payload.json" "$TEST_TMP/card.json"
    assert_json_eq "valid ok" "ok" "true"
    assert_json_eq "valid project_name" "project_name" "示例项目"
    assert_json_eq "valid scope" "scope" "user"
    assert_json_eq "valid completed_count" "completed_count" "1"
    assert_json_eq "valid question_count" "question_count" "1"
    _hash=$(json_get "content_hash")
    assert_match "valid content_hash hex" '^[0-9a-f]{64}$' "$_hash"
    _bytes=$(json_get "bytes")
    assert_le "valid bytes limit" 30720 "$_bytes"
    assert_contains "valid output path" "$(json_get output)" "card.json"

    _card="$TEST_TMP/card.json"
    assert_json_eq "card schema" "schema" "2.0" "$_card"
    assert_json_eq "card header title" "header.title.content" "部署完成通知" "$_card"
    _text=$(cn_file_text "$_card")
    assert_not_contains "card has no lark_md" "$_text" "lark_md"
    assert_not_contains "card has no unresolved placeholder" "$_text" "{{"
    assert_contains "card title" "$_text" "导出订单支持按签收日期筛选"
    assert_contains "card question" "$_text" "[群聊] 跨月订单默认按签收月展示"
    assert_contains "card sender" "$_text" "Claude 代发"
    assert_contains "card count completed" "$_text" "1 项"
    assert_contains "card count question" "$_text" "1 个"
    assert_not_contains "card no empty message" "$_text" "本次无已完成需求"
}

test_cn_render_empty_sides() {
    cat > "$TEST_TMP/both-empty.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [],
  "questions": []
}
EOF
    cn_expect_render_error_file "both-empty" "$TEST_TMP/both-empty.json"
    assert_contains "both-empty message" "$RUN_ERR" "空"

    cat > "$TEST_TMP/completed-only.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [{"title": "导出订单支持按签收日期筛选", "record_id": "rec_demo_1"}],
  "questions": []
}
EOF
    cn_render_ok "completed-only" "$TEST_TMP/completed-only.json" "$TEST_TMP/card-completed-only.json"
    _card="$TEST_TMP/card-completed-only.json"
    assert_json_eq "completed-only count" "completed_count" "1"
    assert_json_eq "completed-only question count" "question_count" "0"
    assert_json_missing "completed-only hides questions title" "@questions_title" "$_card"
    assert_json_missing "completed-only hides questions blocks" "@questions_items" "$_card"
    assert_json_len "completed-only one stats column" "@stats_block.columns" "1" "$_card"
    assert_json_eq "completed-only exact summary" "config.summary.content" "部署完成通知：示例项目 本次完成 1 项需求" "$_card"
    _text=$(cn_file_text "$_card")
    assert_not_contains "completed-only hides questions heading" "$_text" "已处理的问题"
    assert_contains "completed-only shows completed" "$_text" "导出订单支持按签收日期筛选"
    assert_not_contains "completed-only no zero questions" "$_text" "0 个"

    cat > "$TEST_TMP/questions-only.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [],
  "questions": [{"text": "跨月订单默认按签收月展示", "source": "group", "message_id": "om_demo_1"}]
}
EOF
    cn_render_ok "questions-only" "$TEST_TMP/questions-only.json" "$TEST_TMP/card-questions-only.json"
    _card="$TEST_TMP/card-questions-only.json"
    assert_json_eq "questions-only completed count" "completed_count" "0"
    assert_json_eq "questions-only question count" "question_count" "1"
    assert_json_missing "questions-only hides completed title" "@completed_title" "$_card"
    assert_json_missing "questions-only hides completed blocks" "@completed_items" "$_card"
    assert_json_len "questions-only one stats column" "@stats_block.columns" "1" "$_card"
    assert_json_eq "questions-only exact summary" "config.summary.content" "部署完成通知：示例项目 本次处理 1 个问题" "$_card"
    _text=$(cn_file_text "$_card")
    assert_not_contains "questions-only hides completed heading" "$_text" "本次完成"
    assert_not_contains "questions-only no zero completed" "$_text" "0 项"
    assert_contains "questions-only shows question" "$_text" "[群聊] 跨月订单默认按签收月展示"
}

test_cn_render_source_names() {
    _long60=$(repeat_str 长 60)
    _long39=$(repeat_str 长 39)
    cat > "$TEST_TMP/source-names.json" <<EOF
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [],
  "questions": [
    {"text": "跨月订单默认按签收月展示", "source": "group", "source_name": "  示例研发群  ", "message_id": "om_demo_1"},
    {"text": "内部账号映射调整", "source": "private", "source_name": "张明 <at id=\"all\">"},
    {"text": "历史数据回填口径", "source": "group", "source_name": "$_long60"},
    {"text": "无来源名称的问题", "source": "group"}
  ]
}
EOF
    cn_render_ok "source-names" "$TEST_TMP/source-names.json" "$TEST_TMP/card-source-names.json"
    _card="$TEST_TMP/card-source-names.json"
    _expected=$(printf '1. [群聊·示例研发群] 跨月订单默认按签收月展示\n2. [私聊·张明 < at id="all">] 内部账号映射调整\n3. [群聊·%s…] 历史数据回填口径\n4. [群聊] 无来源名称的问题' "$_long39")
    assert_json_eq "decoded question source lines" "@questions_items.text.content" "$_expected" "$_card"
    _text=$(cn_file_text "$_card")
    assert_not_contains "raw card no at tag" "$_text" "<at"

    _tok="ghp_$(repeat_str A 36)"
    cat > "$TEST_TMP/source-secret.json" <<EOF
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [],
  "questions": [{"text": "问题", "source": "group", "source_name": "$_tok", "message_id": "om_1"}]
}
EOF
    cn_expect_render_error_file "source-secret" "$TEST_TMP/source-secret.json"
    assert_contains "source secret detected" "$RUN_ERR" "GitHub 令牌"
    assert_not_contains "source secret not echoed" "$RUN_ERR" "$_tok"

    cat > "$TEST_TMP/source-nonstring.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [],
  "questions": [{"text": "问题", "source": "group", "source_name": 1, "message_id": "om_1"}]
}
EOF
    cn_expect_render_error_file "source-nonstring" "$TEST_TMP/source-nonstring.json"
    assert_contains "source non-string message" "$RUN_ERR" "source_name"
}

test_cn_render_system_url() {
    cn_write_system_url_payload "$TEST_TMP/no-url.json" ""
    cn_render_ok "no-url" "$TEST_TMP/no-url.json" "$TEST_TMP/card-no-url.json"
    _card="$TEST_TMP/card-no-url.json"
    assert_json_missing "no-url hides system link" "@system_link"
    assert_not_contains "no-url no link heading" "$(cn_file_text "$_card")" "系统访问地址"
    assert_not_contains "no-url no system_link placeholder" "$(cn_file_text "$_card")" "system_link"

    cn_write_system_url_payload "$TEST_TMP/https-url.json" '"https://example.test/app?env=prod#/home"'
    cn_render_ok "https-url" "$TEST_TMP/https-url.json" "$TEST_TMP/card-https-url.json"
    _card="$TEST_TMP/card-https-url.json"
    assert_json_eq "https-url link tag" "@system_link.tag" "markdown" "$_card"
    assert_json_eq "https-url link content" "@system_link.content" "系统访问地址：[打开系统](https://example.test/app?env=prod#/home)" "$_card"

    cn_write_system_url_payload "$TEST_TMP/http-url.json" '"http://example.test/app"'
    cn_render_ok "http-url" "$TEST_TMP/http-url.json" "$TEST_TMP/card-http-url.json"
    assert_json_eq "http-url link content" "@system_link.content" "系统访问地址：[打开系统](http://example.test/app)" "$TEST_TMP/card-http-url.json"

    cn_write_system_url_payload "$TEST_TMP/empty-url.json" '""'
    cn_render_ok "empty-url" "$TEST_TMP/empty-url.json" "$TEST_TMP/card-empty-url.json"
    assert_json_missing "empty-url hides system link" "@system_link" "$TEST_TMP/card-empty-url.json"

    _i=0
    while IFS= read -r _url; do
        [ -n "$_url" ] || continue
        _i=$((_i + 1))
        cn_write_system_url_payload "$TEST_TMP/bad-url.json" "\"$_url\""
        cn_expect_render_error_file "bad-url-$_i" "$TEST_TMP/bad-url.json"
        assert_contains "bad-url-$_i message" "$RUN_ERR" "system_url"
    done <<'EOF'
ftp://example.test/app
javascript:alert(1)
https://user:pass@example.test/app
https://example.test/a b
https://example.test/foo(bar)
https://example.test/?token=secret
https://example.test/?access_token=abc
EOF

    cn_write_system_url_payload "$TEST_TMP/number-url.json" '42'
    cn_expect_render_error_file "bad-url-number" "$TEST_TMP/number-url.json"
    assert_contains "bad-url-number message" "$RUN_ERR" "system_url"

    _tok="ghp_$(repeat_str A 36)"
    cn_write_system_url_payload "$TEST_TMP/secret-url.json" "\"https://example.test/?x=$_tok\""
    cn_expect_render_error_file "bad-url-secret" "$TEST_TMP/secret-url.json"
    assert_contains "secret-url detected" "$RUN_ERR" "GitHub 令牌"
}

test_cn_render_group_private_sources() {
    cat > "$TEST_TMP/group-private.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "group",
  "completed": [],
  "questions": [{"text": "发票抬头内部映射", "source": "private", "message_id": "om_1"}]
}
EOF
    cn_expect_render_error_file "group-private" "$TEST_TMP/group-private.json"
    assert_contains "group-private message" "$RUN_ERR" "私聊来源"

    cat > "$TEST_TMP/group-allow.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "group",
  "allow_private_in_group": true,
  "completed": [],
  "questions": [{"text": "发票抬头内部映射", "source": "private", "message_id": "om_1"}]
}
EOF
    cn_render_ok "group-allow" "$TEST_TMP/group-allow.json" "$TEST_TMP/card-group-allow.json"
    assert_json_eq "group-allow scope" "scope" "group"
    assert_contains "group-allow shows private prefix" "$(cn_file_text "$TEST_TMP/card-group-allow.json")" "[私聊] 发票抬头内部映射"

    cat > "$TEST_TMP/user-private.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [],
  "questions": [{"text": "发票抬头内部映射", "source": "private", "message_id": "om_1"}]
}
EOF
    cn_render_ok "user-private" "$TEST_TMP/user-private.json" "$TEST_TMP/card-user-private.json"
    assert_contains "user-private shows prefix" "$(cn_file_text "$TEST_TMP/card-user-private.json")" "[私聊] 发票抬头内部映射"
}

test_cn_render_sanitize() {
    cat > "$TEST_TMP/sanitize.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [
    {"title": "  <at id=\"all\">注意</at>\u0000\n  lark_md  多行  ", "record_id": "rec_demo_1"}
  ],
  "questions": []
}
EOF
    cn_render_ok "sanitize" "$TEST_TMP/sanitize.json" "$TEST_TMP/card-sanitize.json"
    _card="$TEST_TMP/card-sanitize.json"
    _text=$(cn_file_text "$_card")
    assert_contains "sanitize decoded content" "$(json_get @completed_items.content "$_card")" \
        '&#60; at id="all"&#62;注意&#60; /at&#62; lark&#95;md 多行'
    assert_not_contains "sanitize no raw at tag" "$_text" "<at"
    _nuls=$(LC_ALL=C tr -cd '\000' < "$_card" | wc -c | tr -d ' ')
    assert_eq "sanitize no NUL bytes" "0" "$_nuls"

    cat > "$TEST_TMP/lark-md-literal.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [{"title": "lark_md 字样", "record_id": "rec_demo_1"}],
  "questions": []
}
EOF
    cn_render_ok "lark-md-literal" "$TEST_TMP/lark-md-literal.json" "$TEST_TMP/card-lark-md-literal.json"
    assert_contains "lark_md literal escaped" "$(json_get @completed_items.content "$TEST_TMP/card-lark-md-literal.json")" "lark&#95;md"
}

test_cn_render_record_links() {
    cat > "$TEST_TMP/links.json" <<'EOF'
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [
    {"title": "导出订单支持按签收日期筛选", "record_id": "rec_demo_1", "record_url": "https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_1"},
    {"title": "对账单 [加急](*重点*)_v2", "record_id": "rec_demo_2", "record_url": "https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2"}
  ],
  "questions": [
    {"text": "跨月订单默认按签收月展示", "source": "group", "message_id": "om_demo_1"}
  ]
}
EOF
    cn_render_ok "links" "$TEST_TMP/links.json" "$TEST_TMP/card-links.json"
    _card="$TEST_TMP/card-links.json"
    _expected=$(printf '1. [导出订单支持按签收日期筛选](https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_1)\n2. [对账单 &#91;加急&#93;&#40;&#42;重点&#42;&#41;&#95;v2](https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2)')
    assert_json_eq "completed links markdown" "@completed_items.content" "$_expected" "$_card"
    assert_json_eq "completed items markdown tag" "@completed_items.tag" "markdown" "$_card"
    assert_json_eq "questions plain_text tag" "@questions_items.text.tag" "plain_text" "$_card"
}

test_cn_render_record_url_validation() {
    _i=0
    while IFS= read -r _url; do
        [ -n "$_url" ] || continue
        _i=$((_i + 1))
        cn_write_record_url_payload "$TEST_TMP/bad-record-url.json" "\"$_url\""
        cn_expect_render_error_file "bad-record-url-$_i" "$TEST_TMP/bad-record-url.json"
        assert_contains "bad-record-url-$_i message" "$RUN_ERR" "record_url"
    done <<'EOF'
http://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2
https://evil.example.com/base/base_demo?table=tbl_demo&record=rec_demo_2
https://example.feishu.cn/sheets/sheet_demo?table=tbl_demo&record=rec_demo_2
https://example.feishu.cn/base/base_demo?table=tbl_demo
https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2)
https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2&record=rec_demo_3
javascript:alert(1)
https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2#frag
EOF

    cn_write_record_url_payload "$TEST_TMP/bad-record-url-num.json" '1'
    cn_expect_render_error_file "bad-record-url-num" "$TEST_TMP/bad-record-url-num.json"
    assert_contains "bad-record-url-num message" "$RUN_ERR" "record_url"

    for _pair in 'empty:""' 'space:"   "' 'null:null'; do
        _name=${_pair%%:*}
        _val=${_pair#*:}
        cn_write_record_url_payload "$TEST_TMP/record-url-$_name.json" "$_val"
        cn_render_ok "record-url-$_name" "$TEST_TMP/record-url-$_name.json" "$TEST_TMP/card-record-url-$_name.json"
        assert_json_eq "record-url-$_name omitted link" "@completed_items.content" "1. 需求" "$TEST_TMP/card-record-url-$_name.json"
    done

    _good='https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2'
    cn_write_record_url_payload "$TEST_TMP/record-url-good.json" "\"$_good\""
    cn_render_ok "record-url-good" "$TEST_TMP/record-url-good.json" "$TEST_TMP/card-record-url-good.json"
    assert_json_eq "record-url-good attached link" "@completed_items.content" "1. [需求]($_good)" "$TEST_TMP/card-record-url-good.json"
}

test_cn_render_template_validation() {
    awk 'BEGIN { done=0 } {
        if (!done && index($0, "\"plain_text\"")) {
            sub(/"plain_text"/, "\"lark_md\"")
            done=1
        }
        print
    }' "$CN_TEMPLATE" > "$TEST_TMP/t-lark-md.json"
    cn_write_demo_payload "$TEST_TMP/payload.json"
    cn_expect_render_error_file "template-lark-md" "$TEST_TMP/payload.json" --template "$TEST_TMP/t-lark-md.json"
    assert_contains "template-lark-md message" "$RUN_ERR" "lark_md"

    awk 'BEGIN { done=0 } {
        if (!done && index($0, "\"element_id\": \"stats_block\"")) {
            sub(/"element_id": "stats_block"/, "\"element_id\": \"1bad\"")
            done=1
        }
        print
    }' "$CN_TEMPLATE" > "$TEST_TMP/t-bad-id.json"
    cn_expect_render_error_file "template-bad-id" "$TEST_TMP/payload.json" --template "$TEST_TMP/t-bad-id.json"
    assert_contains "template-bad-id message" "$RUN_ERR" "element_id"

    awk 'BEGIN { done=0 } {
        if (!done && index($0, "\"element_id\": \"completed_title\"")) {
            sub(/"element_id": "completed_title"/, "\"element_id\": \"stats_block\"")
            done=1
        }
        print
    }' "$CN_TEMPLATE" > "$TEST_TMP/t-dup-id.json"
    cn_expect_render_error_file "template-dup-id" "$TEST_TMP/payload.json" --template "$TEST_TMP/t-dup-id.json"
    assert_contains "template-dup-id message" "$RUN_ERR" "重复"
}

test_cn_render_template_placeholders() {
    cn_write_demo_payload "$TEST_TMP/payload.json"

    awk 'BEGIN { done=0 } {
        if (!done && index($0, "\"部署完成通知\"")) {
            sub(/"部署完成通知"/, "\"部署完成通知 {{extra_field}}\"")
            done=1
        }
        print
    }' "$CN_TEMPLATE" > "$TEST_TMP/t-extra.json"
    cn_expect_render_error_file "template-extra" "$TEST_TMP/payload.json" --template "$TEST_TMP/t-extra.json"
    assert_contains "template-extra message" "$RUN_ERR" "未知占位符"

    awk '{
        gsub(/\{\{project_name\}\}/, "示例")
        print
    }' "$CN_TEMPLATE" > "$TEST_TMP/t-missing.json"
    cn_expect_render_error_file "template-missing" "$TEST_TMP/payload.json" --template "$TEST_TMP/t-missing.json"
    assert_contains "template-missing message" "$RUN_ERR" "缺少占位符"
}

test_cn_render_overflow_and_truncation() {
    _i=1
    _items=""
    while [ "$_i" -le 12 ]; do
        if [ "$_i" -lt 10 ]; then
            _n="0$_i"
        else
            _n="$_i"
        fi
        if [ -n "$_items" ]; then
            _items="$_items,"
        fi
        _items="$_items
    {\"title\": \"需求$_n\", \"record_id\": \"rec_demo_$_i\"}"
        _i=$((_i + 1))
    done
    cat > "$TEST_TMP/many.json" <<EOF
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [$_items
  ],
  "questions": []
}
EOF
    cn_render_ok "many" "$TEST_TMP/many.json" "$TEST_TMP/card-many.json"
    _card="$TEST_TMP/card-many.json"
    assert_json_eq "many completed_count" "completed_count" "12"
    _content=$(json_get @completed_items.content "$_card")
    assert_contains "many overflow note" "$_content" "另有 2 项未展示"
    assert_contains "many includes item 10" "$_content" "需求10"
    assert_not_contains "many omits item 11" "$_content" "需求11"
    assert_contains "many stat 12 items" "$(cn_file_text "$_card")" "12 项"

    _long=$(repeat_str 甲 150)
    _long101=$(repeat_str 甲 101)
    cat > "$TEST_TMP/long-title.json" <<EOF
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [{"title": "$_long", "record_id": "rec_demo_1"}],
  "questions": []
}
EOF
    cn_render_ok "long-title" "$TEST_TMP/long-title.json" "$TEST_TMP/card-long-title.json"
    _content=$(json_get @completed_items.content "$TEST_TMP/card-long-title.json")
    assert_contains "long-title ellipsis" "$_content" "…"
    assert_not_contains "long-title truncated at 100" "$_content" "$_long101"
}

test_cn_render_secret_scan() {
    _tok="ghp_$(repeat_str A 36)"
    cat > "$TEST_TMP/secret-title.json" <<EOF
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.0.0，部署脚本成功",
  "scope": "user",
  "completed": [{"title": "$_tok", "record_id": "rec_demo_1"}],
  "questions": []
}
EOF
    cn_expect_render_error_file "secret-github" "$TEST_TMP/secret-title.json"
    assert_contains "secret-github label" "$RUN_ERR" "GitHub 令牌"
    assert_not_contains "secret-github hidden" "$RUN_ERR" "$_tok"

    _api="sk-$(repeat_str a 24)"
    _feishu="t-$(repeat_str B 24)"
    _priv='-----BEGIN RSA PRIVATE KEY-----'
    _idx=0
    for _case in "api:$_api:API 密钥" "feishu:$_feishu:飞书令牌" "private:$_priv:私钥"; do
        _idx=$((_idx + 1))
        _name=$(printf '%s' "$_case" | cut -d: -f1)
        _rest=$(printf '%s' "$_case" | cut -d: -f2-)
        _val=${_rest%:*}
        _label=${_rest##*:}
        cat > "$TEST_TMP/secret-$_name.json" <<EOF
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "$_val",
  "scope": "user",
  "completed": [{"title": "需求", "record_id": "rec_demo_1"}],
  "questions": []
}
EOF
        cn_expect_render_error_file "secret-$_name" "$TEST_TMP/secret-$_name.json"
        assert_contains "secret-$_name label" "$RUN_ERR" "$_label"
    done
}

test_cn_render_payload_validation() {
    cn_expect_render_error_stdin "extra-field" <<'EOF'
{"project_name":"示例项目","deploy_time":"2026-01-05 10:30","deploy_info":"版本","scope":"user","completed":[{"title":"需求","record_id":"rec_1"}],"questions":[],"extra_field":1}
EOF
    assert_contains "extra-field message" "$RUN_ERR" "extra_field"

    cn_expect_render_error_stdin "empty-project" <<'EOF'
{"project_name":"","deploy_time":"2026-01-05 10:30","deploy_info":"版本","scope":"user","completed":[{"title":"需求","record_id":"rec_1"}],"questions":[]}
EOF
    assert_contains "empty-project message" "$RUN_ERR" "project_name"

    cn_expect_render_error_stdin "bad-scope" <<'EOF'
{"project_name":"示例项目","deploy_time":"2026-01-05 10:30","deploy_info":"版本","scope":"private","completed":[{"title":"需求","record_id":"rec_1"}],"questions":[]}
EOF
    assert_contains "bad-scope message" "$RUN_ERR" "scope"

    cn_expect_render_error_stdin "bad-allow" <<'EOF'
{"project_name":"示例项目","deploy_time":"2026-01-05 10:30","deploy_info":"版本","scope":"group","allow_private_in_group":"yes","completed":[{"title":"需求","record_id":"rec_1"}],"questions":[]}
EOF
    assert_contains "bad-allow message" "$RUN_ERR" "allow_private_in_group"

    cn_expect_render_error_stdin "bad-question-source" <<'EOF'
{"project_name":"示例项目","deploy_time":"2026-01-05 10:30","deploy_info":"版本","scope":"user","completed":[],"questions":[{"text":"问题","source":"alice@example.com","message_id":"om_1"}]}
EOF
    assert_contains "bad-question-source message" "$RUN_ERR" "source"

    cn_expect_render_error_stdin "bad-record-id" <<'EOF'
{"project_name":"示例项目","deploy_time":"2026-01-05 10:30","deploy_info":"版本","scope":"user","completed":[{"title":"需求","record_id":1}],"questions":[]}
EOF
    assert_contains "bad-record-id message" "$RUN_ERR" "record_id"

    cn_expect_render_error_stdin "bad-question-key" <<'EOF'
{"project_name":"示例项目","deploy_time":"2026-01-05 10:30","deploy_info":"版本","scope":"user","completed":[],"questions":[{"text":"问题","source":"group","message_id":"om_1","x":1}]}
EOF
    assert_contains "bad-question-key message" "$RUN_ERR" "x"
}

test_cn_render_cli() {
    cn_write_demo_payload "$TEST_TMP/payload.json"

    run_tool render_card --help
    assert_exit "render --help exit" 0 "$RUN_EXIT"
    assert_contains "render --help usage" "$RUN_OUT" "usage:"
    assert_contains "render --help input option" "$RUN_OUT" "--input"

    run_tool render_card
    assert_exit "render missing input exit" 2 "$RUN_EXIT"
    assert_contains "render missing input message" "$RUN_ERR" "render_card:"

    run_tool render_card --bogus
    assert_exit "render unknown arg exit" 2 "$RUN_EXIT"
    assert_contains "render unknown arg message" "$RUN_ERR" "render_card:"

    RUN_STDIN=$(cat "$TEST_TMP/payload.json")
    run_tool render_card --input=- --output "$TEST_TMP/stdin-card.json"
    assert_exit "render stdin exit" 0 "$RUN_EXIT"
    assert_file "render stdin card file" "$TEST_TMP/stdin-card.json"
    assert_json_eq "render stdin ok" "ok" "true"
}

# ---------------------------------------------------------------------------
# notify_state
# ---------------------------------------------------------------------------

CN_PROJECT="示例项目"

cn_ns_json_set() {
    # cn_ns_json_set <variable> <json-text>
    printf -v "$1" '%s' "$2"
}

cn_ns_run() {
    run_tool notify_state "$@"
}

cn_ns_ok() {
    # cn_ns_ok <label> <args...>
    _cno_label=$1
    shift
    cn_ns_run "$@"
    assert_exit "notify_state $_cno_label exit" 0 "$RUN_EXIT"
}

cn_ns_err() {
    # cn_ns_err <label> <needle> <args...>
    _cne_label=$1
    _cne_needle=$2
    shift 2
    cn_ns_run "$@"
    assert_exit "notify_state $_cne_label exit" 2 "$RUN_EXIT"
    assert_eq "notify_state $_cne_label stdout empty" "" "$RUN_OUT"
    assert_json_eq "notify_state $_cne_label ok false" "ok" "false"
    assert_contains "notify_state $_cne_label error" "$(json_get error)" "$_cne_needle"
}

cn_ns_base_profile_json() {
    cn_ns_json_set "$1" '{"source_kind":"base","locator":{"base_token":"base_demo","table_id":"tbl_demo"},"title_field":"需求标题","completion_field":"IT处理完成","completion_kind":"checkbox","completion_value":"true"}'
}

test_cn_ns_profile() {
    cn_ns_base_profile_json _base

    cn_ns_err "profile-set-no-locator" "locator" profile-set --project "$CN_PROJECT" --json '{"source_kind":"base","title_field":"需求标题","completion_field":"IT处理完成","completion_kind":"checkbox","completion_value":"true"}'
    cn_ns_err "profile-set-no-completion-field" "completion_field" profile-set --project "$CN_PROJECT" --json '{"source_kind":"base","locator":{"base_token":"b","table_id":"t"},"title_field":"标题","completion_kind":"checkbox","completion_value":"true"}'
    cn_ns_err "profile-set-bad-kind" "completion_kind" profile-set --project "$CN_PROJECT" --json '{"source_kind":"base","locator":{"base_token":"b","table_id":"t"},"title_field":"标题","completion_field":"完成","completion_kind":"bogus","completion_value":"true"}'
    cn_ns_err "profile-set-empty-select" "completion_value" profile-set --project "$CN_PROJECT" --json '{"source_kind":"base","locator":{"base_token":"b","table_id":"t"},"title_field":"标题","completion_field":"完成","completion_kind":"select","completion_value":""}'

    cn_ns_ok "profile-get-missing" profile-get --project "$CN_PROJECT"
    assert_json_eq "profile-get-missing found" "found" "false"

    cn_ns_ok "profile-set-create" profile-set --project "$CN_PROJECT" --json "$_base"
    assert_json_eq "profile-set-create ok" "ok" "true"
    assert_json_eq "profile-set-create watermark_kept" "watermark_kept" "0"

    cn_ns_ok "profile-get-found" profile-get --project "$CN_PROJECT"
    assert_json_eq "profile-get-found found" "found" "true"

    cn_ns_ok "baseline" baseline --project "$CN_PROJECT" --record-ids "rec_demo_1,rec_demo_2"
    assert_json_eq "baseline ok" "ok" "true"

    _select='{"source_kind":"base","locator":{"base_token":"base_demo","table_id":"tbl_demo"},"title_field":"需求标题","completion_field":"状态","completion_kind":"select","completion_value":"已完成","notes":"改口径但保留水位"}'
    cn_ns_ok "profile-set-update" profile-set --project "$CN_PROJECT" --json "$_select"
    assert_json_eq "profile-set-update watermark_kept" "watermark_kept" "2"
    cn_ns_ok "profile-get-updated" profile-get --project "$CN_PROJECT"
    assert_json_eq "profile-set-update notified id" "profile.notified_record_ids[0]" "rec_demo_1"
    assert_json_eq "profile-set-update notified id second" "profile.notified_record_ids[1]" "rec_demo_2"
    assert_json_eq "profile-set-update completion_kind" "profile.completion_kind" "select"

    cn_ns_ok "profile-set-reset" profile-set --project "$CN_PROJECT" --json '{"source_kind":"manual"}' --reset-watermark
    assert_json_eq "profile-set-reset watermark_reset" "watermark_reset" "true"
    assert_json_len "profile-set-reset notified empty" "profile.notified_record_ids" "0"
    assert_json_eq "profile-set-reset source_kind" "profile.source_kind" "manual"
}

test_cn_ns_pending_and_baseline() {
    cn_ns_base_profile_json _base
    cn_ns_ok "profile" profile-set --project "$CN_PROJECT" --json "$_base"
    cn_ns_ok "baseline" baseline --project "$CN_PROJECT" --record-ids "rec_demo_1"

    cat > "$TEST_TMP/records.json" <<'EOF'
[
  {"record_id": "rec_demo_1", "title": "需求1", "completed": true},
  {"record_id": "rec_demo_2", "title": "需求2", "completed": true},
  {"record_id": "rec_demo_3", "title": "需求3", "completed": false},
  {"record_id": "rec_demo_4", "title": "需求4", "completed": true}
]
EOF
    RUN_STDIN=$(cat "$TEST_TMP/records.json")
    cn_ns_ok "pending-stdin" pending --project "$CN_PROJECT" --records=-
    assert_json_eq "pending-stdin completed" "completed_count" "3"
    assert_json_eq "pending-stdin pending" "pending_count" "2"
    assert_json_eq "pending-stdin already" "already_notified_count" "1"
    assert_json_len "pending-stdin pending list" "pending" "2"
    assert_json_eq "pending-stdin pending first" "pending[0].record_id" "rec_demo_2"
    assert_json_eq "pending-stdin pending second" "pending[1].record_id" "rec_demo_4"

    cat > "$TEST_TMP/bad-records.json" <<'EOF'
[{"record_id":"rec_demo_1","title":"需求1","completed":"true"}]
EOF
    cn_ns_err "pending-bad-completed" "completed" pending --project "$CN_PROJECT" --records "$TEST_TMP/bad-records.json"
    cn_ns_err "pending-missing-profile" "profile" pending --project "不存在项目" --records "$TEST_TMP/records.json"
}

test_cn_ns_system_url() {
    cn_ns_ok "profile-url" profile-set --project "地址项目" --json '{"source_kind":"manual","system_url":"https://example.test/erp?env=prod"}'
    assert_json_eq "profile-url stored" "profile.system_url" "https://example.test/erp?env=prod"

    cat > "$TEST_TMP/records-url.json" <<'EOF'
[{"record_id":"rec_demo_1","title":"需求一","completed":true}]
EOF
    cn_ns_ok "pending-url" pending --project "地址项目" --records "$TEST_TMP/records-url.json"
    assert_json_eq "pending-url carried" "system_url" "https://example.test/erp?env=prod"

    cn_ns_ok "status-url" status
    assert_json_eq "status-url carried" "profiles.地址项目.system_url" "https://example.test/erp?env=prod"

    cn_ns_base_profile_json _base
    cn_ns_ok "profile-legacy" profile-set --project "$CN_PROJECT" --json "$_base"
    cn_ns_ok "pending-legacy" pending --project "$CN_PROJECT" --records "$TEST_TMP/records-url.json"
    assert_json_eq "pending-legacy empty" "system_url" ""

    for _pair in 'ftp:ftp://example.test' 'creds:https://user:pass@example.test' 'token:https://example.test/?token=abc'; do
        _name=${_pair%%:*}
        _url=${_pair#*:}
        cn_ns_err "profile-bad-url-$_name" "system_url" profile-set --project "坏地址" --json "{\"source_kind\":\"manual\",\"system_url\":\"$_url\"}"
    done
    cn_ns_err "profile-bad-url-number" "system_url" profile-set --project "坏地址" --json '{"source_kind":"manual","system_url":42}'
}

test_cn_ns_record_url() {
    _origin_profile='{"source_kind":"base","locator":{"base_token":"base_demo","table_id":"tbl_demo","view_id":"vew_demo","origin":"https://example.feishu.cn"},"title_field":"需求标题","completion_field":"IT处理完成","completion_kind":"checkbox","completion_value":"true"}'
    cn_ns_ok "profile-origin" profile-set --project "链接项目" --json "$_origin_profile"

    cat > "$TEST_TMP/records-link.json" <<'EOF'
[{"record_id":"rec_demo_2","title":"需求二","completed":true}]
EOF
    cn_ns_ok "pending-record-url" pending --project "链接项目" --records "$TEST_TMP/records-link.json"
    assert_json_eq "pending-record-url value" "pending[0].record_url" "https://example.feishu.cn/base/base_demo?table=tbl_demo&view=vew_demo&record=rec_demo_2"

    cn_ns_ok "profile-no-view" profile-set --project "无视图项目" --json '{"source_kind":"base","locator":{"base_token":"base_demo","table_id":"tbl_demo","origin":"https://example.feishu.cn"},"title_field":"需求标题","completion_field":"IT处理完成","completion_kind":"checkbox","completion_value":"true"}'
    cn_ns_ok "pending-no-view" pending --project "无视图项目" --records "$TEST_TMP/records-link.json"
    assert_json_eq "pending-no-view url" "pending[0].record_url" "https://example.feishu.cn/base/base_demo?table=tbl_demo&record=rec_demo_2"

    cn_ns_base_profile_json _base
    cn_ns_ok "profile-legacy-base" profile-set --project "$CN_PROJECT" --json "$_base"
    cn_ns_ok "pending-legacy-base" pending --project "$CN_PROJECT" --records "$TEST_TMP/records-link.json"
    assert_json_missing "pending-legacy-base no record_url" "pending[0].record_url"

    cn_ns_ok "profile-sheet" profile-set --project "表格选区项目" --json '{"source_kind":"sheet","locator":{"spreadsheet_token":"sheet_demo","sheet_id":"sheet_tab_demo"},"title_field":"需求标题","completion_field":"完成","completion_kind":"checkbox","completion_value":"true"}'
    cn_ns_ok "pending-sheet" pending --project "表格选区项目" --records "$TEST_TMP/records-link.json"
    assert_json_missing "pending-sheet no record_url" "pending[0].record_url"

    for _origin in 'http://example.feishu.cn' 'https://example.com' 'https://example.feishu.cn/base/demo' 'https://example.feishu.cn:443'; do
        cn_ns_err "profile-bad-origin" "origin" profile-set --project "坏来源" --json "{\"source_kind\":\"base\",\"locator\":{\"base_token\":\"base_demo\",\"table_id\":\"tbl_demo\",\"origin\":\"$_origin\"},\"title_field\":\"需求标题\",\"completion_field\":\"IT处理完成\",\"completion_kind\":\"checkbox\",\"completion_value\":\"true\"}"
    done
    cn_ns_err "profile-bad-view-id" "view_id" profile-set --project "坏视图" --json '{"source_kind":"base","locator":{"base_token":"base_demo","table_id":"tbl_demo","origin":"https://example.feishu.cn","view_id":"view bad!"},"title_field":"需求标题","completion_field":"IT处理完成","completion_kind":"checkbox","completion_value":"true"}'
}

test_cn_ns_key_stability() {
    _h64=$(repeat_str a 64)
    cn_ns_ok "key-base" key --project "$CN_PROJECT" --content-hash "$_h64" --target-type group --target-id oc_demo
    _key1=$(json_get idempotency_key)
    assert_match "key prefix" '^dcn-' "$_key1"
    assert_le "key length" 50 "$(printf '%s' "$_key1" | wc -c | tr -d ' ')"

    cn_ns_ok "key-repeat" key --project "$CN_PROJECT" --content-hash "$_h64" --target-type group --target-id oc_demo
    assert_eq "key stable" "$_key1" "$(json_get idempotency_key)"

    cn_ns_ok "key-hash" key --project "$CN_PROJECT" --content-hash "$(repeat_str b 64)" --target-type group --target-id oc_demo
    _k2=$(json_get idempotency_key)
    assert_ne "key variant hash differs" "$_key1" "$_k2"
    cn_ns_ok "key-type" key --project "$CN_PROJECT" --content-hash "$_h64" --target-type user --target-id oc_demo
    _k3=$(json_get idempotency_key)
    assert_ne "key variant target-type differs" "$_key1" "$_k3"
    assert_ne "key variants hash/type distinct" "$_k2" "$_k3"
    cn_ns_ok "key-target-id" key --project "$CN_PROJECT" --content-hash "$_h64" --target-type group --target-id oc_other
    _k4=$(json_get idempotency_key)
    assert_ne "key variant target-id differs" "$_key1" "$_k4"
    assert_ne "key variant target-id differs from hash" "$_k2" "$_k4"
    assert_ne "key variant target-id differs from type" "$_k3" "$_k4"
    cn_ns_ok "key-project" key --project "其他项目" --content-hash "$_h64" --target-type group --target-id oc_demo
    _k5=$(json_get idempotency_key)
    assert_ne "key variant project differs" "$_key1" "$_k5"
    assert_ne "key variant project differs from hash" "$_k2" "$_k5"
    assert_ne "key variant project differs from type" "$_k3" "$_k5"
    assert_ne "key variant project differs from target-id" "$_k4" "$_k5"
}

CN_LIFE_HASH="ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"

cn_ns_life_common() {
    _cnlc_status=$1
    _cnlc_key=$2
    shift 2
    cn_ns_run record --project "$CN_PROJECT" --content-hash "$CN_LIFE_HASH" --target-type group --target-id oc_demo --idempotency-key "$_cnlc_key" --status "$_cnlc_status" "$@"
}

cn_ns_life_ok() {
    _cnllo_label=$1
    _cnllo_status=$2
    _cnllo_key=$3
    shift 3
    cn_ns_life_common "$_cnllo_status" "$_cnllo_key" "$@"
    assert_exit "notify_state $_cnllo_label exit" 0 "$RUN_EXIT"
}

cn_ns_life_err() {
    _cnlle_label=$1
    _cnlle_needle=$2
    _cnlle_status=$3
    _cnlle_key=$4
    shift 4
    cn_ns_life_common "$_cnlle_status" "$_cnlle_key" "$@"
    assert_exit "notify_state $_cnlle_label exit" 2 "$RUN_EXIT"
    assert_eq "notify_state $_cnlle_label stdout empty" "" "$RUN_OUT"
    assert_json_eq "notify_state $_cnlle_label ok false" "ok" "false"
    assert_contains "notify_state $_cnlle_label error" "$(json_get error)" "$_cnlle_needle"
}

cn_ns_life_check() {
    cn_ns_run check-duplicate --project "$CN_PROJECT" --content-hash "$CN_LIFE_HASH" --target-type group --target-id oc_demo
}

test_cn_ns_lifecycle() {
    cn_ns_base_profile_json _base
    cn_ns_ok "profile" profile-set --project "$CN_PROJECT" --json "$_base"
    cn_ns_ok "key" key --project "$CN_PROJECT" --content-hash "$CN_LIFE_HASH" --target-type group --target-id oc_demo
    _key=$(json_get idempotency_key)

    cn_ns_life_check
    assert_exit "check-new exit" 0 "$RUN_EXIT"
    assert_json_eq "check-new duplicate" "duplicate" "false"

    cn_ns_life_ok "record-pending" pending "$_key" --record-ids "rec_demo_2" --question-keys "om_demo_9"
    assert_json_eq "record-pending idempotent" "idempotent" "false"

    cn_ns_life_check
    assert_exit "check-pending exit" 0 "$RUN_EXIT"
    assert_json_eq "check-pending status" "status" "pending"
    assert_json_eq "check-pending duplicate" "duplicate" "true"

    cn_ns_life_ok "record-pending-again" pending "$_key"
    assert_json_eq "record-pending-again idempotent" "idempotent" "true"

    cn_ns_life_err "record-sent-no-message" "message_id" sent "$_key"
    cn_ns_life_ok "record-sent" sent "$_key" --message-id "om_demo_100" --chat-id "oc_demo" --target-label "示例研发群" --record-ids "rec_demo_2"
    assert_json_eq "record-sent watermark added" "watermark_added[0]" "rec_demo_2"
    assert_json_eq "record-sent delivery status" "delivery.status" "sent"
    assert_nonempty "record-sent sent_at" "$(json_get delivery.sent_at)"

    cn_ns_life_check
    assert_exit "check-sent exit" 0 "$RUN_EXIT"
    assert_json_eq "check-sent duplicate" "duplicate" "true"
    assert_json_eq "check-sent blocked" "blocked" "true"
    assert_json_eq "check-sent status" "status" "sent"

    cn_ns_ok "profile-after-send" profile-get --project "$CN_PROJECT"
    assert_json_eq "profile notified id" "profile.notified_record_ids[0]" "rec_demo_2"

    cn_ns_ok "status" status
    assert_json_eq "status notified_count" "profiles.$CN_PROJECT.notified_count" "1"
    assert_json_exists "status last_notified_at" "last_notified_at.$CN_PROJECT"

    cn_ns_ok "status-targets" targets
    assert_json_eq "targets first id" "last_targets[0].target_id" "oc_demo"
    assert_json_eq "targets first label" "last_targets[0].target_label" "示例研发群"

    cp "$YANG_CHANGE_NOTIFICATION_HOME/state.json" "$TEST_TMP/state-before-repeat.json"
    cn_ns_life_ok "record-sent-repeat" sent "$_key" --message-id "om_demo_100" --chat-id "oc_demo" --record-ids "rec_demo_2"
    assert_json_eq "record-sent-repeat idempotent" "idempotent" "true"
    if cmp -s "$TEST_TMP/state-before-repeat.json" "$YANG_CHANGE_NOTIFICATION_HOME/state.json"; then _pass_assert; else _fail_assert "repeat sent should not change state.json"; fi

    cn_ns_life_err "record-failed-after-sent" "成功回执" failed "$_key"
    cn_ns_life_err "record-new-key-after-sent" "不要换幂等键" pending "dcn-manual-new-key-0001"
}

test_cn_ns_transitions() {
    cn_ns_base_profile_json _base
    cn_ns_ok "profile" profile-set --project "$CN_PROJECT" --json "$_base"

    _u_hash="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
    cn_ns_ok "key-unknown" key --project "$CN_PROJECT" --content-hash "$_u_hash" --target-type user --target-id ou_demo
    _k_unknown=$(json_get idempotency_key)
    cn_ns_ok "record-unknown" record --project "$CN_PROJECT" --content-hash "$_u_hash" --target-type user --target-id ou_demo --idempotency-key "$_k_unknown" --status unknown
    cn_ns_ok "check-unknown" check-duplicate --project "$CN_PROJECT" --content-hash "$_u_hash" --target-type user --target-id ou_demo
    assert_json_eq "check-unknown status" "status" "unknown"
    cn_ns_err "record-other-key-unknown" "不要换幂等键" record --project "$CN_PROJECT" --content-hash "$_u_hash" --target-type user --target-id ou_demo --idempotency-key "dcn-manual-new-key-0002" --status pending
    cn_ns_ok "record-unknown-sent" record --project "$CN_PROJECT" --content-hash "$_u_hash" --target-type user --target-id ou_demo --idempotency-key "$_k_unknown" --status sent --message-id "om_demo_200" --chat-id "oc_demo_p2p" --record-ids "rec_demo_7"
    assert_json_eq "record-unknown-sent watermark" "watermark_added[0]" "rec_demo_7"
    assert_json_eq "record-unknown-sent status" "delivery.status" "sent"

    _f_hash="dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
    cn_ns_ok "key-failed" key --project "$CN_PROJECT" --content-hash "$_f_hash" --target-type group --target-id oc_demo_failed
    _k_failed=$(json_get idempotency_key)
    cn_ns_ok "record-failed" record --project "$CN_PROJECT" --content-hash "$_f_hash" --target-type group --target-id oc_demo_failed --idempotency-key "$_k_failed" --status failed
    cn_ns_ok "check-failed" check-duplicate --project "$CN_PROJECT" --content-hash "$_f_hash" --target-type group --target-id oc_demo_failed
    assert_json_eq "check-failed duplicate" "duplicate" "false"
    cn_ns_ok "record-failed-retry" record --project "$CN_PROJECT" --content-hash "$_f_hash" --target-type group --target-id oc_demo_failed --idempotency-key "$_k_failed" --status pending --target-label "示例项目群"
    assert_json_eq "record-failed-retry status" "delivery.status" "pending"
    assert_json_eq "record-failed-retry target_label" "delivery.target_label" "示例项目群"

    _np_hash="cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    cn_ns_ok "key-no-profile" key --project "无配置项目" --content-hash "$_np_hash" --target-type group --target-id oc_demo
    _k_np=$(json_get idempotency_key)
    cn_ns_ok "record-no-profile-pending" record --project "无配置项目" --content-hash "$_np_hash" --target-type group --target-id oc_demo --idempotency-key "$_k_np" --status pending
    cn_ns_err "record-no-profile-sent-with-records" "profile" record --project "无配置项目" --content-hash "$_np_hash" --target-type group --target-id oc_demo --idempotency-key "$_k_np" --status sent --message-id "om_demo_1" --record-ids "rec_demo_1"
    cn_ns_ok "check-no-profile" check-duplicate --project "无配置项目" --content-hash "$_np_hash" --target-type group --target-id oc_demo
    assert_json_eq "check-no-profile status pending" "status" "pending"
    assert_json_eq "check-no-profile message empty" "message_id" ""
    cn_ns_ok "record-no-profile-sent-no-records" record --project "无配置项目" --content-hash "$_np_hash" --target-type group --target-id oc_demo --idempotency-key "$_k_np" --status sent --message-id "om_demo_1"
    assert_json_eq "record-no-profile-sent delivery status" "delivery.status" "sent"
}

test_cn_ns_record_validation_and_targets() {
    cn_ns_err "record-key-too-long" "idempotency_key" record --project "P" --content-hash "h" --target-type group --target-id oc --idempotency-key "$(repeat_str k 51)" --status pending
    cn_ns_err "record-bogus-status" "status" record --project "P" --content-hash "h" --target-type group --target-id oc --idempotency-key "k" --status bogus
    cn_ns_err "record-bogus-target-type" "target_type" record --project "P" --content-hash "h" --target-type bogus --target-id oc --idempotency-key "k" --status pending
    cn_ns_err "record-sent-no-message-id" "message_id" record --project "P" --content-hash "h" --target-type group --target-id oc --idempotency-key "k" --status sent

    _i=1
    while [ "$_i" -le 2 ]; do
        _h=$(printf '%064d' "$_i")
        cn_ns_ok "pending-target-$_i" record --project "P" --content-hash "$_h" --target-type group --target-id "oc_pending_$_i" --idempotency-key "pending_key_$_i" --status pending
        _i=$((_i + 1))
    done
    cn_ns_ok "targets-pending" targets
    assert_json_len "targets not from pending" "last_targets" "0"

    _i=1
    while [ "$_i" -le 6 ]; do
        _h=$(printf '%064d' "$_i")
        cn_ns_ok "sent-target-$_i" record --project "P" --content-hash "$_h" --target-type group --target-id "oc_demo_$_i" --idempotency-key "key_$_i" --status sent --message-id "om_$_i" --target-label "群$_i"
        _i=$((_i + 1))
    done
    cn_ns_ok "targets-after-sent" targets
    assert_json_len "targets limit five" "last_targets" "5"
    assert_json_eq "targets newest first" "last_targets[0].target_id" "oc_demo_6"
    assert_json_eq "targets oldest kept fifth" "last_targets[4].target_id" "oc_demo_2"
}

# ---------------------------------------------------------------------------
# deploy_notify_hook
# ---------------------------------------------------------------------------

cn_hook_payload_default_file() {
    cat > "$1" <<'EOF'
{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"bash deploy/deploy.sh"},"tool_response":{"stdout":"部署成功\n0 failures"},"cwd":"D:\\demo","session_id":"sess_1","prompt_id":"prompt_1","tool_use_id":"tool_1"}
EOF
}

cn_hook_start() {
    # cn_hook_start <stdin-file>
    _chs_file=$1
    rm -rf "$YANG_CHANGE_NOTIFICATION_HOOK_STATE"
    RUN_STDIN_FILE=$_chs_file
    run_tool deploy_notify_hook
    assert_exit "hook exit 0" 0 "$RUN_EXIT"
}

cn_assert_hook_reminder() {
    # cn_assert_hook_reminder <label>
    _cahr_label=$1
    assert_json_eq "$_cahr_label hook event" "hookSpecificOutput.hookEventName" "PostToolUse"
    _ctx=$(json_get hookSpecificOutput.additionalContext)
    assert_contains "$_cahr_label context mentions skill" "$_ctx" "yang-change-notification"
    assert_contains "$_cahr_label context mentions deploy script" "$_ctx" "检测到部署脚本"
    assert_contains "$_cahr_label context mentions cwd" "$_ctx" "D:\\demo"
    assert_contains "$_cahr_label context mentions AskUserQuestion" "$_ctx" "AskUserQuestion"
}

cn_assert_hook_silent() {
    # cn_assert_hook_silent <label>
    if [ -n "$RUN_OUT" ]; then
        _fail_assert "$1: expected no hook output, got [$RUN_OUT]"
    else
        _pass_assert
    fi
}

test_cn_hook_reminder_shape() {
    cn_hook_payload_default_file "$TEST_TMP/hook.json"
    cn_hook_start "$TEST_TMP/hook.json"
    cn_assert_hook_reminder "default"
    assert_contains "default context script name" "$(json_get hookSpecificOutput.additionalContext)" "deploy.sh"
}

test_cn_hook_matching_commands() {
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        _expect=${_line%%|*}
        _cmd=${_line#*|}
        cat > "$TEST_TMP/hook-match.json" <<EOF
{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":$_cmd},"tool_response":{"stdout":"部署成功\n0 failures"},"cwd":"D:\\\\demo","session_id":"sess_m","prompt_id":"prompt_m","tool_use_id":"tool_m"}
EOF
        cn_hook_start "$TEST_TMP/hook-match.json"
        if [ "$_expect" = "1" ]; then
            cn_assert_hook_reminder "command $_cmd"
        else
            cn_assert_hook_silent "command $_cmd"
        fi
    done <<'EOF'
1|"pwsh -File deploy/deploy.ps1"
1|"bash deploy/deploy-inventory-prod.sh --env prod"
1|"cd repo && pwsh ./deploy/deploy-blue-green.sh"
1|".\\deploy\\deploy.ps1"
1|"cat log.txt && pwsh deploy/deploy.ps1"
0|"pwsh deploy/deploy.ps1 -WhatIf"
0|"bash deploy/deploy.sh --dry-run"
0|"Get-Content deploy/deploy.ps1"
0|"git show HEAD:deploy/deploy.ps1"
0|"npm run deploy"
0|""
EOF

    cat > "$TEST_TMP/hook-powershell.json" <<'EOF'
{"hook_event_name":"PostToolUse","tool_name":"PowerShell","tool_input":{"command":"pwsh -File deploy/deploy.ps1"},"tool_response":{"stdout":"部署成功\n0 failures"},"cwd":"D:\\demo","session_id":"sess_p","prompt_id":"prompt_p","tool_use_id":"tool_p"}
EOF
    cn_hook_start "$TEST_TMP/hook-powershell.json"
    cn_assert_hook_reminder "PowerShell tool"

    cat > "$TEST_TMP/hook-background.json" <<'EOF'
{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"bash deploy/deploy.sh","run_in_background":true},"tool_response":{"stdout":"部署成功\n0 failures"},"cwd":"D:\\demo","session_id":"sess_b","prompt_id":"prompt_b","tool_use_id":"tool_b"}
EOF
    cn_hook_start "$TEST_TMP/hook-background.json"
    cn_assert_hook_silent "background deploy"

    cat > "$TEST_TMP/hook-read.json" <<'EOF'
{"hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"deploy/deploy.sh"},"tool_response":{"stdout":""},"cwd":"D:\\demo","session_id":"sess_r","prompt_id":"prompt_r","tool_use_id":"tool_r"}
EOF
    cn_hook_start "$TEST_TMP/hook-read.json"
    cn_assert_hook_silent "Read tool"
}

test_cn_hook_failure_markers() {
    while IFS='|' read -r _expect _response; do
        [ -n "$_expect" ] || continue
        cat > "$TEST_TMP/hook-resp.json" <<EOF
{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"bash deploy/deploy.sh"},"tool_response":$_response,"cwd":"D:\\\\demo","session_id":"sess_f","prompt_id":"prompt_f","tool_use_id":"tool_f"}
EOF
        cn_hook_start "$TEST_TMP/hook-resp.json"
        if [ "$_expect" = "1" ]; then
            cn_assert_hook_reminder "response $_response"
        else
            cn_assert_hook_silent "response $_response"
        fi
    done <<'EOF'
1|{"stdout":"0 errors, 0 failures\n部署成功"}
1|{"stdout":"无异常，部署成功"}
0|{"stdout":"ERROR: connection refused"}
0|{"stdout":"部署失败，已回滚"}
0|{"stdout":"rollback completed"}
0|{"stdout":"ok","interrupted":true}
0|{"stdout":"ok","exit_code":1}
1|{"stdout":"ok","exit_code":0}
1|{"stdout":"error checked: no failures"}
EOF
}

test_cn_hook_dedupe() {
    cn_hook_payload_default_file "$TEST_TMP/hook-base.json"

    # First reminder
    cn_hook_start "$TEST_TMP/hook-base.json"
    cn_assert_hook_reminder "dedupe first"

    # Same session/prompt/tool second run (without clearing marker dir)
    RUN_STDIN_FILE="$TEST_TMP/hook-base.json"
    run_tool deploy_notify_hook
    assert_exit "dedupe second exit" 0 "$RUN_EXIT"
    cn_assert_hook_silent "dedupe second"

    # Same session/prompt, different tool_use_id -> still silent
    sed 's/"tool_use_id":"tool_1"/"tool_use_id":"tool_2"/' "$TEST_TMP/hook-base.json" > "$TEST_TMP/hook-tool2.json"
    RUN_STDIN_FILE="$TEST_TMP/hook-tool2.json"
    run_tool deploy_notify_hook
    assert_exit "dedupe tool2 exit" 0 "$RUN_EXIT"
    cn_assert_hook_silent "dedupe same prompt another tool"

    # New prompt -> reminder
    sed 's/"prompt_id":"prompt_1"/"prompt_id":"prompt_2"/; s/"tool_use_id":"tool_1"/"tool_use_id":"tool_3"/' "$TEST_TMP/hook-base.json" > "$TEST_TMP/hook-prompt2.json"
    RUN_STDIN_FILE="$TEST_TMP/hook-prompt2.json"
    run_tool deploy_notify_hook
    assert_exit "dedupe new prompt exit" 0 "$RUN_EXIT"
    cn_assert_hook_reminder "dedupe new prompt"

    # New session, same prompt -> reminder
    sed 's/"session_id":"sess_1"/"session_id":"sess_2"/; s/"tool_use_id":"tool_1"/"tool_use_id":"tool_4"/' "$TEST_TMP/hook-base.json" > "$TEST_TMP/hook-sess2.json"
    RUN_STDIN_FILE="$TEST_TMP/hook-sess2.json"
    run_tool deploy_notify_hook
    assert_exit "dedupe new session exit" 0 "$RUN_EXIT"
    cn_assert_hook_reminder "dedupe new session"

    # Missing prompt_id -> dedupe by session
    sed 's/"prompt_id":"prompt_1",//; s/"session_id":"sess_1"/"session_id":"sess_3"/; s/"tool_use_id":"tool_1"/"tool_use_id":"tool_5"/' "$TEST_TMP/hook-base.json" > "$TEST_TMP/hook-noprompt.json"
    RUN_STDIN_FILE="$TEST_TMP/hook-noprompt.json"
    run_tool deploy_notify_hook
    assert_exit "dedupe no prompt first exit" 0 "$RUN_EXIT"
    cn_assert_hook_reminder "dedupe no prompt first"
    sed 's/"tool_use_id":"tool_5"/"tool_use_id":"tool_6"/' "$TEST_TMP/hook-noprompt.json" > "$TEST_TMP/hook-noprompt2.json"
    RUN_STDIN_FILE="$TEST_TMP/hook-noprompt2.json"
    run_tool deploy_notify_hook
    assert_exit "dedupe no prompt second exit" 0 "$RUN_EXIT"
    cn_assert_hook_silent "dedupe no prompt second"
}

test_cn_hook_malformed_and_dispatcher() {
    printf '%s' 'not json at all' > "$TEST_TMP/hook-bad.json"
    rm -rf "$YANG_CHANGE_NOTIFICATION_HOOK_STATE"
    RUN_STDIN_FILE="$TEST_TMP/hook-bad.json"
    run_tool deploy_notify_hook
    assert_exit "malformed hook exit" 0 "$RUN_EXIT"
    cn_assert_hook_silent "malformed hook"

    printf '%s' '{}' > "$TEST_TMP/hook-empty.json"
    RUN_STDIN_FILE="$TEST_TMP/hook-empty.json"
    run_tool deploy_notify_hook
    assert_exit "empty object hook exit" 0 "$RUN_EXIT"
    cn_assert_hook_silent "empty object hook"

    cat > "$TEST_TMP/hook-stop.json" <<'EOF'
{"hook_event_name":"Stop","tool_name":"Bash","tool_input":{"command":"bash deploy/deploy.sh"},"tool_response":{"stdout":"部署成功"},"session_id":"sess_s","prompt_id":"prompt_s","tool_use_id":"tool_s"}
EOF
    RUN_STDIN_FILE="$TEST_TMP/hook-stop.json"
    run_tool deploy_notify_hook
    assert_exit "stop event hook exit" 0 "$RUN_EXIT"
    cn_assert_hook_silent "stop event hook"

    cat > "$TEST_TMP/hook-for-dispatcher.json" <<'EOF'
{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"bash deploy/deploy.sh"},"tool_response":{"stdout":"部署成功\n0 failures"},"cwd":"D:\\demo","session_id":"sess_d","prompt_id":"prompt_d","tool_use_id":"tool_d"}
EOF
    rm -rf "$YANG_CHANGE_NOTIFICATION_HOOK_STATE"
    RUN_STDIN_FILE="$TEST_TMP/hook-for-dispatcher.json"
    run_tool_base_variant dispatcher "$CN_SCRIPTS/deploy_notify_hook"
    assert_exit "dispatcher hook exit" 0 "$RUN_EXIT"
    cn_assert_hook_reminder "dispatcher"
}

# ---------------------------------------------------------------------------
# repository integration
# ---------------------------------------------------------------------------

test_cn_integration_hooks_json() {
    _hooks="$YANG_TEST_REPO/hooks/hooks.json"
    assert_json_len "hooks PostToolUse handlers" "hooks.PostToolUse" "1" "$_hooks"
    assert_json_eq "hooks matcher" "hooks.PostToolUse[0].matcher" "Bash|PowerShell" "$_hooks"
    assert_json_len "hooks handler count" "hooks.PostToolUse[0].hooks" "1" "$_hooks"
    assert_json_eq "hooks handler type" "hooks.PostToolUse[0].hooks[0].type" "command" "$_hooks"
    assert_json_eq "hooks timeout" "hooks.PostToolUse[0].hooks[0].timeout" "15" "$_hooks"
    _cmd=$(json_get "hooks.PostToolUse[0].hooks[0].command" "$_hooks")
    assert_contains "hooks command plugin root" "$_cmd" '${CLAUDE_PLUGIN_ROOT}'
    assert_contains "hooks command dispatcher path" "$_cmd" 'skills/yang-change-notification/scripts/deploy_notify_hook.sh'
    assert_file "hook dispatcher exists" "$CN_SCRIPTS/deploy_notify_hook.sh"
}

test_cn_integration_evals_and_trigger_queries() {
    _evals="$CN_SKILL/evals/evals.json"
    assert_json_eq "evals skill_name" "skill_name" "yang-change-notification" "$_evals"
    assert_json_len "evals count" "evals" "13" "$_evals"
    _i=0
    while [ "$_i" -lt 13 ]; do
        assert_json_eq "eval $_i id" "evals[$_i].id" "$_i" "$_evals"
        assert_nonempty "eval $_i prompt" "$(json_get "evals[$_i].prompt" "$_evals")"
        assert_nonempty "eval $_i expected_output" "$(json_get "evals[$_i].expected_output" "$_evals")"
        assert_json_exists "eval $_i assertions" "evals[$_i].assertions" "$_evals"
        assert_json_all_nonempty "eval $_i assertions nonempty" "evals[$_i].assertions" "$_evals"
        _i=$((_i + 1))
    done

    _triggers="$CN_SKILL/evals/trigger_queries.json"
    assert_json_eq "trigger skill" "skill" "yang-change-notification" "$_triggers"
    assert_json_len "trigger queries count" "queries" "12" "$_triggers"
    _true=0
    _false=0
    _i=0
    while [ "$_i" -lt 12 ]; do
        _st=$(json_get "queries[$_i].should_trigger" "$_triggers")
        if [ "$_st" = "true" ]; then
            _true=$((_true + 1))
        elif [ "$_st" = "false" ]; then
            _false=$((_false + 1))
        else
            _fail_assert "query $_i should_trigger should be boolean, got [$_st]"
        fi
        assert_nonempty "query $_i text" "$(json_get "queries[$_i].query" "$_triggers")"
        assert_nonempty "query $_i note" "$(json_get "queries[$_i].note" "$_triggers")"
        _lang=$(json_get "queries[$_i].language" "$_triggers")
        assert_match "query $_i language" '^(zh|en)$' "$_lang"
        _i=$((_i + 1))
    done
    assert_eq "trigger true count" "6" "$_true"
    assert_eq "trigger false count" "6" "$_false"

    assert_contains "README mentions skill" "$(cn_file_text "$YANG_TEST_REPO/README.md")" "yang-change-notification"
    _changelog=$(cn_file_text "$YANG_TEST_REPO/CHANGELOG.md")
    assert_contains "CHANGELOG 1.4.0" "$_changelog" "## [1.4.0]"
    assert_contains "CHANGELOG mentions skill" "$_changelog" "yang-change-notification"
}

begin_suite change_notification
run_test "template structure" test_cn_template_structure
run_test "render valid card" test_cn_render_valid_card
run_test "render empty sides" test_cn_render_empty_sides
run_test "render source names" test_cn_render_source_names
run_test "render system_url" test_cn_render_system_url
run_test "render group/private sources" test_cn_render_group_private_sources
run_test "render sanitize" test_cn_render_sanitize
run_test "render record links" test_cn_render_record_links
run_test "render record_url validation" test_cn_render_record_url_validation
run_test "render template validation" test_cn_render_template_validation
run_test "render template placeholders" test_cn_render_template_placeholders
run_test "render overflow/truncation" test_cn_render_overflow_and_truncation
run_test "render secret scan" test_cn_render_secret_scan
run_test "render payload validation" test_cn_render_payload_validation
run_test "render CLI" test_cn_render_cli
run_test "notify_state profile" test_cn_ns_profile
run_test "notify_state pending/baseline" test_cn_ns_pending_and_baseline
run_test "notify_state system_url" test_cn_ns_system_url
run_test "notify_state record_url" test_cn_ns_record_url
run_test "notify_state key stability" test_cn_ns_key_stability
run_test "notify_state lifecycle" test_cn_ns_lifecycle
run_test "notify_state record validation/last_targets" test_cn_ns_record_validation_and_targets
run_test "hook reminder shape" test_cn_hook_reminder_shape
run_test "hook matching commands" test_cn_hook_matching_commands
run_test "hook failure markers" test_cn_hook_failure_markers
run_test "hook dedupe" test_cn_hook_dedupe
run_test "hook malformed/dispatcher" test_cn_hook_malformed_and_dispatcher
run_test "integration hooks.json" test_cn_integration_hooks_json
run_test "integration evals/trigger fixtures/docs" test_cn_integration_evals_and_trigger_queries
end_suite
