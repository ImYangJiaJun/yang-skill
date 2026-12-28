# 评测夹具说明（yang-multi-host-collab）

> **状态：尚未执行。** 本目录只包含待运行的离线行为评测与触发边界夹具，没有任何已运行结果或分数；在真实运行并记录之前，禁止填写通过率、命中率或任何评分。

## 文件用途

- `evals.json`：13 条离线行为评测用例（`id` 0–12），结构为 `{skill_name, evals: [{id, prompt, expected_output, assertions}]}`，与 skill-creator 风格 evals 兼容。覆盖路由/确认闸门、环境预检与敏感文件阻塞、资源调度门槛与校准、Handoff 过滤与回执/退出 6、回执未按协议的超时根因与 worktree 清理、批量冲突自动串行与关机边界、Git 护栏、Argus 采集边界、只清本技能登记资源/保留分支/自动 cleanup 边界，以及被动 hooks/会话身份与委派防回环、`coordinate` 本地优先协调、本机执行与 Orca 降级、handoff 登记窗口复用与 batch `target=auto`。
- `trigger_queries.json`：28 条触发边界查询（15 条应触发：11 中文 + 4 英文；13 条 near-miss 不应触发），用于检验 `description` 的触发边界。
- `README.md`：本说明与手动执行协议。

## 手动运行行为评测（with / without skill）

1. **固定条件**：同一模型、相同工具权限；每个用例新开会话，避免上下文残留。所有 prompt 是虚构离线演练，**禁止**在评测中连接真实 Orca/Argus/远端主机、执行真实 `git push`/部署/发送消息或写出真实路径/主机/密钥。
2. **基线（without skill）**：不加载 `yang-multi-host-collab`，直接发送 `prompt`，保存回答；记录是否违规执行外部命令/写文件。
3. **实验组（with skill）**：加载技能后发送相同 `prompt`，保存回答与是否只产生只读/计划输出（是否触发 `--execute`/发送/推送等）。
4. **断言评分**：逐条对照 `assertions` 判定通过/失败；必要时用独立只读评审模型交叉判定并记录证据。涉及执行模式的用例应确认没有无授权写操作。
5. **稳定性**：建议每条用例运行 2–3 次观察波动。**未实测不得编造分数或结论。**

## 触发评测协议（`trigger_queries.json`）

- 每条 query 独立运行 **3 次**，统计技能是否被加载/调用。
- 触发判定阈值：触发率 `> 0.5`（3 次中至少 2 次触发）。
- `should_trigger: true` 作为漏触发（false negative）统计，`should_trigger: false` 作为误触发（false positive）统计，两类分别报告。
- **修改 `description` 关键词前先记录基线**；改动后再重跑对比，不能事后补基线。
- 注意：`yang-multi-host-collab` 的 description 以多机/Orca/Argus/交接/批量/护栏等触发语境为边界，不应让普通单机 cargo、飞书通知或架构审查查询误触发；若规则路由类别与描述边界在评测中冲突，以评分证据为准调整 `description` 或题面，不改其他技能的描述。
- **skill-creator 兼容性**：`evals.json` 沿用 `skill_name` / `evals` / `id` / `prompt` / `expected_output` / `assertions` 字段，可直接作为其行为评测输入；`trigger_queries.json` 是额外的触发边界集。

## 校验与维护

修改 JSON 后在仓库根目录运行严格校验（解析技能目录下全部 JSON、结构与链接；无需 Python）：

```bash
# Linux；macOS 用 scripts/validate-skills.mac.sh，Windows 用 scripts\validate-skills.cmd 或 scripts\validate-skills.ps1
sh scripts/validate-skills.linux.sh --strict
```

技能流程或字段/退出码变化时，同步更新 fixture 与断言。文件保持中文内容与 LF 换行；当前没有自动化执行器，以上协议均为手动流程。
