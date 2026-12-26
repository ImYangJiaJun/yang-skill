# 飞书操作与核验

先按[技能入口](../SKILL.md)确定本次动作。`draft` 只在回复中预览，不创建线上草稿。以下是本机 `lark-cli` 的操作示例，不是一键执行脚本。先核对已安装版本的帮助和对应 `lark-*` 参考，变量取自本批次私有清单，不把业务文本当成命令。

## 1. 核对授权与人员

- 逐项确认本轮允许的身份、批次与版本、人员、内容和动作：**建卷、修改分享、私聊、向指定群追问**互不授权。只有发送现有问卷的授权时，不改卷或权限。没有授权、工具或必要权限时，给出脱敏预览、阻塞项和未执行步骤。
- 按 `lark-shared` 核实当前身份。示例按用户身份；不能因为权限不足改用机器人。命令支持预演时先 `--dry-run`。遇到 `confirmation_required` 或退出码 10，展示动作、影响和脱敏参数，先等明确确认，不自动加 `--yes`。JSON 成功看 `ok == true` 和实际返回值，不用顶层 `code == 0` 判断。
- 来源是电子表格时按 `lark-sheets` 只读授权工作表与范围，保留需求编号、提出人及样本定位。按[问题设计](question-design.md)核对分卷。通讯录按 `lark-contact` 查企业邮箱或姓名，结合部门等独立信息核实 `open_id`。候选未查全、同名、身份不符时暂停该人，向发起人索取唯一依据；其他已核实对象可独立继续。
- 只在获准的仓库外私有目录处理填好的卡片、答卷与清单。以该目录为工作目录，CLI 文件参数用相对路径；文件名用本地代号，按批次、版本、卷和页区分。没有可用私有目录时不把敏感材料落入项目或技能目录。

## 2. 建卷：先隔离，后写题

每人独立 Base、表和 Form。**先查清单**：已有资源先读回核对；若上次创建超时，先查实际资源，不能确认就暂停，不重复建卷。每个成功步骤立即记录实际返回的标识。示例中的 `seed_fields` 仅含中性主字段，不含业务题干、选项、人员或样本；名称同样只用代号。

```bash
lark-cli base +base-create --name "$batch_alias" --table-name "$form_alias" --fields "$seed_fields" --as user
# 从返回值取得 base_token 和 table_id，先核验 Base、表及继承的权限
lark-cli base +form-create --base-token "$base_token" --table-id "$table_id" --name "$form_alias" --as user
# 从返回值取得 form_id；下文共用这组 Bash 参数
form=(--base-token "$base_token" --table-id "$table_id" --form-id "$form_id" --as user)
lark-cli base +form-share-get "${form[@]}"
```

1. 写业务材料前确认 Base 与表的协作者、继承权限和可见范围符合授权，且分享关闭。若已开，只有获准更改时才用 `+form-share-update` 设置 `--enabled=false` 并回读。不能安全关闭或无法核实时，停在此处。不得为投递既有问卷擅自关停在用表单。
2. 用 `+field-list`、`+form-questions-list` 盘点字段与题目。按 `lark-base` 的表单题目协议构造 `questions` 数组，新题用 `title`、`type` 及对应选项、必填设置；引用已有字段用 `use_existing_field:true` 和实际 `field_id`，不带字段定义。按命令允许的批量上限分批写入。
3. 按创建响应及回读核对每题的 `id`（对应 `field_id`），写该卷 `field_map[qid]`；另记补充栏与主问题的关系。续跑只复用同版本、同 `qid` 且 `field_id` 已核对的题目；标题相同不能据此更新或覆盖。映射不明先停，不删除底层字段。
4. 回读题目和可见字段，核对顺序、题干、选项、显示条件、总题量与必答数；不展示占位主字段、历史题或内部字段。只授权建卷时，确认分享仍关闭后结束。

```bash
lark-cli base +field-list --base-token "$base_token" --table-id "$table_id" --as user
lark-cli base +form-questions-list "${form[@]}"
# 仅新增已获准且尚不存在的题目
lark-cli base +form-questions-create "${form[@]}" --questions "$questions"
lark-cli base +form-questions-list "${form[@]}"
lark-cli base +view-get-visible-fields --base-token "$base_token" --table-id "$table_id" --view-id "$form_id" --as user
```

## 3. 分享：最后才开启

- 现有链接只核验，不重复开启。新分享须单独获准。保持分享关闭，按 `+form-share-update` 当前帮助依次配置访问范围、要求登录、禁止匿名。**每次只改一个字段**，布尔值显式传 `true` 或 `false`；每次用 `+form-share-get` 读回，确认配置生效且仍关闭，再进行下一项。
- 给同组织业务同事填写时，用 `--access-scope tenant`、`--require-login=true`、`--allow-anonymous=false`：同事无需加入 Base 协作者即可用组织身份登录填写。不要用 `invite`：它仅对已获邀或已加入协作者的人生效，普通同事打开会提示无权限填写；仅当逐个核实收件人已是 Base 协作者时使用。`anyone` 只在发起人明确同意向组织外开放时使用，仍须登录、禁匿名。
- 上述范围是“组织内获得链接且登录可填”，不等于仅本人可访问。按人私聊单独发送、不在群内投放链接，卡片保留“请仅本人填写、勿转发”。发起人明确要求仅本人可访问时，先停下说明分享设置无法按链接限定单一填写人，请其选择可接受的范围；不要擅自改用 `invite` 或放宽到 `anyone`。也不要为填写权限添加 Base 协作者或改动表权限，那会扩大查看答卷和底表的范围。
- 仅当以上检查全部满足且本轮获准开启时，才执行 `lark-cli base +form-share-update "${form[@]}" --enabled=true`。立即回读 `access_scope`、`enabled`、`settings.require_login`、`settings.allow_anonymous` 与非空 `share_url`；不符则停止投递，报告已开放的范围，获准关闭时立即关闭并复核。

```bash
lark-cli base +form-share-get "${form[@]}"
# share_url 形如 https://<租户域名>/share/base/<share_token>；+url-resolve 不支持该链接（报 This URL is not a supported Base URL pattern.）
share_token="${share_url##*/}"
lark-cli base +form-detail --share-token "$share_token" --format pretty --as user
```

从本卷管理端读取原始 HTTPS 填写链接，按获准租户的确切域名核对，不手拼、不用短链或转发链接。直接取 `share_url` 最后一段路径作为 `share_token`，不要猜内部 ID。用该令牌读填写端详情，与管理端的链接、可用资源标识、题干、类型、选项、必答及显隐逐项比对。无法确认属于本卷就不发。核验后把实际 `scope` 与 `share_url` 记入批次清单，变更后重验。**不调用 `+form-submit` 试填。**

同事反馈打开后无权限填写时，先只读 `+form-share-get` 核对 `enabled`、`access_scope`、`settings` 与 `share_url`：常见为分享未启用、仍为 `invite`（同事不在受邀或协作范围）、发出的链接不是当前填写链接，或对方未用本组织身份登录。只在获准修改分享时逐字段更正并回读；`tenant` 下无需添加 Base 协作者。链接未变时请对方重新打开，不重发卡片或更换幂等键。

## 4. 卡片与投递

[问卷卡片](../assets/questionnaire-card.json)和[追问卡片](../assets/follow-up-card.json)是 Card 2.0 草稿。实发前遵循本机 `lark-im` 的 `references/card/lark-im-card-create.md` 构造和核验最终卡片；不得直接发送未核验的模板。按实际工具注明 AI 自动代发。

| 模板 | `{{占位符}}` 与约束 |
|---|---|
| 问卷私聊 | `requirement_scope` 仅本人的获准需求；`question_count`、`required_count` 是回读的总题数、必答数，以十进制文本填入。`form_share_url` 只用于唯一按钮，四个客户端 URL 均为同一条已核验的填写链接。 |
| 二次确认 | `pending_items`、`new_items`、`conflict_items` 分别填未决、新增、冲突项，每行以题号开头；空类填“无”，三类全空不发。群内只含获准共享的条目，个人项单独私聊，不带问卷链接或原答。 |

先解析 JSON，仅在字符串值中一次性替换模板变量，用标准序列化器转义引号、反斜杠与换行。业务内容用纯文本，不插入链接、提及或可执行结构。再解析并检查占位符无空值或残留、必答数不超过总数、收件人与链接一一对应。离线预览缺失的链接注明待核验，不能以测试地址投递。

```bash
# card_json 为序列化后的单张卡片。先预演，核对当前身份、收件人、版本、卡片与链接
lark-cli im +messages-send --user-id "$open_id" --msg-type interactive --content "$card_json" --idempotency-key "$key" --as user --dry-run
# 仅获准且预演一致时去掉 --dry-run 执行一次，再按回执的实际会话回读
lark-cli im +chat-messages-list --chat-id "$chat_id" --order desc --page-size 20 --format json --as user
```

- 实发前按 `batch_id + version + 目标 + 动作 + 轮次` 登记稳定的 `idempotency_key`（最多 50 字符）和待核对状态。同一动作串行执行，不因重跑产生新轮次。私聊首发、追问和群发不能共用键。群发须另获指定群与内容授权，核实群 ID 和成员后以 `--chat-id` 替代 `--user-id`，同样预演、发送并回读。不自动建群。
- 成功时保留 `message_id`、`chat_id`、时间和状态；回读核对目标会话、发送者、消息 ID 与内容。已有成功回执不重发，回读不等于对方已读。超时或缺回执标 `unknown`；按会话和时间范围查，用户身份的私聊可用 `+chat-messages-list --user-id`。幂等键不是查询凭据，列表暂未出现不证明失败。
- 部分失败仅处理失败对象。只有明确未发送、本轮授权仍有效、内容不变且在 CLI 的一小时防重窗口内，才以原键再试一次。仍失败、结果不明或超窗就停止并报告，不自动换键、改渠道或降级重发。

## 异常处理与收尾

- 开启前记录原分享设置，明确失败时能否关闭本次新开的分享。开启后若权限、链接、题目或卡片核验失败，立即停发。仅在获准时关闭本次新开的分享并回读；否则报告实际可见范围，请负责人处置。不要关停已有表单，也不要因消息回执延迟就自动撤销分享。
- 逐卷将平台可验证的提交人标识与该卷 `forms[].open_id` 核对。自填姓名或记录创建者不一定代表填写人。身份缺失或不符时保留记录和填答情况，标注“身份待核”，不计为本人确认。
- 不论成功或失败，清理本次生成且不再需要的临时卡片和答卷文件。只保留获准的必要交接记录，不删除用户提供的源文件。

## 5. 只读回收

```bash
lark-cli base +record-list --base-token "$base_token" --table-id "$table_id" --field-id "$field_a" --field-id "$field_b" --offset "$offset" --format ndjson --output "$page_file" --as user
```

按卷重复 `--field-id`，只取该卷映射、获准补充栏与核验身份所需字段。按返回的 `records_count`、`has_more` 和实际偏移量逐页处理，每页单独文件；直到 `has_more=false` 且范围正确才算完整。缺页、偏移不前进或读取失败标为部分结果，不将未知计为零。群回复仅查获准会话、时间和关联话题，核对分页与截断。接着按[答卷与决策核对](decision-reconciliation.md)整理，回收不触发催办或状态回写。
