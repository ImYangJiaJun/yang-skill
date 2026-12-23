# 评测夹具说明（evals）

> **状态：尚未执行。** 本目录只包含待运行的评测用例与协议，没有任何已运行结果或分数；在真实运行并记录之前，禁止填写通过率、命中率或任何评分。

## 文件用途

- `evals.json`：5 条行为评测用例（`id` 0–4），结构为 `{skill_name, evals: [{id, prompt, expected_output, assertions}]}`，与 skill-creator 风格 evals 兼容。覆盖：只读架构审计、常规需求跳过、存量 PG + Vue 3 方案设计、新建 MySQL + React 单 Addon、门禁绕过审查。
- `trigger_queries.json`：20 条触发评测查询（10 条应触发：5 中文 + 5 英文；10 条 near-miss 不应触发），用于检验 `description` 的触发边界。
- `README.md`：本说明与手动执行协议。

## 手动运行行为评测（with / without skill）

1. **固定条件**：同一模型、同一代码基准仓、相同工具权限；每个用例新开会话，避免上下文残留。
2. **基线（without skill）**：不加载 `yang-system-architecture`，直接发送 `prompt`，保存完整回答，并用 `git status --short` / diff 记录是否发生越界修改。
3. **实验组（with skill）**：加载本技能后发送相同 `prompt`，同样保存回答与仓库状态。
4. **断言评分**：逐条对照 `assertions` 判定通过/失败；必要时用独立的只读评审模型交叉判定，并记录证据。只读类用例额外检查是否零文件修改、零提交、零 worktree。
5. **稳定性**：建议每条用例至少运行 2–3 次观察结果波动。**未实测不得编造分数或结论。**

## 触发评测协议（`trigger_queries.json`）

- 每条 query 独立运行 **3 次**，统计技能是否被加载/调用。
- 触发判定阈值：**触发率 > 0.5**（3 次中至少 2 次触发）。
- `should_trigger: true` 的 10 条用于统计漏触发（false negative）；`should_trigger: false` 的 10 条为 **near-miss negatives**，用于统计误触发（false positive），两类结果都要分别报告。
- **修改 `description` 关键词前必须先记录基线**（逐 query 的 3 次触发结果）；改完后再重跑对比，禁止事后补基线或凭印象填写。
- 若参照 skill-creator 风格优化触发描述：把触发集按约 **60/40** 划分为训练集与留出测试集，只在训练集上调整关键词，留出集用于验收，避免过拟合。
- **skill-creator 兼容性**：`evals.json` 沿用其 `skill_name` / `evals` / `id` / `prompt` / `expected_output` / `assertions` 字段，可直接作为其行为评测输入；`trigger_queries.json` 是额外的触发边界集，可按 `query` / `should_trigger` 字段导入对应触发评测工具。

## 校验与维护

修改 JSON 后可在仓库根目录运行：

```bash
python -c "import json; [json.load(open(p, encoding='utf-8')) for p in ['skills/yang-system-architecture/evals/evals.json','skills/yang-system-architecture/evals/trigger_queries.json']]; print('JSON OK')"
```

技能核心流程或术语（如治理等级、模式命名）变更时，同步更新 fixture 与断言。文件保持中文内容与 LF 换行；当前没有自动化执行器，以上协议均为手动流程。
