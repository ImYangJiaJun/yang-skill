# 卡片渲染、投递与状态

先读[技能入口](../SKILL.md)。默认 `draft`：只在回复中给出预览与待确认项，不调用发送命令。`send` 仅在本轮明确授权后执行。访问飞书需本机 `lark-cli` 已登录并具备对应权限。

本文命令以 Linux 入口为例：`sh scripts/<name>.linux.sh`。macOS 改用 `sh scripts/<name>.mac.sh`；Windows cmd 改用 `scripts\<name>.cmd`，Windows PowerShell 5.1 改用 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\<name>.ps1`。脚本不依赖 Python/Perl/Node；`*.core.sh`、`*.awk`、`lib/` 是共享实现，不直接调用。

## 1. payload 与渲染

payload 是普通 JSON，不是卡片 JSON。字段：

| 字段 | 必填 | 说明 |
|---|---|---|
| `kind` | 是 | `confirm` / `reply` / `progress` / `ack`，决定模板与配色 |
| `scope` | 是 | `user` 表示私聊、`group` 表示群聊；只决定校验与文案，不决定收件人 |
| `title` | 是 | ≤60 字；渲染器自动加前缀，卡片标题为 `【AI 代发】<title>` |
| `subtitle` | 否 | ≤80 字；缺省时用「AI 助手（Claude）代发」 |
| `intro` | 否 | ≤500 字；说明背景或对方问题摘要 |
| `items` | 否 | 最多 10 条字符串，每条 ≤200 字；渲染为 `1. …` 编号列表 |
| `footnote` | 否 | ≤200 字；补充提示（如回复方式） |

`intro` 与 `items` 至少有一项；`ack` 必须有非空 `intro`。未知字段、超长、空条目都会被拒绝。动态文本中的 `<at …>` 会被中性化为 `< at …`，空白折叠为单个空格；文本中不要出现 `{{…}}`（会被判为未替换占位符）。

四类示例：

```json
{
  "kind": "confirm",
  "scope": "user",
  "title": "库存分类账公司归属修复确认",
  "subtitle": "2026-12-30 · 示例系统",
  "intro": "只读计划已生成，未改任何数据。请确认以下 3 项：",
  "items": ["店铺 A 归属公司 1，是否确认？", "店铺 B 归属公司 2，是否确认？"],
  "footnote": "请按编号逐条回复。"
}
```

```json
{"kind": "reply", "scope": "group", "title": "关于结账顺序的答复", "intro": "你问的顺序问题答复如下：", "items": ["先结账后审核", "跨期需重跑"]}
```

```json
{"kind": "progress", "scope": "user", "title": "已修复并补推", "items": ["修正店铺编号映射", "已按期间补推 8 月数据"]}
```

```json
{"kind": "ack", "scope": "user", "title": "收到", "intro": "已收到，稍后处理。"}
```

在仓库外私有目录写 payload 后渲染：

```bash
sh scripts/render_card.linux.sh --input ./payload.json --output ./card.json
```

脚本按 `kind` 选择 `assets/<kind>-card.json`（也可用 `--template` 指定模板，仅用于调试），并强制校验：

- `schema` 必须是字符串 `"2.0"`；元素数 ≤200；紧凑 JSON ≤30KB；`element_id` 唯一且合法；禁用 `lark_md`；
- 占位符全部替换且卡片中无 `{{` / `}}` 残留；动态文本全部进入 `plain_text`；
- 卡片标题必须以 `【AI 代发】` 开头，并包含「非本人手动发送」的固定代发说明（模板缺失会被拒绝）；
- 疑似凭据扫描（私钥、API 密钥、GitHub/Slack 令牌、云访问密钥、JWT、飞书令牌）。

渲染摘要示例：`{"ok": true, "kind": "confirm", "scope": "user", "items_count": 3, "elements": 8, "bytes": 1487, "content_hash": "<64位hex>", "output": "<路径>"}`。`content_hash` 是紧凑卡片 JSON 的 SHA-256，用于幂等对账。失败时退出码 2 且不写出卡片；失败就修正 payload 或内容，不要绕过脚本手改卡片。

## 2. 发送对象与授权

- 每次只执行本轮明确授权的动作。私聊与指定群聊分别授权，不能因“发消息”就同时发，也不能把私聊授权用于群聊。发送前用 AskUserQuestion 询问目标（每次都要问）；把 `card_state targets` 返回的最近对象放首位，并提供“其他私聊/其他群聊”选项。
- 目标解析：私聊用 `lark-cli contact +search-user --query "<姓名>" --has-chatted --as user` 核实唯一 `open_id`；群用 `lark-cli im +chat-search --query "<群名>" --format json --as user` 核实 `chat_id`，结合成员或描述确认不是同名群。重名、候选不全或对象不符时暂停该目标，向用户索取唯一依据；其他已核实目标可独立继续。不自动建群、不猜 ID、不改用机器人身份。

## 3. 幂等键、预演、发送与回读

所有临时文件放仓库外私有目录，并以该目录为工作目录、CLI 文件参数用相对路径。

```bash
# 1. 用卡片 content_hash 生成稳定键，并检查是否已有同内容+同目标记录
sh scripts/card_state.linux.sh key --kind "$kind" --content-hash "$content_hash" --target-type user --target-id "$open_id"
sh scripts/card_state.linux.sh check-duplicate --key "$key"
# 2. 预演，核对身份、收件人、卡片类型与内容
lark-cli im +messages-send --user-id "$open_id" --msg-type interactive --content "@./card.json" --idempotency-key "$key" --as user --dry-run
# 3. 预演一致后再执行一次
lark-cli im +messages-send --user-id "$open_id" --msg-type interactive --content "@./card.json" --idempotency-key "$key" --as user
# 4. 按实际会话回读
lark-cli im +chat-messages-list --chat-id "$chat_id" --order desc --page-size 20 --format json --as user
```

群聊把 `--user-id "$open_id"` 换成 `--chat-id "$chat_id"`，`card_state` 的 `--target-type` 改为 `group`、`--target-id` 改为 `chat_id`。回复某一条同事消息时改用 `lark-cli im +messages-reply --message-id "$message_id" --msg-type interactive --content "@./card.json" --idempotency-key "$key" --as user`（同样先 `--dry-run`）；此时 `card_state key` 的 `--target-type` 仍按目标会话类型选 `user`/`group`、`--target-id` 用对方 `open_id` 或 `chat_id`，便于后续查重与 `targets` 记忆。`--content` 支持 `@文件` 读取卡片 JSON，避免 PowerShell 引号破坏长 JSON；`--idempotency-key` 最多 50 字符（脚本生成 23 字符，同一键在 CLI 1 小时内只发一次）。

`card_state` 命令与输出：

| 命令 | 作用 | 输出 |
|---|---|---|
| `key --kind K --content-hash H --target-type user\|group --target-id ID` | 由 kind+hash+目标生成确定性幂等键 | `{"ok": true, "key": "cm-<20位hex>"}` |
| `check-duplicate --key K` | 查状态账本里该键最后一条记录 | 无记录 `{"ok": true, "exists": false}`；有则带 `status`/`kind`/`target_type`/`target_id`/`target_label`/`content_hash`/`message_id`/`chat_id`/`updated_at` |
| `record --key K --kind K --status S --target-type T --target-id ID --content-hash H [--target-label L] [--message-id M] [--chat-id C]` | 追加一条状态记录；`sent` 必须带 `message-id` | `{"ok": true, "key": "...", "status": "..."}` |
| `targets [--limit N]` | 按最近使用倒序列出去重后的目标（默认 8，1–50） | `{"ok": true, "targets": [{"target_type", "target_id", "target_label", "last_status", "last_at"}]}` |

状态流（全部通过 `card_state` 的当前平台入口记录，先登记后发送）：

1. `check-duplicate` 若最后状态为 `sent`：已有成功回执，禁止重发；为 `pending` 或 `unknown` 也先核对，不发送。
2. 发送前 `record --status pending`，带上目标、键、`content_hash`、`target-label`。
3. 发送返回 `ok == true` 且有 `message_id` 后执行 `record --status sent --message-id ... --chat-id ...`。回读用于核对目标会话、发送者、消息 ID 与内容，**回读不等于已读**。
4. 结果不明（超时、无回执、CLI 未确认）登记 `unknown`：保留键，先按目标会话和时间范围查证；查到证据再补记 `sent`，查不到或仍在延迟就保持 `unknown` 并向用户报告，**不换新键盲重试**。
5. 明确未发送才登记 `failed`。只有明确失败、本轮授权仍有效、内容未变且在 CLI 一小时防重窗口内，才用**同一个键**重试一次；超窗或仍失败就停止，不降级、不改渠道。遗留的 `pending` 先核对实际会话；确认未发送才用同键登记 `failed` 后再按此规则处理。
6. 遇到 `confirmation_required` 或退出码 10：展示将执行的动作、对象与影响，等待用户明确确认，不自动加 `--yes`。权限不足时不切换身份；JSON 成功看 `ok == true` 与实际返回字段，不仅看顶层状态。

## 4. 文件与附件例外

Card 2.0 卡片没有文件或附件组件，`--content`（卡片 JSON）与 `--file`/`--video`/`--audio` 互斥，`--attachment` 只能挂在 `post` 消息上（不能挂 `interactive` 卡片）。因此：

- 需要随消息交付文件（如 xlsx、pdf、文档）时，先按本技能发送卡片，再单独发送文件消息，并在卡片 `items` 或 `footnote` 里写明文件名与用途：
  - 私聊：`lark-cli im +messages-send --user-id "$open_id" --file ./报告.xlsx --as user`
  - 群聊：`lark-cli im +messages-send --chat-id "$chat_id" --file ./报告.xlsx --as user`
  - 回复场景：`lark-cli im +messages-reply --message-id "$message_id" --file ./报告.xlsx --as user`
- 这次文件消息是文档化的例外（不是“用纯文本替代卡片”）：卡片负责说明与「AI 代发」标识，文件消息负责携带附件。
- 文件消息同样先核对目标与授权；不自动上传含敏感凭据或未确认的文件。
- 只有文件、无文字说明时，也先发一条 `ack` 或 `progress` 卡片写明文件用途与「AI 代发」标识，再发文件；不要只发一个无说明的文件。

## 5. 更正与清理

- 已发送卡片需要更正时，先取得用户对该更正的明确授权；重新渲染得到新的 `content_hash`，按本机 `lark-im` 的 `messages.patch` 文档更新原卡片（`lark-cli im messages patch --message-id <id> --data ...`，`content` 为卡片 JSON 字符串；发送后 14 天内、≤30KB、仍需通过渲染校验）。不能更新时，说明需再次确认后另发新卡片。不删除或撤回消息，除非用户单独明确授权。
- 清理本次生成的临时 payload、卡片 JSON 与消息查询文件；只保留 `card_state` 的私有状态（默认 `%LOCALAPPDATA%\yang-skill\card-message\state.tsv`，POSIX 为 `$XDG_STATE_HOME/yang-skill/card-message/state.tsv` 或 `~/.local/state/yang-skill/card-message/state.tsv`，可用 `YANG_CARD_MESSAGE_HOME` 覆盖）。不删除用户提供的源文件。
