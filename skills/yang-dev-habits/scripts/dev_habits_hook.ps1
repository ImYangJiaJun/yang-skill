# Claude Code SessionStart hook: inject the dev-habits policy context.
# Never calls external tools; always exits 0.
$ErrorActionPreference = 'Stop'

try {
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    try { [Console]::InputEncoding = $utf8 } catch { }
    try { [Console]::OutputEncoding = $utf8 } catch { }
    $global:OutputEncoding = $utf8

    if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) { exit 0 }
    $disabled = ([string]$env:YANG_DEV_HABITS_PASSIVE).Trim().ToLowerInvariant()
    if ($disabled -eq 'off' -or $disabled -eq '0' -or $disabled -eq 'false') { exit 0 }

    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
    $trimmed = $raw.TrimStart()
    if ($trimmed.StartsWith('[')) { exit 0 }
    $data = $raw | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $data) { exit 0 }
    $eventName = $null
    $prop = $data.PSObject.Properties['hook_event_name']
    if ($null -ne $prop) { $eventName = $prop.Value }
    if (-not ($eventName -is [string]) -or $eventName -cne 'SessionStart') { exit 0 }

    $skillDir = Split-Path $PSScriptRoot -Parent
    $context = @'
你是已启用 yang-dev-habits 开发习惯策略的 Claude Code 会话。以下规则默认生效；与当前项目 AGENTS.md/CLAUDE.md 或用户当轮明确指令冲突时，以项目文件与用户指令为准。
1. 动手前先只读调研、定位根因并给出方案（含影响面、可选/推荐项、逐条验收标准；大范围改动先列落点清单），等用户确认后再改代码；阻塞项编号逐条问，问前先自审只留真正需要用户拍板的。
2. 需求/缺陷默认新建独立 worktree 开发与测试（强关联需求可共用）；仅在用户明确要求或一句话级小改时直接改主工作区。
3. 合并前先拉取最新 master 并解决冲突、重跑测试；合并后在 master 上逐条验收/跑门禁通过才部署；重要方案或批量交付前做多轮（至少三轮）对抗性复核，小改不必。
4. 修根因的同时全量排查同类问题并一并根治；优先通用抽象/统一规则而非单点补丁。
5. 验证通过后按批次提交，commit 说明写清改了什么、为什么改、关键决策；push master 与部署须用户当前轮明确确认（遵守 Git 护栏），测试通过不等于获准上线；用户要求加速时可简化非关键测试，但不得省略关键正确性校验或牺牲数据准确性。
6. 生产/线上数据变更前先只读评估影响面、备份、隔离库演练、分批 dry-run，获确认后执行并逐行 diff 核对；是否重算历史数据列为待拍板项；数据库写操作默认只读，按用户授权清单二次确认。
7. 对外消息/问卷/跨代理提示词先出草稿给用户审核后再发送，注明由 agent 发送；业务口径先问用户，答不上再整理通俗问卷发业务。
8. 清理前先列可删清单并确认，只清不再使用且范围明确的对象，不碰在用/他人/其它项目；会话日志与临时产物不入 git，收尾保持工作区干净。
9. 复杂/批量任务优先用子代理或 Workflow 并发并按复杂度选性价比模型，主对话统一调度编译/测试等重资源任务；同一问题只由一个会话/worktree 负责，动手前先查重。
10. 界面改动用浏览器逐按钮实测并核对真实样本；部署后核对线上页面/数据与日志；长任务主动汇报进度；复杂方案可先给 HTML 原型与接近真实量级的数据演示。
'@
    $context = $context + "`n完整说明：" + (Join-Path $skillDir 'SKILL.md') + "；细则：" + (Join-Path $skillDir 'references\dev-habits.md')
    $out = [ordered]@{
        hookSpecificOutput = [ordered]@{
            hookEventName = 'SessionStart'
            additionalContext = $context
        }
    }
    [Console]::Out.WriteLine(($out | ConvertTo-Json -Depth 6 -Compress))
} catch {
}
exit 0
