#!/usr/bin/env bash
# Native tests for skills/yang-card-message: templates, render_card, card_state
# and repository integration. No real Feishu calls or real state directories.

CM_SKILL="$YANG_TEST_REPO/skills/yang-card-message"
CM_ASSETS="$CM_SKILL/assets"
CM_SCRIPT="$CM_SKILL/scripts"

cm_text() {
    tr -d '\r' < "$1"
}

cm_write_full_confirm() {
    cat > "$1" <<'JSON'
{
  "kind": "confirm",
  "scope": "user",
  "title": "库存分类账公司归属修复确认",
  "subtitle": "2026-12-30 · 示例系统",
  "intro": "只读计划已生成，未改任何数据。请确认以下 3 项：",
  "items": [
    "店铺 A 归属公司 1，是否确认？",
    "店铺 B 归属公司 2，是否确认？",
    "存在 2 条无公司档案的阻断记录，是否按原规则跳过？"
  ],
  "footnote": "请按编号逐条回复。"
}
JSON
}

cm_render_ok() {
    # cm_render_ok <label> <input> <output> [extra args...]
    _crl_label=$1
    _crl_in=$2
    _crl_out=$3
    shift 3
    rm -f "$_crl_out"
    run_tool card_render --input "$_crl_in" --output "$_crl_out" "$@"
    assert_exit "render $_crl_label exit" 0 "$RUN_EXIT"
    assert_file "render $_crl_label card file" "$_crl_out"
}

cm_expect_render_error() {
    # cm_expect_render_error <label> <input> <expected stderr substring> [extra args...]
    _cer_label=$1
    _cer_in=$2
    _cer_want=$3
    shift 3
    _cer_out="$TEST_TMP/error-$_cer_label.json"
    rm -f "$_cer_out"
    run_tool card_render --input "$_cer_in" --output "$_cer_out" "$@"
    assert_exit "render error $_cer_label exit" 2 "$RUN_EXIT"
    assert_contains "render error $_cer_label stderr prefix" "$RUN_ERR" "render_card:"
    assert_contains "render error $_cer_label stderr detail" "$RUN_ERR" "$_cer_want"
    assert_not_file "render error $_cer_label no card" "$_cer_out"
}

# ---------------------------------------------------------------------------
# templates
# ---------------------------------------------------------------------------

test_cm_template_structure() {
    _kind=confirm
    while [ -n "$_kind" ]; do
        _tpl="$CM_ASSETS/$_kind-card.json"
        assert_file "template $_kind exists" "$_tpl"
        assert_json_eq "template $_kind schema" "schema" "2.0" "$_tpl"
        assert_json_eq "template $_kind title" "header.title.content" "【AI 代发】{{title}}" "$_tpl"
        assert_json_eq "template $_kind subtitle" "header.subtitle.content" "{{subtitle}}" "$_tpl"
        assert_json_eq "template $_kind summary" "config.summary.content" "【AI 代发】{{title}}" "$_tpl"
        case "$_kind" in
            confirm) _want_color=orange ;;
            reply) _want_color=blue ;;
            progress) _want_color=green ;;
            ack) _want_color=wathet ;;
        esac
        assert_json_eq "template $_kind color" "header.template" "$_want_color" "$_tpl"
        _t=$(cm_text "$_tpl")
        assert_contains "template $_kind sender note" "$_t" "非本人手动发送"
        assert_contains "template $_kind no lark_md" "$_t" "plain_text"
        assert_not_contains "template $_kind no lark_md tag" "$_t" '"lark_md"'
        for _p in title subtitle intro footnote item_1 item_2 item_3 item_4 item_5 item_6 item_7 item_8 item_9 item_10; do
            assert_contains "template $_kind placeholder $_p" "$_t" "{{$_p}}"
        done
        assert_json_len "template $_kind elements len" "body.elements" "15" "$_tpl"
        case "$_kind" in
            confirm) _kind=reply ;;
            reply) _kind=progress ;;
            progress) _kind=ack ;;
            *) _kind= ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# render_card happy paths
# ---------------------------------------------------------------------------

test_cm_render_confirm_and_kinds() {
    _in="$TEST_TMP/confirm.json"
    _out="$TEST_TMP/confirm-card.json"
    cm_write_full_confirm "$_in"
    cm_render_ok "confirm" "$_in" "$_out"
    assert_json_eq "summary ok" "ok" "true" "$RUN_OUT_FILE"
    assert_json_eq "summary kind" "kind" "confirm" "$RUN_OUT_FILE"
    assert_json_eq "summary scope" "scope" "user" "$RUN_OUT_FILE"
    assert_json_eq "summary items" "items_count" "3" "$RUN_OUT_FILE"
    assert_json_eq "summary elements" "elements" "8" "$RUN_OUT_FILE"
    assert_match "summary content_hash hex" '^[0-9a-f]{64}$' "$(json_get content_hash "$RUN_OUT_FILE")"
    assert_contains "summary output path" "$(json_get output "$RUN_OUT_FILE")" "confirm-card.json"
    assert_json_eq "card schema" "schema" "2.0" "$_out"
    assert_json_eq "card title" "header.title.content" "【AI 代发】库存分类账公司归属修复确认" "$_out"
    assert_json_eq "card subtitle" "header.subtitle.content" "2026-12-30 · 示例系统" "$_out"
    assert_json_eq "card color" "header.template" "orange" "$_out"
    assert_json_eq "card intro" "body.elements[0].text.content" "只读计划已生成，未改任何数据。请确认以下 3 项：" "$_out"
    assert_json_eq "card items heading" "body.elements[1].text.content" "待确认项" "$_out"
    assert_json_eq "card item 1" "body.elements[2].text.content" "1. 店铺 A 归属公司 1，是否确认？" "$_out"
    assert_json_eq "card item 3" "body.elements[4].text.content" "3. 存在 2 条无公司档案的阻断记录，是否按原规则跳过？" "$_out"
    assert_json_eq "card footnote" "body.elements[5].text.content" "请按编号逐条回复。" "$_out"
    assert_json_eq "card sender note" "body.elements[7].text.content" "本消息由 AI 助手（Claude）通过工具自动代发，非本人手动发送。" "$_out"
    _card_text=$(cm_text "$_out")
    assert_not_contains "no leftover placeholder" "$_card_text" "{{"
    assert_not_contains "no hidden item_4" "$_card_text" "item_4"
    assert_not_contains "no lark_md" "$_card_text" "lark_md"

    # deterministic hash and identical card across runs
    _out2="$TEST_TMP/confirm-card-2.json"
    cm_render_ok "confirm again" "$_in" "$_out2"
    _h1=$(json_get content_hash "$RUN_OUT_FILE")
    _h2=$_h1
    cmp -s "$_out" "$_out2" || _fail_assert "repeated render should be byte identical"
    assert_match "hash stable" '^[0-9a-f]{64}$' "$_h2"

    # reply template
    cat > "$TEST_TMP/reply.json" <<'JSON'
{"kind":"reply","scope":"group","title":"关于结账顺序的答复","intro":"你问的顺序问题答复如下：","items":["先结账后审核","跨期需重跑"],"footnote":"如有疑问直接回复"}
JSON
    cm_render_ok "reply" "$TEST_TMP/reply.json" "$TEST_TMP/reply-card.json"
    assert_json_eq "reply color" "header.template" "blue" "$TEST_TMP/reply-card.json"
    assert_json_eq "reply heading" "body.elements[1].text.content" "答复要点" "$TEST_TMP/reply-card.json"
    assert_json_eq "reply item 2" "body.elements[3].text.content" "2. 跨期需重跑" "$TEST_TMP/reply-card.json"

    # progress template
    cat > "$TEST_TMP/progress.json" <<'JSON'
{"kind":"progress","scope":"user","title":"已修复并补推","items":["修正店铺编号映射","已按期间补推 8 月数据"]}
JSON
    cm_render_ok "progress" "$TEST_TMP/progress.json" "$TEST_TMP/progress-card.json"
    assert_json_eq "progress color" "header.template" "green" "$TEST_TMP/progress-card.json"
    assert_json_eq "progress heading" "body.elements[0].text.content" "进展与结果" "$TEST_TMP/progress-card.json"
    assert_json_eq "progress subtitle default" "header.subtitle.content" "AI 助手（Claude）代发" "$TEST_TMP/progress-card.json"

    # ack template (intro only, no items, no footnote)
    cat > "$TEST_TMP/ack.json" <<'JSON'
{"kind":"ack","scope":"user","title":"收到","intro":"已收到，稍后处理。"}
JSON
    cm_render_ok "ack" "$TEST_TMP/ack.json" "$TEST_TMP/ack-card.json"
    assert_json_eq "ack color" "header.template" "wathet" "$TEST_TMP/ack-card.json"
    assert_json_len "ack elements" "body.elements" "3" "$TEST_TMP/ack-card.json"
    assert_json_eq "ack intro" "body.elements[0].text.content" "已收到，稍后处理。" "$TEST_TMP/ack-card.json"
    assert_json_eq "ack sender note" "body.elements[2].element_id" "sender_note" "$TEST_TMP/ack-card.json"
    _ack_text=$(cm_text "$TEST_TMP/ack-card.json")
    assert_not_contains "ack no heading" "$_ack_text" "items_heading"
    assert_not_contains "ack no item slot" "$_ack_text" "item_1"
    assert_not_contains "ack no footnote" "$_ack_text" '"footnote"'

    # confirm with items only: hides intro, footnote, unused slots
    cat > "$TEST_TMP/items-only.json" <<'JSON'
{"kind":"confirm","scope":"group","title":"确认两件事","items":["第一件事","第二件事"]}
JSON
    cm_render_ok "items-only" "$TEST_TMP/items-only.json" "$TEST_TMP/items-only-card.json"
    _io_text=$(cm_text "$TEST_TMP/items-only-card.json")
    assert_not_contains "items-only no intro" "$_io_text" '"intro"'
    assert_not_contains "items-only no footnote" "$_io_text" '"footnote"'
    assert_not_contains "items-only no item_3" "$_io_text" "item_3"
    assert_json_eq "items-only item 2" "body.elements[2].text.content" "2. 第二件事" "$TEST_TMP/items-only-card.json"
}

test_cm_render_stdout_and_cli() {
    _in="$TEST_TMP/cli-confirm.json"
    cm_write_full_confirm "$_in"

    # stdout output (no --output): valid pretty card on stdout
    run_tool card_render --input "$_in"
    assert_exit "stdout render exit" 0 "$RUN_EXIT"
    assert_json_eq "stdout card schema" "schema" "2.0" "$RUN_OUT_FILE"
    assert_json_eq "stdout card title" "header.title.content" "【AI 代发】库存分类账公司归属修复确认" "$RUN_OUT_FILE"

    # stdin input
    RUN_STDIN_FILE="$_in"
    run_tool card_render --input=- --output "$TEST_TMP/stdin-card.json"
    assert_exit "stdin render exit" 0 "$RUN_EXIT"
    assert_file "stdin card file" "$TEST_TMP/stdin-card.json"

    # nested output directory is created
    run_tool card_render --input "$_in" --output "$TEST_TMP/nested/deep/card.json"
    assert_exit "nested output exit" 0 "$RUN_EXIT"
    assert_file "nested card file" "$TEST_TMP/nested/deep/card.json"

    # help
    run_tool card_render --help
    assert_exit "help exit" 0 "$RUN_EXIT"
    assert_contains "help usage" "$RUN_OUT" "usage: render_card"

    # unknown flag
    run_tool card_render --bogus x
    assert_exit "unknown flag exit" 2 "$RUN_EXIT"
    assert_contains "unknown flag stderr" "$RUN_ERR" "render_card: 未知参数"

    # missing --input
    run_tool card_render --output "$TEST_TMP/never.json"
    assert_exit "missing input arg exit" 2 "$RUN_EXIT"
    assert_contains "missing input arg stderr" "$RUN_ERR" "缺少必填参数 --input"

    # missing input file
    run_tool card_render --input "$TEST_TMP/does-not-exist.json" --output "$TEST_TMP/missing-out.json"
    assert_exit "missing input file exit" 2 "$RUN_EXIT"
    assert_contains "missing input file stderr" "$RUN_ERR" "render_card: 无法读取输入"
    assert_not_file "missing input file no output" "$TEST_TMP/missing-out.json"

    # directory as input
    run_tool card_render --input "$TEST_TMP" --output "$TEST_TMP/dir-out.json"
    assert_exit "directory input exit" 2 "$RUN_EXIT"
    assert_not_file "directory input no output" "$TEST_TMP/dir-out.json"

    # missing template
    run_tool card_render --input "$_in" --template "$TEST_TMP/no-template.json" --output "$TEST_TMP/tpl-miss.json"
    assert_exit "missing template exit" 2 "$RUN_EXIT"
    assert_contains "missing template stderr" "$RUN_ERR" "render_card: 无法读取模板"
    assert_not_file "missing template no output" "$TEST_TMP/tpl-miss.json"

    # custom template override
    cp "$CM_ASSETS/confirm-card.json" "$TEST_TMP/custom-template.json"
    run_tool card_render --input "$_in" --template "$TEST_TMP/custom-template.json" --output "$TEST_TMP/custom-out.json"
    assert_exit "custom template exit" 0 "$RUN_EXIT"
    assert_file "custom template output" "$TEST_TMP/custom-out.json"

    # invalid JSON on stdin
    RUN_STDIN='{bad'
    run_tool card_render --input=- --output "$TEST_TMP/bad-stdin.json"
    assert_exit "bad stdin exit" 2 "$RUN_EXIT"
    assert_contains "bad stdin stderr" "$RUN_ERR" "render_card: 无法读取输入"
    assert_not_file "bad stdin no output" "$TEST_TMP/bad-stdin.json"
}

# ---------------------------------------------------------------------------
# payload validation errors
# ---------------------------------------------------------------------------

test_cm_render_payload_validation() {
    _dir="$TEST_TMP/cases"
    mkdir -p "$_dir"
    cat > "$_dir/unknown.json" <<'JSON'
{"kind":"ack","scope":"user","title":"t","intro":"x","extra":1}
JSON
    cm_expect_render_error "unknown-field" "$_dir/unknown.json" "未知字段"

    cat > "$_dir/no-kind.json" <<'JSON'
{"scope":"user","title":"t","intro":"x"}
JSON
    cm_expect_render_error "missing-kind" "$_dir/no-kind.json" "kind 必须是"

    cat > "$_dir/bad-kind.json" <<'JSON'
{"kind":"notice","scope":"user","title":"t","intro":"x"}
JSON
    cm_expect_render_error "bad-kind" "$_dir/bad-kind.json" "kind 必须是"

    cat > "$_dir/bad-scope.json" <<'JSON'
{"kind":"ack","scope":"dm","title":"t","intro":"x"}
JSON
    cm_expect_render_error "bad-scope" "$_dir/bad-scope.json" "scope 必须是"

    cat > "$_dir/no-title.json" <<'JSON'
{"kind":"ack","scope":"user","intro":"x"}
JSON
    cm_expect_render_error "missing-title" "$_dir/no-title.json" "title 必须是字符串"

    cat > "$_dir/empty-title.json" <<'JSON'
{"kind":"ack","scope":"user","title":"   ","intro":"x"}
JSON
    cm_expect_render_error "empty-title" "$_dir/empty-title.json" "title 不能为空"

    _t61=$(repeat_str "a" 61)
    printf '{"kind":"ack","scope":"user","title":"%s","intro":"x"}\n' "$_t61" > "$_dir/long-title.json"
    cm_expect_render_error "long-title" "$_dir/long-title.json" "title 超过 60 字符上限"

    _s81=$(repeat_str "b" 81)
    printf '{"kind":"ack","scope":"user","title":"t","subtitle":"%s","intro":"x"}\n' "$_s81" > "$_dir/long-subtitle.json"
    cm_expect_render_error "long-subtitle" "$_dir/long-subtitle.json" "subtitle 超过 80 字符上限"

    _i501=$(repeat_str "c" 501)
    printf '{"kind":"ack","scope":"user","title":"t","intro":"%s"}\n' "$_i501" > "$_dir/long-intro.json"
    cm_expect_render_error "long-intro" "$_dir/long-intro.json" "intro 超过 500 字符上限"

    _f201=$(repeat_str "d" 201)
    printf '{"kind":"reply","scope":"user","title":"t","items":["a"],"footnote":"%s"}\n' "$_f201" > "$_dir/long-footnote.json"
    cm_expect_render_error "long-footnote" "$_dir/long-footnote.json" "footnote 超过 200 字符上限"

    cat > "$_dir/empty-content.json" <<'JSON'
{"kind":"confirm","scope":"user","title":"只想确认"}
JSON
    cm_expect_render_error "empty-content" "$_dir/empty-content.json" "intro 与 items 不能同时为空"

    cat > "$_dir/ack-no-intro.json" <<'JSON'
{"kind":"ack","scope":"user","title":"收到","items":["只有条目"]}
JSON
    cm_expect_render_error "ack-no-intro" "$_dir/ack-no-intro.json" "ack 必须有非空 intro"

    cat > "$_dir/items-not-array.json" <<'JSON'
{"kind":"confirm","scope":"user","title":"t","items":"不是数组"}
JSON
    cm_expect_render_error "items-not-array" "$_dir/items-not-array.json" "items 必须是数组"

    _items=$(printf '"%s",' 1 2 3 4 5 6 7 8 9 10 11)
    printf '{"kind":"confirm","scope":"user","title":"t","items":[%s]}\n' "${_items%,}" > "$_dir/items-11.json"
    cm_expect_render_error "items-11" "$_dir/items-11.json" "items 最多 10 条"

    cat > "$_dir/item-non-string.json" <<'JSON'
{"kind":"confirm","scope":"user","title":"t","items":["正常",123]}
JSON
    cm_expect_render_error "item-non-string" "$_dir/item-non-string.json" "items[2] 必须是字符串"

    cat > "$_dir/item-empty.json" <<'JSON'
{"kind":"confirm","scope":"user","title":"t","items":["   "]}
JSON
    cm_expect_render_error "item-empty" "$_dir/item-empty.json" "items[1] 不能为空"

    _x201=$(repeat_str "x" 201)
    printf '{"kind":"confirm","scope":"user","title":"t","items":["%s"]}\n' "$_x201" > "$_dir/item-long.json"
    cm_expect_render_error "item-long" "$_dir/item-long.json" "items[1] 超过 200 字符上限"

    printf '{not json\n' > "$_dir/malformed.json"
    cm_expect_render_error "malformed-json" "$_dir/malformed.json" "无法读取输入"
}

test_cm_render_secret_scan() {
    _dir="$TEST_TMP/secrets"
    mkdir -p "$_dir"
    cat > "$_dir/aws.json" <<'JSON'
{"kind":"reply","scope":"user","title":"配置说明","intro":"访问密钥是 AKIAABCDEFGHIJKLMNOP 请查收"}
JSON
    cm_expect_render_error "secret-aws" "$_dir/aws.json" "疑似敏感凭据"

    cat > "$_dir/gh.json" <<'JSON'
{"kind":"reply","scope":"user","title":"令牌","items":["ghp_ABCDEFGHIJKLMNOPQRSTUVWX"]}
JSON
    cm_expect_render_error "secret-gh" "$_dir/gh.json" "疑似敏感凭据"

    cat > "$_dir/pkey.json" <<'JSON'
{"kind":"reply","scope":"user","title":"-----BEGIN RSA PRIVATE KEY-----","intro":"x"}
JSON
    cm_expect_render_error "secret-pkey" "$_dir/pkey.json" "疑似敏感凭据"

    cat > "$_dir/clean.json" <<'JSON'
{"kind":"reply","scope":"user","title":"登录提示","intro":"token 已过期，请重新登录。"}
JSON
    cm_render_ok "clean-token-word" "$_dir/clean.json" "$TEST_TMP/clean-card.json"
}

test_cm_render_sanitize_and_template_guards() {
    cat > "$TEST_TMP/sanitize.json" <<'JSON'
{"kind":"reply","scope":"group","title":"测试  <at id=all> 标题","intro":"多余   空格   <at user_id=\"all\">all</at> 结束","items":["第一点 <at/> 内容"]}
JSON
    cm_render_ok "sanitize" "$TEST_TMP/sanitize.json" "$TEST_TMP/sanitize-card.json"
    _st=$(cm_text "$TEST_TMP/sanitize-card.json")
    assert_contains "at mention neutralized" "$_st" "< at"
    assert_not_contains "raw at tag absent" "$_st" "<at"
    assert_contains "spaces collapsed" "$_st" "多余 空格"
    assert_not_contains "double space absent" "$_st" "多余  空格"

    # double braces in dynamic text are rejected
    cat > "$TEST_TMP/braces.json" <<'JSON'
{"kind":"reply","scope":"user","title":"占位符测试","items":["请看 {{item_1}} 这里"]}
JSON
    cm_expect_render_error "braces" "$TEST_TMP/braces.json" "双花括号"

    # template without 【AI 代发】 prefix is rejected
    LC_ALL=C sed 's/【AI 代发】//g' "$CM_ASSETS/confirm-card.json" > "$TEST_TMP/tpl-noprefix.json"
    cat > "$TEST_TMP/basic.json" <<'JSON'
{"kind":"confirm","scope":"user","title":"标题","items":["条目"]}
JSON
    cm_expect_render_error "no-ai-prefix" "$TEST_TMP/basic.json" "必须以 【AI 代发】 开头" --template "$TEST_TMP/tpl-noprefix.json"

    # template without the fixed sender note is rejected
    LC_ALL=C sed 's/本消息由 AI 助手（Claude）通过工具自动代发，非本人手动发送。/请查收。/' "$CM_ASSETS/confirm-card.json" > "$TEST_TMP/tpl-nonote.json"
    cm_expect_render_error "no-sender-note" "$TEST_TMP/basic.json" "非本人手动发送" --template "$TEST_TMP/tpl-nonote.json"

    # template missing a required placeholder
    LC_ALL=C sed 's/{{item_10}}/固定文本/' "$CM_ASSETS/confirm-card.json" > "$TEST_TMP/tpl-missing-item10.json"
    cm_expect_render_error "missing-placeholder" "$TEST_TMP/basic.json" "模板缺少占位符: item_10" --template "$TEST_TMP/tpl-missing-item10.json"

    # template with unknown placeholder
    LC_ALL=C sed 's/{{footnote}}/{{unknown_x}}/' "$CM_ASSETS/confirm-card.json" > "$TEST_TMP/tpl-unknown.json"
    cm_expect_render_error "unknown-placeholder" "$TEST_TMP/basic.json" "模板包含未知占位符: unknown_x" --template "$TEST_TMP/tpl-unknown.json"

    # template using lark_md is rejected
    LC_ALL=C sed 's/"tag": "plain_text"/"tag": "lark_md"/g' "$CM_ASSETS/confirm-card.json" > "$TEST_TMP/tpl-larkmd.json"
    cm_expect_render_error "lark-md-tag" "$TEST_TMP/basic.json" "不得使用 lark_md" --template "$TEST_TMP/tpl-larkmd.json"
}

# ---------------------------------------------------------------------------
# card_state
# ---------------------------------------------------------------------------

test_cm_state_key_and_records() {
    YANG_CARD_MESSAGE_HOME="$TEST_TMP/card-state"
    export YANG_CARD_MESSAGE_HOME
    rm -rf "$YANG_CARD_MESSAGE_HOME"
    _hash=fd3ba260977c873c0b47aca13f3598ff08c05abf87238d03ee3566cd80ca7ffa

    run_tool card_state key --kind confirm --content-hash "$_hash" --target-type user --target-id ou_demo_1
    assert_exit "key exit" 0 "$RUN_EXIT"
    _k1=$(json_get key "$RUN_OUT_FILE")
    assert_match "key format" '^cm-[0-9a-f]{20}$' "$_k1"

    run_tool card_state key --kind confirm --content-hash "$_hash" --target-type user --target-id ou_demo_1
    assert_eq "key deterministic" "$_k1" "$(json_get key "$RUN_OUT_FILE")"

    run_tool card_state key --kind confirm --content-hash "$_hash" --target-type user --target-id ou_demo_2
    assert_ne "key depends on target" "$_k1" "$(json_get key "$RUN_OUT_FILE")"

    run_tool card_state key --kind reply --content-hash "$_hash" --target-type user --target-id ou_demo_1
    assert_ne "key depends on kind" "$_k1" "$(json_get key "$RUN_OUT_FILE")"

    run_tool card_state key --kind confirm --content-hash "0000000000000000000000000000000000000000000000000000000000000000" --target-type group --target-id oc_demo_1
    assert_exit "key group exit" 0 "$RUN_EXIT"
    assert_ne "key depends on hash/target" "$_k1" "$(json_get key "$RUN_OUT_FILE")"

    # invalid key inputs
    run_tool card_state key --kind notice --content-hash "$_hash" --target-type user --target-id ou_demo_1
    assert_exit "bad kind exit" 2 "$RUN_EXIT"
    assert_contains "bad kind stderr" "$RUN_ERR" "card_state: kind 必须是"
    run_tool card_state key --kind confirm --content-hash badhash --target-type user --target-id ou_demo_1
    assert_exit "bad hash exit" 2 "$RUN_EXIT"
    assert_contains "bad hash stderr" "$RUN_ERR" "content-hash"
    run_tool card_state key --kind confirm --content-hash "$_hash" --target-type dm --target-id ou_demo_1
    assert_exit "bad target type exit" 2 "$RUN_EXIT"
    run_tool card_state key --kind confirm --content-hash "$_hash" --target-type user --target-id ""
    assert_exit "empty target id exit" 2 "$RUN_EXIT"
    run_tool card_state bogus
    assert_exit "unknown command exit" 2 "$RUN_EXIT"
    assert_contains "unknown command stderr" "$RUN_ERR" "card_state: 未知命令"

    # no records yet
    run_tool card_state check-duplicate --key "$_k1"
    assert_exit "check empty exit" 0 "$RUN_EXIT"
    assert_json_eq "check empty exists" "exists" "false" "$RUN_OUT_FILE"

    # record pending
    run_tool card_state record --key "$_k1" --kind confirm --status pending --target-type user --target-id ou_demo_1 --content-hash "$_hash" --target-label "示例同事"
    assert_exit "record pending exit" 0 "$RUN_EXIT"
    assert_json_eq "record pending status" "status" "pending" "$RUN_OUT_FILE"
    run_tool card_state check-duplicate --key "$_k1"
    assert_json_eq "check pending exists" "exists" "true" "$RUN_OUT_FILE"
    assert_json_eq "check pending status" "status" "pending" "$RUN_OUT_FILE"
    assert_json_eq "check pending kind" "kind" "confirm" "$RUN_OUT_FILE"
    assert_json_eq "check pending target" "target_id" "ou_demo_1" "$RUN_OUT_FILE"
    assert_json_eq "check pending label" "target_label" "示例同事" "$RUN_OUT_FILE"
    assert_json_eq "check pending hash" "content_hash" "$_hash" "$RUN_OUT_FILE"

    # sent requires message-id
    run_tool card_state record --key "$_k1" --kind confirm --status sent --target-type user --target-id ou_demo_1 --content-hash "$_hash"
    assert_exit "sent without message-id exit" 2 "$RUN_EXIT"
    assert_contains "sent without message-id stderr" "$RUN_ERR" "message-id"

    run_tool card_state record --key "$_k1" --kind confirm --status sent --target-type user --target-id ou_demo_1 --content-hash "$_hash" --target-label "示例同事" --message-id om_demo_1 --chat-id oc_demo_1
    assert_exit "record sent exit" 0 "$RUN_EXIT"
    run_tool card_state check-duplicate --key "$_k1"
    assert_json_eq "check sent status" "status" "sent" "$RUN_OUT_FILE"
    assert_json_eq "check sent message_id" "message_id" "om_demo_1" "$RUN_OUT_FILE"
    assert_json_eq "check sent chat_id" "chat_id" "oc_demo_1" "$RUN_OUT_FILE"

    # unknown / failed accepted; invalid status rejected
    run_tool card_state record --key "$_k1" --kind confirm --status unknown --target-type user --target-id ou_demo_1 --content-hash "$_hash"
    assert_exit "record unknown exit" 0 "$RUN_EXIT"
    run_tool card_state record --key "$_k1" --kind confirm --status failed --target-type user --target-id ou_demo_1 --content-hash "$_hash"
    assert_exit "record failed exit" 0 "$RUN_EXIT"
    run_tool card_state record --key "$_k1" --kind confirm --status weird --target-type user --target-id ou_demo_1 --content-hash "$_hash"
    assert_exit "record bad status exit" 2 "$RUN_EXIT"

    # state file exists under isolated home with 10 TSV columns per row
    _state="$YANG_CARD_MESSAGE_HOME/state.tsv"
    assert_file "state file" "$_state"
    _badcols=$(tr -d '\r' < "$_state" | awk -F'\t' 'NF != 10 { n++ } END { print n + 0 }')
    assert_eq "state rows have 10 columns" "0" "$_badcols"
}

test_cm_state_targets() {
    YANG_CARD_MESSAGE_HOME="$TEST_TMP/card-state-targets"
    export YANG_CARD_MESSAGE_HOME
    rm -rf "$YANG_CARD_MESSAGE_HOME"
    _hash=fd3ba260977c873c0b47aca13f3598ff08c05abf87238d03ee3566cd80ca7ffa

    # missing file => empty targets
    run_tool card_state targets
    assert_exit "targets empty exit" 0 "$RUN_EXIT"
    assert_json_eq "targets empty ok" "ok" "true" "$RUN_OUT_FILE"
    assert_json_len "targets empty length" "targets" "0" "$RUN_OUT_FILE"

    run_tool card_state record --key cm-aaaaaaaaaaaaaaaaaaaa --kind confirm --status pending --target-type user --target-id ou_a --content-hash "$_hash" --target-label "甲"
    assert_exit "record target a exit" 0 "$RUN_EXIT"
    run_tool card_state record --key cm-bbbbbbbbbbbbbbbbbbbb --kind reply --status pending --target-type group --target-id oc_g --content-hash "$_hash" --target-label "示例群"
    assert_exit "record target g exit" 0 "$RUN_EXIT"
    run_tool card_state record --key cm-cccccccccccccccccccc --kind progress --status sent --target-type user --target-id ou_b --content-hash "$_hash" --target-label "乙" --message-id om_2
    assert_exit "record target b exit" 0 "$RUN_EXIT"
    run_tool card_state record --key cm-dddddddddddddddddddd --kind ack --status sent --target-type user --target-id ou_a --content-hash "$_hash" --target-label "甲更新" --message-id om_3
    assert_exit "record target a latest exit" 0 "$RUN_EXIT"

    run_tool card_state targets
    assert_exit "targets exit" 0 "$RUN_EXIT"
    assert_json_len "targets count deduped" "targets" "3" "$RUN_OUT_FILE"
    assert_json_eq "targets[0] latest" "targets[0].target_id" "ou_a" "$RUN_OUT_FILE"
    assert_json_eq "targets[0] latest label" "targets[0].target_label" "甲更新" "$RUN_OUT_FILE"
    assert_json_eq "targets[0] latest status" "targets[0].last_status" "sent" "$RUN_OUT_FILE"
    assert_json_eq "targets[1] second" "targets[1].target_id" "ou_b" "$RUN_OUT_FILE"
    assert_json_eq "targets[2] third" "targets[2].target_type" "group" "$RUN_OUT_FILE"
    assert_json_eq "targets[2] third id" "targets[2].target_id" "oc_g" "$RUN_OUT_FILE"

    run_tool card_state targets --limit 1
    assert_exit "targets limit 1 exit" 0 "$RUN_EXIT"
    assert_json_len "targets limit 1 length" "targets" "1" "$RUN_OUT_FILE"

    run_tool card_state targets --limit 0
    assert_exit "targets limit 0 exit" 2 "$RUN_EXIT"
    run_tool card_state targets --limit 51
    assert_exit "targets limit 51 exit" 2 "$RUN_EXIT"
    run_tool card_state targets --limit abc
    assert_exit "targets limit abc exit" 2 "$RUN_EXIT"

    # tabs/newlines in labels are sanitized so the TSV stays intact
    run_tool card_state record --key cm-eeeeeeeeeeeeeeeeeeee --kind ack --status pending --target-type user --target-id ou_tab --content-hash "$_hash" --target-label "$(printf '含\t制表符\n换行')"
    assert_exit "record tab label exit" 0 "$RUN_EXIT"
    run_tool card_state targets --limit 10
    assert_exit "targets after tab exit" 0 "$RUN_EXIT"
    assert_json_eq "tab target found" "targets[0].target_id" "ou_tab" "$RUN_OUT_FILE"
    _badcols=$(tr -d '\r' < "$YANG_CARD_MESSAGE_HOME/state.tsv" | awk -F'\t' 'NF != 10 { n++ } END { print n + 0 }')
    assert_eq "state stays 10 columns" "0" "$_badcols"
}

# ---------------------------------------------------------------------------
# repository integration (docs / fixtures)
# ---------------------------------------------------------------------------

test_cm_integration_docs_and_fixtures() {
    assert_file "SKILL.md exists" "$CM_SKILL/SKILL.md"
    assert_file "card-delivery reference exists" "$CM_SKILL/references/card-delivery.md"
    assert_file "evals.json exists" "$CM_SKILL/evals/evals.json"
    assert_file "trigger_queries.json exists" "$CM_SKILL/evals/trigger_queries.json"

    _skill=$(cm_text "$CM_SKILL/SKILL.md")
    assert_contains "SKILL mentions AI marker" "$_skill" "【AI 代发】"
    assert_contains "SKILL mentions render_card" "$_skill" "render_card"
    assert_contains "SKILL mentions card_state" "$_skill" "card_state"
    assert_contains "SKILL mentions change-notification boundary" "$_skill" "yang-change-notification"

    _ref=$(cm_text "$CM_SKILL/references/card-delivery.md")
    assert_contains "reference mentions file exception" "$_ref" "--file"
    assert_contains "reference mentions messages-reply" "$_ref" "messages-reply"

    _evals="$CM_SKILL/evals/evals.json"
    assert_json_eq "evals skill_name" "skill_name" "yang-card-message" "$_evals"
    _n=$(json_mode length evals "$_evals")
    if [ "$_n" -lt 3 ]; then _fail_assert "evals should have at least 3 cases, got $_n"; fi
    _triggers="$CM_SKILL/evals/trigger_queries.json"
    assert_json_eq "trigger skill" "skill" "yang-card-message" "$_triggers"
    _qn=$(json_mode length queries "$_triggers")
    if [ "$_qn" -lt 6 ]; then _fail_assert "trigger queries should have at least 6 entries, got $_qn"; fi
    _true=0
    _false=0
    _i=0
    while [ "$_i" -lt "$_qn" ]; do
        _st=$(json_get "queries[$_i].should_trigger" "$_triggers")
        if [ "$_st" = "true" ]; then _true=$((_true + 1))
        elif [ "$_st" = "false" ]; then _false=$((_false + 1))
        else _fail_assert "query $_i should_trigger should be boolean, got [$_st]"
        fi
        assert_nonempty "query $_i text" "$(json_get "queries[$_i].query" "$_triggers")"
        assert_nonempty "query $_i note" "$(json_get "queries[$_i].note" "$_triggers")"
        _i=$((_i + 1))
    done
    if [ "$_true" -lt 1 ] || [ "$_false" -lt 1 ]; then _fail_assert "trigger queries should have both true and false cases"; fi

    assert_contains "README mentions yang-card-message" "$(cm_text "$YANG_TEST_REPO/README.md")" "yang-card-message"
    assert_contains "CLAUDE.md mentions yang-card-message" "$(cm_text "$YANG_TEST_REPO/CLAUDE.md")" "yang-card-message"
    assert_contains "CHANGELOG mentions yang-card-message" "$(cm_text "$YANG_TEST_REPO/CHANGELOG.md")" "yang-card-message"
}

begin_suite card_message
run_test "template structure" test_cm_template_structure
run_test "render confirm and kinds" test_cm_render_confirm_and_kinds
run_test "render stdout and CLI" test_cm_render_stdout_and_cli
run_test "render payload validation" test_cm_render_payload_validation
run_test "render secret scan" test_cm_render_secret_scan
run_test "render sanitize and template guards" test_cm_render_sanitize_and_template_guards
run_test "state key and records" test_cm_state_key_and_records
run_test "state targets" test_cm_state_targets
run_test "integration docs and fixtures" test_cm_integration_docs_and_fixtures
end_suite
