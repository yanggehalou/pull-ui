# pull-ui：多仓库 git 分支工具（拉取/切换/合并/同步/提交推送，可接 AI 辅助）
# 用法：直接运行本脚本；配置在同目录 pull-ui.config.json（首次运行会引导生成）
param([switch]$SmokeTest, [switch]$Detached)

# 自动脱离控制台：右键"使用 PowerShell 运行"或终端启动时，立即以无窗口后台进程重启自己，
# 这样工具窗口后面不会驻留黑色控制台窗、终端也不被占用（-Detached 是重启后的内部标记）
if (-not $Detached -and -not $SmokeTest) {
    $hostExe = (Get-Process -Id $PID).Path
    Start-Process $hostExe -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', $PSCommandPath, '-Detached'
    return
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# git 输出按 UTF-8 解码，避免中文提交信息乱码；$OutputEncoding 影响管道喂给 claude CLI 的编码
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$OutputEncoding = [System.Text.Encoding]::UTF8

# ---------- 配置（与脚本同目录的 pull-ui.config.json） ----------
$script:ScriptDir = $PSScriptRoot
$script:ConfigFile = Join-Path $script:ScriptDir 'pull-ui.config.json'
$script:Config = $null
if (Test-Path $script:ConfigFile) {
    try { $script:Config = Get-Content $script:ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
}
if (-not $script:Config) { $script:Config = [pscustomobject]@{} }

function Set-ConfigValue {
    param([string]$Key, $Value)
    if ($script:Config.PSObject.Properties[$Key]) { $script:Config.$Key = $Value }
    else { $script:Config | Add-Member -NotePropertyName $Key -NotePropertyValue $Value }
}

function Save-Config {
    try { $script:Config | ConvertTo-Json -Depth 5 | Set-Content $script:ConfigFile -Encoding UTF8 } catch {}
}

# 缺省值：AI 用本机 claude CLI；{PROMPT} 会被替换为提示词，改动内容从 stdin 喂入。
# 换其它 AI CLI 只要它支持"提示词作参数、内容走管道"即可，改 aiCli/aiArgs 两个字段。
if (-not $script:Config.PSObject.Properties['aiCli']) { Set-ConfigValue 'aiCli' 'claude' }
if (-not $script:Config.PSObject.Properties['aiArgs']) { Set-ConfigValue 'aiArgs' @('-p', '{PROMPT}') }

# AI 可用性：启动时检测一次，配置的 CLI 不在 PATH 里就禁用界面上的 AI 按钮
$script:AIAvailable = $false
if ($script:Config.aiCli) {
    $script:AIAvailable = [bool](Get-Command $script:Config.aiCli -ErrorAction SilentlyContinue)
}

# 仓库根目录：没配置或路径失效时弹目录选择框（首次运行引导）
if (-not ($script:Config.PSObject.Properties['repoRoot'] -and $script:Config.repoRoot -and (Test-Path $script:Config.repoRoot))) {
    if ($SmokeTest) { Write-Host '!! 未配置有效的 repoRoot（pull-ui.config.json），无法自检'; return }
    $fb = New-Object System.Windows.Forms.FolderBrowserDialog
    $fb.Description = '首次运行：选择存放 git 仓库的根目录（工具会扫描其下含 .git 的子目录）'
    if ($fb.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    Set-ConfigValue 'repoRoot' $fb.SelectedPath
    Save-Config
}

# ---------- git 辅助 ----------
function Invoke-Git {
    param([string]$Repo, [string[]]$GitArgs)
    $out = & git -C $Repo @GitArgs 2>&1 | ForEach-Object { "$_" }
    $script:GitExit = $LASTEXITCODE
    ($out -join "`r`n").Trim()
}

# ---------- 界面 ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Git 分支工具'
$form.ClientSize = New-Object System.Drawing.Size(960, 620)
$form.MinimumSize = New-Object System.Drawing.Size(720, 480)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

$lblProject = New-Object System.Windows.Forms.Label
$lblProject.Text = '项目'
$lblProject.AutoSize = $true
$lblProject.Location = New-Object System.Drawing.Point(12, 14)

# AI 连通状态标志（启动后台真实调用一次 AI，结果回来变绿/红）
$lblAI = New-Object System.Windows.Forms.Label
$lblAI.Text = '● AI 检测中…'
$lblAI.AutoSize = $true
$lblAI.Location = New-Object System.Drawing.Point(192, 14)
$lblAI.ForeColor = [System.Drawing.Color]::Gray

$projectBox = New-Object System.Windows.Forms.ComboBox
$projectBox.DropDownStyle = 'DropDownList'
$projectBox.Location = New-Object System.Drawing.Point(12, 36)
$projectBox.Width = 240

$btnRoot = New-Object System.Windows.Forms.Button
$btnRoot.Text = '…'
$btnRoot.Location = New-Object System.Drawing.Point(258, 35)
$btnRoot.Size = New-Object System.Drawing.Size(34, 26)

$lblBranch = New-Object System.Windows.Forms.Label
$lblBranch.Text = '分支（按更新时间排序 | 过滤 | 双击拉取 | 右键置顶）'
$lblBranch.AutoSize = $true
$lblBranch.Location = New-Object System.Drawing.Point(12, 74)

$filterBox = New-Object System.Windows.Forms.TextBox
$filterBox.Location = New-Object System.Drawing.Point(12, 96)
$filterBox.Width = 280

$branchBox = New-Object System.Windows.Forms.ListBox
$branchBox.Location = New-Object System.Drawing.Point(12, 126)
$branchBox.Size = New-Object System.Drawing.Size(280, 308)
$branchBox.IntegralHeight = $false
$branchBox.Anchor = 'Top,Bottom,Left'
$branchBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$branchBox.HorizontalScrollbar = $true

$lblCurrent = New-Object System.Windows.Forms.Label
$lblCurrent.Text = '当前分支：-'
$lblCurrent.AutoSize = $true
$lblCurrent.Location = New-Object System.Drawing.Point(12, 442)
$lblCurrent.Anchor = 'Bottom,Left'
$lblCurrent.ForeColor = [System.Drawing.Color]::FromArgb(0, 100, 0)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = '刷新'
$btnRefresh.Location = New-Object System.Drawing.Point(12, 468)
$btnRefresh.Size = New-Object System.Drawing.Size(60, 30)
$btnRefresh.Anchor = 'Bottom,Left'

$btnSwitch = New-Object System.Windows.Forms.Button
$btnSwitch.Text = '切换到所选分支'
$btnSwitch.Location = New-Object System.Drawing.Point(80, 468)
$btnSwitch.Size = New-Object System.Drawing.Size(140, 30)
$btnSwitch.Anchor = 'Bottom,Left'

$btnStash = New-Object System.Windows.Forms.Button
$btnStash.Text = '暂存区'
$btnStash.Location = New-Object System.Drawing.Point(228, 468)
$btnStash.Size = New-Object System.Drawing.Size(64, 30)
$btnStash.Anchor = 'Bottom,Left'

$btnPull = New-Object System.Windows.Forms.Button
$btnPull.Text = '拉取所选分支'
$btnPull.Location = New-Object System.Drawing.Point(12, 504)
$btnPull.Size = New-Object System.Drawing.Size(280, 30)
$btnPull.Anchor = 'Bottom,Left'
$btnPull.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)

$btnMerge = New-Object System.Windows.Forms.Button
$btnMerge.Text = '把当前分支合并到所选分支'
$btnMerge.Location = New-Object System.Drawing.Point(12, 540)
$btnMerge.Size = New-Object System.Drawing.Size(280, 30)
$btnMerge.Anchor = 'Bottom,Left'

$btnCommit = New-Object System.Windows.Forms.Button
$btnCommit.Text = '提交 / 推送当前分支'
$btnCommit.Location = New-Object System.Drawing.Point(12, 576)
$btnCommit.Size = New-Object System.Drawing.Size(280, 30)
$btnCommit.Anchor = 'Bottom,Left'

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = 'Vertical'
$logBox.WordWrap = $true
$logBox.Location = New-Object System.Drawing.Point(308, 14)
$logBox.Size = New-Object System.Drawing.Size(640, 594)
$logBox.Anchor = 'Top,Bottom,Left,Right'
$logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$logBox.BackColor = [System.Drawing.Color]::White

$form.Controls.AddRange(@($lblProject, $lblAI, $projectBox, $btnRoot, $lblBranch, $filterBox, $branchBox, $lblCurrent, $btnRefresh, $btnSwitch, $btnStash, $btnPull, $btnMerge, $btnCommit, $logBox))

# ---------- 逻辑 ----------
function Add-Log([string]$Text) {
    $logBox.AppendText(("[{0:HH:mm:ss}] {1}`r`n" -f (Get-Date), $Text))
}

function Get-SelectedRepo {
    if ($projectBox.SelectedItem) { Join-Path $script:Config.repoRoot $projectBox.SelectedItem } else { $null }
}

# ---------- 置顶（持久化到 pull-ui.pins.json，key=项目名，value=分支名数组） ----------
$script:PinsFile = Join-Path $script:ScriptDir 'pull-ui.pins.json'
$script:Pins = @{}
if (Test-Path $script:PinsFile) {
    try {
        $obj = Get-Content $script:PinsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $obj.PSObject.Properties) { $script:Pins[$p.Name] = @($p.Value) }
    } catch {}
}

function Save-Pins {
    try { $script:Pins | ConvertTo-Json -Depth 3 | Set-Content $script:PinsFile -Encoding UTF8 } catch {}
}

# 列表里选中的分支名（列表显示的是"★ 名字 日期"格式化文本，真实分支名从 VisibleBranches 取）
function Get-SelectedBranch {
    $i = $branchBox.SelectedIndex
    if ($i -ge 0 -and $i -lt $script:VisibleBranches.Count) { $script:VisibleBranches[$i].Name } else { $null }
}

function Select-BranchByName([string]$BranchName) {
    for ($i = 0; $i -lt $script:VisibleBranches.Count; $i++) {
        if ($script:VisibleBranches[$i].Name -eq $BranchName) { $branchBox.SelectedIndex = $i; return }
    }
}

function Toggle-Pin {
    $b = Get-SelectedBranch
    if (-not $b) { return }
    $name = $projectBox.SelectedItem
    $list = @($script:Pins[$name]) | Where-Object { $_ }
    if ($list -contains $b) {
        $script:Pins[$name] = @($list | Where-Object { $_ -ne $b })
        Add-Log "[$name] 取消置顶：$b"
    } else {
        $script:Pins[$name] = @($list) + $b
        Add-Log "[$name] 置顶：$b"
    }
    Save-Pins
    Apply-BranchFilter
    Select-BranchByName $b
}

# 按过滤框关键字刷新分支列表显示（置顶在最前，其余按最近提交时间倒序）
function Apply-BranchFilter {
    $kw = $filterBox.Text.Trim()
    $items = if ($kw) { @($script:AllBranches | Where-Object { $_.Name -like "*$kw*" }) } else { $script:AllBranches }
    $pinned = @($script:Pins[$projectBox.SelectedItem]) | Where-Object { $_ }
    $script:VisibleBranches = @($items | Where-Object { $pinned -contains $_.Name }) +
                              @($items | Where-Object { $pinned -notcontains $_.Name })
    $branchBox.BeginUpdate()
    $branchBox.Items.Clear()
    foreach ($b in $script:VisibleBranches) {
        $star = if ($pinned -contains $b.Name) { '★ ' } else { '  ' }
        [void]$branchBox.Items.Add(('{0}{1}  {2}' -f $star, $b.Name.PadRight(26), $b.Date))
    }
    $branchBox.EndUpdate()
    Select-BranchByName $script:CurrentBranch
    if ($branchBox.SelectedIndex -lt 0 -and $branchBox.Items.Count -eq 1) { $branchBox.SelectedIndex = 0 }
}

# 读本地已有的远程分支引用（不联网、秒回——fetch 的结果本来就缓存在 refs/remotes/origin 里）
function Read-BranchData([string]$Repo) {
    $raw = (Invoke-Git $Repo @('for-each-ref', 'refs/remotes/origin', '--sort=-committerdate', '--format=%(refname:strip=3)|%(committerdate:short)')) -split "`r`n"
    @(foreach ($line in $raw) {
        if (-not $line) { continue }
        $parts = $line -split '\|', 2
        if ($parts[0] -eq 'HEAD') { continue }
        [pscustomobject]@{ Name = $parts[0]; Date = $parts[1] }
    })
}

# 切项目/刷新：先用本地缓存秒出分支列表，fetch 丢后台跑，回来有变化再更新列表（界面不卡）
function Refresh-Branches([bool]$Fetch = $true, [bool]$ForceFetch = $false) {
    $repo = Get-SelectedRepo
    if (-not $repo) { return }
    $name = $projectBox.SelectedItem
    $current = Invoke-Git $repo @('rev-parse', '--abbrev-ref', 'HEAD')
    $lblCurrent.Text = "当前分支：$current"
    $script:CurrentBranch = $current
    $script:AllBranches = Read-BranchData $repo
    Apply-BranchFilter
    if ($script:AllBranches.Count -eq 0) {
        Add-Log "[$name] 本地还没有远程分支记录，等后台 fetch 拉回来"
    } else {
        Add-Log ("[{0}] 共 {1} 个远程分支（本地缓存），当前在 {2}" -f $name, $script:AllBranches.Count, $current)
    }
    if ($Fetch) { Start-BackgroundFetch $repo $name $ForceFetch }
}

# ---------- 后台 fetch：Job 跑网络请求，Timer 轮询结果；同一项目 fetch 成功后 N 秒内不重复
# ---------- （N = config 的 fetchTtlSec，默认 60；点「刷新」按钮无视间隔强制 fetch） ----------
$script:FetchJobs = @{}    # 项目名 -> 正在跑的 Job
$script:LastFetch = @{}    # 项目名 -> 上次 fetch 成功时间

function Start-BackgroundFetch([string]$Repo, [string]$Name, [bool]$Force = $false) {
    if ($SmokeTest) { return }
    if ($script:FetchJobs.ContainsKey($Name)) { return }
    $ttl = 60
    try { if ([int]$script:Config.fetchTtlSec -gt 0) { $ttl = [int]$script:Config.fetchTtlSec } } catch {}
    if (-not $Force -and $script:LastFetch.ContainsKey($Name) -and ((Get-Date) - $script:LastFetch[$Name]).TotalSeconds -lt $ttl) {
        Add-Log "[$Name] ${ttl} 秒内刚 fetch 过，跳过（点「刷新」可强制）"
        return
    }
    Add-Log "[$Name] 后台 git fetch --prune ..."
    $script:FetchJobs[$Name] = Start-Job -ScriptBlock {
        $o = & git -C $using:Repo fetch --prune 2>&1 | ForEach-Object { "$_" }
        [pscustomobject]@{ Exit = $LASTEXITCODE; Out = (($o -join "`r`n").Trim()) }
    }
    $script:FetchTimer.Start()
}

$script:FetchTimer = New-Object System.Windows.Forms.Timer
$script:FetchTimer.Interval = 500
$script:FetchTimer.add_Tick({
    $done = @($script:FetchJobs.Keys | Where-Object { $script:FetchJobs[$_].State -ne 'Running' })
    foreach ($name in $done) {
        $job = $script:FetchJobs[$name]
        $script:FetchJobs.Remove($name)
        $r = $null
        try { $r = Receive-Job $job -ErrorAction SilentlyContinue } catch {}
        Remove-Job $job -Force -ErrorAction SilentlyContinue
        if (-not $r -or $r.Exit -ne 0) {
            Add-Log "[$name] !! 后台 fetch 失败，分支列表可能不是最新（检查网络/VPN）"
            if ($r -and $r.Out) { Add-Log $r.Out }
            continue
        }
        $script:LastFetch[$name] = Get-Date
        if ("$($projectBox.SelectedItem)" -ne $name) { Add-Log "[$name] 后台 fetch 完成"; continue }
        # 还停在这个项目：对比新旧数据，有变化才动列表，并保住用户当前选中的分支
        $new = Read-BranchData (Get-SelectedRepo)
        $oldSig = @($script:AllBranches | ForEach-Object { "$($_.Name)|$($_.Date)" }) -join "`n"
        $newSig = @($new | ForEach-Object { "$($_.Name)|$($_.Date)" }) -join "`n"
        if ($oldSig -eq $newSig) { Add-Log "[$name] 后台 fetch 完成：分支无变化"; continue }
        $sel = Get-SelectedBranch
        $script:AllBranches = $new
        Apply-BranchFilter
        if ($sel) { Select-BranchByName $sel }
        Add-Log ("[{0}] 后台 fetch 完成：分支有更新，列表已刷新（共 {1} 个）" -f $name, $new.Count)
    }
    if ($script:FetchJobs.Count -eq 0) { $script:FetchTimer.Stop() }
})

# 有本地修改时的选择弹窗，返回 stash / discard / keep / cancel（Verb=拉取/切换，只影响文案）
function Show-DirtyDialog {
    param([string]$Name, [string]$Dirty, [string]$Target, [string]$Verb = '拉取')
    $script:DirtyChoice = 'cancel'

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "「$Name」有未提交的修改"
    $dlg.ClientSize = New-Object System.Drawing.Size(560, 320)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = $form.Font
    $script:DirtyDlg = $dlg

    $tip = New-Object System.Windows.Forms.Label
    $tip.Text = "准备${Verb}分支：$Target。下面这些文件有本地修改，选择怎么处理："
    $tip.AutoSize = $true
    $tip.Location = New-Object System.Drawing.Point(12, 12)

    $list = New-Object System.Windows.Forms.TextBox
    $list.Multiline = $true
    $list.ReadOnly = $true
    $list.ScrollBars = 'Both'
    $list.WordWrap = $false
    $list.Font = New-Object System.Drawing.Font('Consolas', 9)
    $list.Location = New-Object System.Drawing.Point(12, 40)
    $list.Size = New-Object System.Drawing.Size(536, 220)
    $list.Text = $Dirty

    $btnStash = New-Object System.Windows.Forms.Button
    $btnStash.Text = "暂存并$Verb（推荐）"
    $btnStash.Location = New-Object System.Drawing.Point(12, 272)
    $btnStash.Size = New-Object System.Drawing.Size(160, 34)
    $btnStash.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnStash.add_Click({ $script:DirtyChoice = 'stash'; $script:DirtyDlg.Close() })

    $btnDiscard = New-Object System.Windows.Forms.Button
    $btnDiscard.Text = '放弃本地修改'
    $btnDiscard.ForeColor = [System.Drawing.Color]::Firebrick
    $btnDiscard.Location = New-Object System.Drawing.Point(180, 272)
    $btnDiscard.Size = New-Object System.Drawing.Size(120, 34)
    $btnDiscard.add_Click({ $script:DirtyChoice = 'discard'; $script:DirtyDlg.Close() })

    $btnKeep = New-Object System.Windows.Forms.Button
    $btnKeep.Text = "带着修改直接$Verb"
    $btnKeep.Location = New-Object System.Drawing.Point(308, 272)
    $btnKeep.Size = New-Object System.Drawing.Size(150, 34)
    $btnKeep.add_Click({ $script:DirtyChoice = 'keep'; $script:DirtyDlg.Close() })

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = '取消'
    $btnCancel.Location = New-Object System.Drawing.Point(466, 272)
    $btnCancel.Size = New-Object System.Drawing.Size(82, 34)
    $btnCancel.add_Click({ $script:DirtyChoice = 'cancel'; $script:DirtyDlg.Close() })

    $dlg.Controls.AddRange(@($tip, $list, $btnStash, $btnDiscard, $btnKeep, $btnCancel))
    [void]$dlg.ShowDialog($form)
    return $script:DirtyChoice
}

# 确保分支关联了 origin 同名分支（单分支克隆时期建的本地分支没有上游，pull 会报
# "no tracking information"），没有就自动补上。返回 $true/$false
function Ensure-Upstream {
    param([string]$Repo, [string]$Name, [string]$Branch)
    $null = Invoke-Git $Repo @('rev-parse', '--abbrev-ref', '@{u}')
    if ($script:GitExit -eq 0) { return $true }
    Add-Log "[$Name] 本地分支 $Branch 没关联远程分支，自动关联 origin/$Branch ..."
    $out = Invoke-Git $Repo @('branch', "--set-upstream-to=origin/$Branch", $Branch)
    if ($out) { Add-Log $out }
    if ($script:GitExit -ne 0) { Add-Log '!! 关联失败：origin 上可能没有同名分支'; return $false }
    return $true
}

# 恢复拉取前自动暂存的本地修改
function Restore-Stash {
    param([string]$Repo, [string]$Name)
    Add-Log "[$Name] git stash pop（恢复刚才暂存的本地修改）..."
    $out = Invoke-Git $Repo @('stash', 'pop')
    if ($out) { Add-Log $out }
    if ($script:GitExit -eq 0) {
        Add-Log "[$Name] √ 本地修改已恢复"
    } else {
        Add-Log '!! 恢复暂存时有冲突：按上面提示解决冲突；修改仍保存在 stash 里（git stash list 可查），解决后需手动 git stash drop 清理该条目'
    }
}

# 统一处理未提交修改：干净/处理完返回 'clean'，暂存了返回 'stashed'，用户取消或失败返回 'abort'
function Resolve-Dirty {
    param([string]$Repo, [string]$Name, [string]$Target, [string]$Verb)
    $dirty = Invoke-Git $Repo @('status', '--porcelain')
    if (-not $dirty) { return 'clean' }
    switch (Show-DirtyDialog $Name $dirty $Target $Verb) {
        'cancel' { Add-Log "[$Name] 已取消"; return 'abort' }
        'stash' {
            $msg = 'pull-ui 自动暂存 {0:yyyy-MM-dd HH:mm:ss}' -f (Get-Date)
            Add-Log "[$Name] git stash push -u（含新增文件一起暂存）..."
            $out = Invoke-Git $Repo @('stash', 'push', '-u', '-m', $msg)
            if ($out) { Add-Log $out }
            if ($script:GitExit -ne 0) { Add-Log '!! 暂存失败，已中止'; return 'abort' }
            return 'stashed'
        }
        'discard' {
            $ans = [System.Windows.Forms.MessageBox]::Show(
                "确定丢弃「$Name」的全部本地修改？此操作不可恢复！`r`n（新增的未跟踪文件不会被删除）",
                '再次确认', 'YesNo', 'Warning')
            if ($ans -ne 'Yes') { Add-Log "[$Name] 已取消"; return 'abort' }
            Add-Log "[$Name] git reset --hard ..."
            $out = Invoke-Git $Repo @('reset', '--hard')
            if ($out) { Add-Log $out }
            if ($script:GitExit -ne 0) { Add-Log '!! 放弃修改失败，已中止'; return 'abort' }
            return 'clean'
        }
        'keep' { Add-Log "[$Name] 带着本地修改继续（有冲突时 git 会自己拦下来）"; return 'clean' }
    }
    return 'abort'
}

# 只切换分支，不拉远端代码
function Invoke-Switch {
    $repo = Get-SelectedRepo
    if (-not $repo) { return }
    $target = Get-SelectedBranch
    if (-not $target) { Add-Log '!! 请先在左边选择一个分支'; return }
    $name = $projectBox.SelectedItem
    $form.UseWaitCursor = $true
    $btnSwitch.Enabled = $false
    try {
        $current = Invoke-Git $repo @('rev-parse', '--abbrev-ref', 'HEAD')
        if ($target -eq $current) { Add-Log "[$name] 已经在 $target 上，不用切"; return }

        $state = Resolve-Dirty $repo $name $target '切换'
        if ($state -eq 'abort') { return }
        $stashed = ($state -eq 'stashed')

        Add-Log "[$name] git switch $target ..."
        $out = Invoke-Git $repo @('switch', $target)
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) {
            Add-Log '!! 切换失败'
            if ($stashed) { Restore-Stash $repo $name }
            return
        }
        $lblCurrent.Text = "当前分支：$target"
        $script:CurrentBranch = $target
        if ($stashed) { Restore-Stash $repo $name }
        Add-Log "[$name] √ 已切换到 $target（只切换、没拉代码，要最新代码再点「拉取所选分支」）"
        Apply-BranchFilter
    } finally {
        $form.UseWaitCursor = $false
        $btnSwitch.Enabled = $true
    }
}

# 把文本喂给配置的 AI CLI（stdin=内容，{PROMPT}=提示词），返回回复；CLI 不可用/失败返回 $null
function Invoke-AIText {
    param([string]$Text, [string]$Prompt)
    $cli = $script:Config.aiCli
    if (-not $cli -or -not (Get-Command $cli -ErrorAction SilentlyContinue)) { return $null }
    $cliArgs = @($script:Config.aiArgs | ForEach-Object { "$_".Replace('{PROMPT}', $Prompt) })
    if ($Text.Length -gt 60000) { $Text = $Text.Substring(0, 60000) + "`n...(内容过长已截断)" }
    $out = $Text | & $cli @cliArgs 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -ne 0) { return $null }
    ($out -join "`r`n").Trim()
}

# 把当前改动（status + diff）喂给 AI
function Invoke-AI {
    param([string]$Repo, [string]$Prompt)
    $lines = @('== git status ==')
    $lines += & git -C $Repo status --porcelain 2>&1 | ForEach-Object { "$_" }
    $lines += '== git diff HEAD =='
    $lines += & git -C $Repo diff HEAD 2>&1 | ForEach-Object { "$_" }
    Invoke-AIText ($lines -join "`n") $Prompt
}

# 提示词：可在 pull-ui.config.json 里用 aiPromptGen / aiPromptCheck 覆盖
$script:AIPromptGen = if ($script:Config.PSObject.Properties['aiPromptGen'] -and $script:Config.aiPromptGen) { $script:Config.aiPromptGen } else {
    '下面是一次 git 提交前的 status 和 diff。请用中文写提交信息：第一行不超过50字，格式「模块: 概括改动」；改动点多时可换行补最多3条要点。只输出提交信息本身，不要解释、不要 markdown 代码块。' }
$script:AIPromptCheck = if ($script:Config.PSObject.Properties['aiPromptCheck'] -and $script:Config.aiPromptCheck) { $script:Config.aiPromptCheck } else {
    '下面是一次 git 提交前的 status 和 diff。请检查：1) 调试残留（console.log、fmt.Println、临时注释、[本地调试临时] 标记）；2) 不该提交的文件（配置文件、日志、编译产物、node_modules）；3) 明显的代码问题。用中文简短列出发现和对应文件，没问题就只说「未发现明显问题」。' }
$script:AIPromptResolve = if ($script:Config.PSObject.Properties['aiPromptResolve'] -and $script:Config.aiPromptResolve) { $script:Config.aiPromptResolve } else {
    '下面是一个产生 git 合并冲突的文件完整内容。<<<<<<< 到 ======= 之间是「{OURS}」分支的版本，======= 到 >>>>>>> 之间是「{THEIRS}」分支的版本。请理解两边改动的意图，把每个冲突块合并成正确的最终代码，输出整个文件的最终内容。只输出文件内容本身，不要解释、不要 markdown 代码块围栏。' }

# 取单个文件的改动内容（工作区 vs HEAD），入参是 git status --porcelain 的一行
function Get-FileDiff {
    param([string]$Repo, [string]$PorcelainLine)
    $status = $PorcelainLine.Substring(0, 2)
    $path = $PorcelainLine.Substring(3)
    if ($path -match ' -> ') { $path = ($path -split ' -> ')[-1] }
    $path = $path.Trim('"')
    if ($status -eq '??') {
        # 未跟踪的新文件：git diff 看不到，直接读内容整个当新增展示
        $full = Join-Path $Repo $path
        if (-not (Test-Path $full)) { return @("(文件不存在: $path)") }
        if ((Get-Item $full).Length -gt 2MB) { return @("(新文件超过 2MB，不显示内容: $path)") }
        if ($path -match '\.(exe|dll|png|jpg|jpeg|gif|ico|zip|7z|gz|pdf|woff2?|ttf)$') { return @("(二进制新文件: $path)") }
        $content = @(Get-Content $full -ErrorAction SilentlyContinue)
        if ($content.Count -eq 0) { return @("+++ 新文件: $path", '(空文件)') }
        return @("+++ 新文件: $path") + @($content | ForEach-Object { "+$_" })
    }
    $out = @(& git -C $Repo diff HEAD -- $path 2>&1 | ForEach-Object { "$_" })
    if ($out.Count -eq 0) { return @('(没有内容差异，可能只是文件权限/换行符变化)') }
    return $out
}

# diff 着色弹窗：+绿 -红 @@蓝 头部灰
function Show-DiffDialog {
    param([string]$Title, [string[]]$Lines)
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = $Title
    $dlg.ClientSize = New-Object System.Drawing.Size(860, 560)
    $dlg.StartPosition = 'CenterParent'
    $dlg.MinimizeBox = $false
    $dlg.Font = $form.Font

    $rtb = New-Object System.Windows.Forms.RichTextBox
    $rtb.ReadOnly = $true
    $rtb.DetectUrls = $false
    $rtb.WordWrap = $false
    $rtb.ScrollBars = 'Both'
    $rtb.Font = New-Object System.Drawing.Font('Consolas', 9)
    $rtb.BackColor = [System.Drawing.Color]::White
    $rtb.Location = New-Object System.Drawing.Point(12, 12)
    $rtb.Size = New-Object System.Drawing.Size(836, 498)
    $rtb.Anchor = 'Top,Bottom,Left,Right'

    $max = 4000
    $shown = if ($Lines.Count -gt $max) { $Lines[0..($max - 1)] } else { $Lines }
    foreach ($line in $shown) {
        $color = [System.Drawing.Color]::Black
        if ($line -match '^(diff --git|index |--- |\+\+\+ )') { $color = [System.Drawing.Color]::Gray }
        elseif ($line -match '^@@') { $color = [System.Drawing.Color]::SteelBlue }
        elseif ($line -match '^\+') { $color = [System.Drawing.Color]::FromArgb(0, 128, 0) }
        elseif ($line -match '^-') { $color = [System.Drawing.Color]::Firebrick }
        $rtb.SelectionStart = $rtb.TextLength
        $rtb.SelectionColor = $color
        $rtb.AppendText($line + "`r`n")
    }
    if ($Lines.Count -gt $max) {
        $rtb.SelectionColor = [System.Drawing.Color]::Gray
        $rtb.AppendText("...(共 $($Lines.Count) 行，已截断显示前 $max 行)")
    }
    $rtb.SelectionStart = 0
    $rtb.ScrollToCaret()

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = '关闭'
    $ok.Location = New-Object System.Drawing.Point(766, 520)
    $ok.Size = New-Object System.Drawing.Size(82, 30)
    $ok.Anchor = 'Bottom,Right'
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.AddRange(@($rtb, $ok))
    [void]$dlg.ShowDialog($form)
}

# 只读文本弹窗（展示 AI 检查结果等）
function Show-TextDialog {
    param([string]$Title, [string]$Text)
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = $Title
    $dlg.ClientSize = New-Object System.Drawing.Size(640, 440)
    $dlg.StartPosition = 'CenterParent'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = $form.Font
    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.ReadOnly = $true
    $box.ScrollBars = 'Both'
    $box.WordWrap = $true
    $box.Font = New-Object System.Drawing.Font('Consolas', 9)
    $box.Location = New-Object System.Drawing.Point(12, 12)
    $box.Size = New-Object System.Drawing.Size(616, 378)
    $box.Anchor = 'Top,Bottom,Left,Right'
    $box.Text = $Text
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = '关闭'
    $ok.Location = New-Object System.Drawing.Point(546, 400)
    $ok.Size = New-Object System.Drawing.Size(82, 30)
    $ok.Anchor = 'Bottom,Right'
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.AddRange(@($box, $ok))
    [void]$dlg.ShowDialog($form)
}

# 提交弹窗（合并前置提交、独立提交共用），返回提交信息文本；取消返回 $null
function Show-CommitDialog {
    param([string]$Name, [string]$Dirty, [string]$Repo)
    $script:CommitMsg = $null
    $script:CommitRepo = $Repo

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "「$Name」提交本地修改"
    $dlg.ClientSize = New-Object System.Drawing.Size(560, 430)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = $form.Font
    $script:CommitDlg = $dlg

    $tip = New-Object System.Windows.Forms.Label
    $tip.Text = '将提交以下改动（git add -A 全部带上；双击文件查看改动对比）：'
    $tip.AutoSize = $true
    $tip.Location = New-Object System.Drawing.Point(12, 12)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Font = New-Object System.Drawing.Font('Consolas', 9)
    $list.Location = New-Object System.Drawing.Point(12, 40)
    $list.Size = New-Object System.Drawing.Size(536, 180)
    $list.IntegralHeight = $false
    $list.HorizontalScrollbar = $true
    foreach ($ln in ($Dirty -split "`r`n" | Where-Object { $_ })) { [void]$list.Items.Add($ln) }
    $script:CommitFileList = $list
    $list.add_DoubleClick({
        if ($script:CommitFileList.SelectedIndex -lt 0) { return }
        $ln = $script:CommitFileList.SelectedItem.ToString()
        $script:CommitDlg.UseWaitCursor = $true
        try {
            Show-DiffDialog $ln (Get-FileDiff $script:CommitRepo $ln)
        } finally {
            $script:CommitDlg.UseWaitCursor = $false
        }
    })

    $lblMsg = New-Object System.Windows.Forms.Label
    $lblMsg.Text = '提交信息（必填，可点右边 AI 生成再手改）：'
    $lblMsg.AutoSize = $true
    $lblMsg.Location = New-Object System.Drawing.Point(12, 232)

    $msgBox = New-Object System.Windows.Forms.TextBox
    $msgBox.Multiline = $true
    $msgBox.ScrollBars = 'Vertical'
    $msgBox.Location = New-Object System.Drawing.Point(12, 256)
    $msgBox.Size = New-Object System.Drawing.Size(536, 80)
    $script:CommitMsgBox = $msgBox

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = '提交'
    $btnOk.Location = New-Object System.Drawing.Point(12, 350)
    $btnOk.Size = New-Object System.Drawing.Size(120, 34)
    $btnOk.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnOk.add_Click({
        if (-not $script:CommitMsgBox.Text.Trim()) {
            [void][System.Windows.Forms.MessageBox]::Show('提交信息不能为空（可点「AI 生成」）', '提示', 'OK', 'Warning')
            return
        }
        $script:CommitMsg = $script:CommitMsgBox.Text.Trim()
        $script:CommitDlg.Close()
    })

    $btnAIGen = New-Object System.Windows.Forms.Button
    $btnAIGen.Text = 'AI 生成提交信息'
    $btnAIGen.Location = New-Object System.Drawing.Point(140, 350)
    $btnAIGen.Size = New-Object System.Drawing.Size(140, 34)
    $script:CommitBtnAIGen = $btnAIGen
    $btnAIGen.add_Click({
        $script:CommitDlg.UseWaitCursor = $true
        $script:CommitBtnAIGen.Enabled = $false
        $script:CommitBtnAIGen.Text = '生成中...'
        try {
            $r = Invoke-AI $script:CommitRepo $script:AIPromptGen
            if ($r) { $script:CommitMsgBox.Text = $r }
            else { [void][System.Windows.Forms.MessageBox]::Show('AI 生成失败：确认 claude CLI 可用（终端跑 claude -p 测试）', '提示', 'OK', 'Warning') }
        } finally {
            $script:CommitDlg.UseWaitCursor = $false
            $script:CommitBtnAIGen.Enabled = $true
            $script:CommitBtnAIGen.Text = 'AI 生成提交信息'
        }
    })

    $btnAICheck = New-Object System.Windows.Forms.Button
    $btnAICheck.Text = 'AI 检查改动'
    $btnAICheck.Location = New-Object System.Drawing.Point(288, 350)
    $btnAICheck.Size = New-Object System.Drawing.Size(120, 34)
    $script:CommitBtnAICheck = $btnAICheck
    $btnAICheck.add_Click({
        $script:CommitDlg.UseWaitCursor = $true
        $script:CommitBtnAICheck.Enabled = $false
        $script:CommitBtnAICheck.Text = '检查中...'
        try {
            $r = Invoke-AI $script:CommitRepo $script:AIPromptCheck
            if ($r) { Show-TextDialog 'AI 检查结果（提交前把问题处理掉）' $r }
            else { [void][System.Windows.Forms.MessageBox]::Show('AI 检查失败：确认 claude CLI 可用', '提示', 'OK', 'Warning') }
        } finally {
            $script:CommitDlg.UseWaitCursor = $false
            $script:CommitBtnAICheck.Enabled = $true
            $script:CommitBtnAICheck.Text = 'AI 检查改动'
        }
    })

    if (-not $script:AIAvailable) {
        $btnAIGen.Enabled = $false
        $btnAICheck.Enabled = $false
        $btnAIGen.Text = 'AI 不可用'
        $btnAICheck.Text = 'AI 不可用'
    }

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = '取消'
    $btnCancel.Location = New-Object System.Drawing.Point(466, 350)
    $btnCancel.Size = New-Object System.Drawing.Size(82, 34)
    $btnCancel.add_Click({ $script:CommitDlg.Close() })

    $dlg.Controls.AddRange(@($tip, $list, $lblMsg, $msgBox, $btnOk, $btnAIGen, $btnAICheck, $btnCancel))
    [void]$dlg.ShowDialog($form)
    return $script:CommitMsg
}

# 合并前预览确认弹窗：列出将带入的提交和文件改动，返回 $true/$false
# CmdText 自定义"将执行的命令"文本；BigWarn=$false 时不做"方向反了"大提交量警告（同步场景大量提交是正常的）
function Show-MergeConfirm {
    param([string]$Name, [string]$Source, [string]$Target, [string]$Commits, [string]$FileStat,
          [string]$CmdText = '', [bool]$BigWarn = $true)
    $script:MergeOk = $false

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = '确认合并'
    $dlg.ClientSize = New-Object System.Drawing.Size(640, 470)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = $form.Font
    $script:MergeDlg = $dlg

    $count = @($Commits -split "`r`n" | Where-Object { $_ }).Count
    $tip = New-Object System.Windows.Forms.Label
    $tip.Text = "「$Name」：把 $Source 合并到 $Target（共 $count 个提交）。请核对将执行的命令和带入的内容：`r`n（有冲突会自动 merge --abort 回退、不会留残局；push 前还会单独确认一次）"
    if ($BigWarn -and $count -gt 50) {
        $tip.Text += "`r`n⚠ 提交数量异常大！合并方向是「当前分支 → 所选分支」，请确认没搞反：真要把 $Source 的 $count 个提交灌进 $Target 吗？"
        $tip.ForeColor = [System.Drawing.Color]::Firebrick
    }
    $tip.AutoSize = $true
    $tip.Location = New-Object System.Drawing.Point(12, 12)

    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.ReadOnly = $true
    $box.ScrollBars = 'Both'
    $box.WordWrap = $false
    $box.Font = New-Object System.Drawing.Font('Consolas', 9)
    $box.Location = New-Object System.Drawing.Point(12, 80)
    $box.Size = New-Object System.Drawing.Size(616, 324)
    $cmdLines = if ($CmdText) { @($CmdText -split "`r`n") } else { @(
        "git switch $Target",
        'git pull',
        "git merge $Source",
        "（成功后弹窗确认是否 git push；出冲突则 git merge --abort 并切回 $Source）"
    ) }
    $box.Text = ((@('== 点「执行合并」后将依次执行 ==') + $cmdLines + @(
        '',
        '== 将带入的提交 ==',
        $Commits,
        '',
        '== 涉及的文件 ==',
        $FileStat
    )) -join "`r`n")

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = '执行合并'
    $btnOk.Location = New-Object System.Drawing.Point(12, 416)
    $btnOk.Size = New-Object System.Drawing.Size(160, 34)
    $btnOk.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnOk.add_Click({ $script:MergeOk = $true; $script:MergeDlg.Close() })

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = '取消'
    $btnCancel.Location = New-Object System.Drawing.Point(546, 416)
    $btnCancel.Size = New-Object System.Drawing.Size(82, 34)
    $btnCancel.add_Click({ $script:MergeDlg.Close() })

    $dlg.Controls.AddRange(@($tip, $box, $btnOk, $btnCancel))
    [void]$dlg.ShowDialog($form)
    return $script:MergeOk
}

# 提交并推送当前分支（不切分支、不合并）
function Invoke-CommitPush {
    $repo = Get-SelectedRepo
    if (-not $repo) { return }
    $name = $projectBox.SelectedItem
    $form.UseWaitCursor = $true
    $btnCommit.Enabled = $false
    try {
        $current = Invoke-Git $repo @('rev-parse', '--abbrev-ref', 'HEAD')

        # ① 有改动就弹提交框（AI 生成/检查都在框里）
        $dirty = Invoke-Git $repo @('status', '--porcelain')
        if ($dirty) {
            $msg = Show-CommitDialog $name $dirty $repo
            if (-not $msg) { Add-Log "[$name] 已取消"; return }
            Add-Log "[$name] git add -A && git commit ..."
            $out = Invoke-Git $repo @('add', '-A')
            if ($out) { Add-Log $out }
            $out = Invoke-Git $repo @('commit', '-m', $msg)
            if ($out) { Add-Log $out }
            if ($script:GitExit -ne 0) { Add-Log '!! 提交失败，已中止'; return }
            Add-Log "[$name] √ 已提交到本地 $current"
        } else {
            Add-Log "[$name] 工作区干净，没有要提交的新改动"
        }

        # ② 看有没有待推送的提交（分支可能还没有远端对应分支）
        $upstream = Invoke-Git $repo @('rev-parse', '--abbrev-ref', '@{u}')
        $hasUpstream = ($script:GitExit -eq 0)
        if ($hasUpstream) {
            $ahead = Invoke-Git $repo @('log', '@{u}..HEAD', '--oneline')
            if (-not $ahead) { Add-Log "[$name] 没有待推送的提交，$upstream 已是最新"; return }
            $pushTip = "将执行 git push（推到 $upstream）"
        } else {
            $ahead = Invoke-Git $repo @('log', '--oneline', '-10')
            $pushTip = "远端还没有 $current 分支，将执行 git push -u origin $current 新建"
        }

        # ③ 推送确认
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "待推送的提交：`r`n`r`n$ahead`r`n`r`n$pushTip，确认推送？`r`n（选否则提交只留在本地，之后可再点本按钮推送）",
            '推送确认', 'YesNo', 'Question')
        if ($ans -ne 'Yes') { Add-Log "[$name] 未推送（提交已在本地 $current）"; return }
        Add-Log "[$name] git push ..."
        $out = if ($hasUpstream) { Invoke-Git $repo @('push') } else { Invoke-Git $repo @('push', '-u', 'origin', $current) }
        if ($out) { Add-Log $out }
        if ($script:GitExit -eq 0) { Add-Log "[$name] √ 推送完成（$current）" }
        else { Add-Log '!! 推送失败：若提示落后远端，先点「拉取所选分支」更新再推' }
    } finally {
        $form.UseWaitCursor = $false
        $btnCommit.Enabled = $true
    }
}

# 同步：把所选分支(origin/xxx)合并进当前分支，不切分支。长期开发分支定期从目标分支拿新代码用
function Invoke-SyncMerge {
    $repo = Get-SelectedRepo
    if (-not $repo) { return }
    $srcBranch = Get-SelectedBranch
    if (-not $srcBranch) { Add-Log '!! 先在左边选择要合并进来的分支'; return }
    $name = $projectBox.SelectedItem
    $current = Invoke-Git $repo @('rev-parse', '--abbrev-ref', 'HEAD')
    if ($srcBranch -eq $current) { Add-Log '!! 所选分支就是当前分支，不用同步'; return }
    $form.UseWaitCursor = $true
    try {
        Add-Log "[$name] git fetch --prune ..."
        $out = Invoke-Git $repo @('fetch', '--prune')
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) { Add-Log '!! fetch 失败，已中止（检查网络/VPN）'; return }
        $script:LastFetch[$name] = Get-Date
        $commits = Invoke-Git $repo @('log', "HEAD..origin/$srcBranch", '--oneline')
        if (-not $commits) { Add-Log "[$name] origin/$srcBranch 没有 $current 缺的新提交，不需要同步"; return }
        $stat = Invoke-Git $repo @('diff', "HEAD...origin/$srcBranch", '--stat')
        $cmd = "git merge origin/$srcBranch   （在 $current 上直接合并，不切分支）`r`n（出冲突则 git merge --abort 回退，当前分支不受影响）"
        if (-not (Show-MergeConfirm $name "origin/$srcBranch" $current $commits $stat $cmd $false)) { Add-Log "[$name] 已取消"; return }

        $state = Resolve-Dirty $repo $name $current '同步'
        if ($state -eq 'abort') { return }
        $stashed = ($state -eq 'stashed')

        Add-Log "[$name] git merge origin/$srcBranch ..."
        $out = Invoke-Git $repo @('merge', "origin/$srcBranch")
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) {
            if ($out -notmatch 'CONFLICT') {
                Add-Log '!! 同步失败（非冲突原因），已回退'
                $null = Invoke-Git $repo @('merge', '--abort')
                if ($stashed) { Restore-Stash $repo $name }
                return
            }
            Add-Log "!! 同步产生冲突，弹出处理窗（绿=$current / 蓝=origin/$srcBranch）"
            if ((Show-ConflictDialog $repo $name $current "origin/$srcBranch") -ne 'resolved') {
                Add-Log "[$name] 已放弃同步并回退"
                if ($stashed) { Restore-Stash $repo $name }
                return
            }
            Add-Log "[$name] √ 冲突已解决，同步合并提交完成"
        }
        if ($stashed) { Restore-Stash $repo $name }
        Add-Log "[$name] √ 已把 origin/$srcBranch 同步进 $current（本地）。想推到远端备份就点「提交 / 推送当前分支」"
    } finally {
        $form.UseWaitCursor = $false
    }
}

# ---------- 暂存区(stash)管理 ----------
function Refresh-StashList {
    $script:StashList.Items.Clear()
    $out = Invoke-Git $script:StashRepo @('stash', 'list')
    foreach ($ln in ($out -split "`r`n" | Where-Object { $_ })) { [void]$script:StashList.Items.Add($ln) }
}

function Get-SelectedStashRef {
    if ($script:StashList.SelectedIndex -lt 0) { return $null }
    ($script:StashList.SelectedItem.ToString() -split ': ')[0]
}

function Show-StashDialog {
    $repo = Get-SelectedRepo
    if (-not $repo) { return }
    $script:StashRepo = $repo
    $name = $projectBox.SelectedItem

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "「$name」暂存区（stash）——工具自动暂存失败时改动会留在这里"
    $dlg.ClientSize = New-Object System.Drawing.Size(680, 400)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = $form.Font
    $script:StashDlg = $dlg

    $list = New-Object System.Windows.Forms.ListBox
    $list.Font = New-Object System.Drawing.Font('Consolas', 9)
    $list.Location = New-Object System.Drawing.Point(12, 12)
    $list.Size = New-Object System.Drawing.Size(656, 310)
    $list.IntegralHeight = $false
    $list.HorizontalScrollbar = $true
    $script:StashList = $list
    $list.add_DoubleClick({
        $ref = Get-SelectedStashRef
        if (-not $ref) { return }
        $lines = @((Invoke-Git $script:StashRepo @('stash', 'show', '-p', $ref)) -split "`r`n")
        Show-DiffDialog "$ref 的改动内容" $lines
    })

    $btnShow = New-Object System.Windows.Forms.Button
    $btnShow.Text = '查看改动'
    $btnShow.Location = New-Object System.Drawing.Point(12, 334)
    $btnShow.Size = New-Object System.Drawing.Size(110, 30)
    $btnShow.add_Click({
        $ref = Get-SelectedStashRef
        if (-not $ref) { return }
        $lines = @((Invoke-Git $script:StashRepo @('stash', 'show', '-p', $ref)) -split "`r`n")
        Show-DiffDialog "$ref 的改动内容" $lines
    })

    $btnPop = New-Object System.Windows.Forms.Button
    $btnPop.Text = '恢复到工作区(pop)'
    $btnPop.Location = New-Object System.Drawing.Point(130, 334)
    $btnPop.Size = New-Object System.Drawing.Size(150, 30)
    $btnPop.add_Click({
        $ref = Get-SelectedStashRef
        if (-not $ref) { return }
        Add-Log "git stash pop $ref ..."
        $out = Invoke-Git $script:StashRepo @('stash', 'pop', $ref)
        if ($out) { Add-Log $out }
        if ($script:GitExit -eq 0) { Add-Log '√ 已恢复到工作区' }
        else { Add-Log '!! 恢复有冲突：按提示处理，该 stash 条目仍保留' }
        Refresh-StashList
    })

    $btnDrop = New-Object System.Windows.Forms.Button
    $btnDrop.Text = '删除'
    $btnDrop.ForeColor = [System.Drawing.Color]::Firebrick
    $btnDrop.Location = New-Object System.Drawing.Point(288, 334)
    $btnDrop.Size = New-Object System.Drawing.Size(80, 30)
    $btnDrop.add_Click({
        $ref = Get-SelectedStashRef
        if (-not $ref) { return }
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "确定删除 $ref ？里面的改动会永久丢失！`r`n（不确定内容就先「查看改动」）",
            '再次确认', 'YesNo', 'Warning')
        if ($ans -ne 'Yes') { return }
        $out = Invoke-Git $script:StashRepo @('stash', 'drop', $ref)
        if ($out) { Add-Log $out }
        Refresh-StashList
    })

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = '关闭'
    $btnClose.Location = New-Object System.Drawing.Point(586, 334)
    $btnClose.Size = New-Object System.Drawing.Size(82, 30)
    $btnClose.add_Click({ $script:StashDlg.Close() })

    $dlg.Controls.AddRange(@($list, $btnShow, $btnPop, $btnDrop, $btnClose))
    Refresh-StashList
    if ($list.Items.Count -eq 0) { [void]$list.Items.Add('（暂存区是空的）') }
    [void]$dlg.ShowDialog($form)
}

# ---------- 冲突处理窗 ----------
function Get-ConflictFiles {
    param([string]$Repo)
    @((Invoke-Git $Repo @('diff', '--name-only', '--diff-filter=U')) -split "`r`n" | Where-Object { $_ })
}

function Short-Branch([string]$B) {
    if ($B.Length -gt 16) { '…' + $B.Substring($B.Length - 15) } else { $B }
}

# 把 diff 文本按 +绿 -红 @@蓝 着色写进指定 RichTextBox
function Write-ColoredDiff {
    param($Rtb, [string[]]$Lines)
    $n = 0
    foreach ($line in $Lines) {
        $n++
        if ($n -gt 4000) { break }
        $color = [System.Drawing.Color]::Black
        if ($line -match '^(diff --git|index |--- |\+\+\+ )') { $color = [System.Drawing.Color]::Gray }
        elseif ($line -match '^@@') { $color = [System.Drawing.Color]::SteelBlue }
        elseif ($line -match '^\+') { $color = [System.Drawing.Color]::FromArgb(0, 128, 0) }
        elseif ($line -match '^-') { $color = [System.Drawing.Color]::Firebrick }
        $Rtb.SelectionStart = $Rtb.TextLength
        $Rtb.SelectionColor = $color
        $Rtb.AppendText($line + "`r`n")
    }
    if ($Lines.Count -gt 4000) { $Rtb.AppendText("...(共 $($Lines.Count) 行，截断显示)") }
}

# 显示选中文件：未解决 → 冲突标记着色（绿=ours 蓝=theirs）；已解决(√) → 最终改动 diff
function Show-ConflictFile {
    $item = $script:CfList.SelectedItem
    $rtb = $script:CfView
    $rtb.Clear()
    if (-not $item -or "$item" -like '（*') { return }

    if ("$item" -like '√ *') {
        # 已解决：显示这个文件相对当前分支(ours)的最终改动，供最后确认
        $file = "$item".Substring(2)
        $rtb.SelectionColor = [System.Drawing.Color]::Gray
        $rtb.AppendText("== $file 已解决。以下是它进入合并提交的最终改动（相对 $($script:CfOurs)）==`r`n")
        $diff = @((Invoke-Git $script:CfRepo @('diff', '--cached', '--', $file)) -split "`r`n")
        if (-not ($diff | Where-Object { $_ })) {
            $rtb.AppendText('(和当前分支没有差异——解决时选择了 ours 版本)')
        } else {
            Write-ColoredDiff $rtb $diff
        }
        $rtb.SelectionStart = 0
        $rtb.ScrollToCaret()
        return
    }

    $file = $item
    $full = Join-Path $script:CfRepo $file
    if (-not (Test-Path $full)) { $rtb.Text = "(文件不存在，可能是删除/改名冲突: $file)"; return }
    $lines = @(Get-Content $full)
    $zone = ''
    $n = 0
    foreach ($line in $lines) {
        $n++
        if ($n -gt 4000) { break }
        $color = [System.Drawing.Color]::Black
        if ($line -match '^<{7}') { $zone = 'ours'; $color = [System.Drawing.Color]::DarkGreen }
        elseif ($line -match '^={7}$') { $zone = 'theirs'; $color = [System.Drawing.Color]::Gray }
        elseif ($line -match '^>{7}') { $zone = ''; $color = [System.Drawing.Color]::DarkBlue }
        elseif ($zone -eq 'ours') { $color = [System.Drawing.Color]::FromArgb(0, 128, 0) }
        elseif ($zone -eq 'theirs') { $color = [System.Drawing.Color]::SteelBlue }
        $rtb.SelectionStart = $rtb.TextLength
        $rtb.SelectionColor = $color
        $rtb.AppendText($line + "`r`n")
    }
    if ($lines.Count -gt 4000) { $rtb.AppendText("...(共 $($lines.Count) 行，截断显示)") }
    $rtb.SelectionStart = 0
    $rtb.ScrollToCaret()
}

function Refresh-ConflictList {
    $script:CfList.Items.Clear()
    $files = Get-ConflictFiles $script:CfRepo
    foreach ($f in $files) { [void]$script:CfList.Items.Add($f) }
    # 本次合并里已解决的文件保留在列表里打 √，点击可查看最终改动
    $resolved = @($script:CfAllFiles | Where-Object { $files -notcontains $_ })
    foreach ($f in $resolved) { [void]$script:CfList.Items.Add("√ $f") }
    if ($files.Count -eq 0) {
        [void]$script:CfList.Items.Add('（全部解决：点 √ 文件或「查看全部最终改动」确认，再完成合并提交）')
        $script:CfBtnDone.Enabled = $true
        if ($resolved.Count -gt 0) { $script:CfList.SelectedIndex = 0 } else { $script:CfView.Clear() }
    } else {
        $script:CfBtnDone.Enabled = $false
        $script:CfList.SelectedIndex = 0
    }
}

# 整文件取某一边：Side=ours/theirs，Files=文件列表
function Resolve-ConflictSide {
    param([string]$Side, [string[]]$Files)
    foreach ($f in $Files) {
        Add-Log "git checkout --$Side -- $f"
        $out = Invoke-Git $script:CfRepo @('checkout', "--$Side", '--', $f)
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) { Add-Log "!! $f 取 $Side 失败（可能是删除/改名冲突），请手动处理"; continue }
        $null = Invoke-Git $script:CfRepo @('add', '--', $f)
    }
    Refresh-ConflictList
}

# AI 结果预览弹窗，返回 $true=应用
function Show-ApplyDialog {
    param([string]$Title, [string]$Text)
    $script:ApplyOk = $false
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = $Title
    $dlg.ClientSize = New-Object System.Drawing.Size(860, 560)
    $dlg.StartPosition = 'CenterParent'
    $dlg.MinimizeBox = $false
    $dlg.Font = $form.Font
    $script:ApplyDlg = $dlg
    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.ReadOnly = $true
    $box.ScrollBars = 'Both'
    $box.WordWrap = $false
    $box.Font = New-Object System.Drawing.Font('Consolas', 9)
    $box.Location = New-Object System.Drawing.Point(12, 12)
    $box.Size = New-Object System.Drawing.Size(836, 498)
    $box.Anchor = 'Top,Bottom,Left,Right'
    $box.Text = $Text
    $btnApply = New-Object System.Windows.Forms.Button
    $btnApply.Text = '应用到文件'
    $btnApply.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnApply.Location = New-Object System.Drawing.Point(12, 520)
    $btnApply.Size = New-Object System.Drawing.Size(130, 30)
    $btnApply.Anchor = 'Bottom,Left'
    $btnApply.add_Click({ $script:ApplyOk = $true; $script:ApplyDlg.Close() })
    $btnNo = New-Object System.Windows.Forms.Button
    $btnNo.Text = '取消'
    $btnNo.Location = New-Object System.Drawing.Point(766, 520)
    $btnNo.Size = New-Object System.Drawing.Size(82, 30)
    $btnNo.Anchor = 'Bottom,Right'
    $btnNo.add_Click({ $script:ApplyDlg.Close() })
    $dlg.Controls.AddRange(@($box, $btnApply, $btnNo))
    [void]$dlg.ShowDialog($form)
    return $script:ApplyOk
}

# AI 分析选中的冲突文件，给出最终代码；预览确认后写回并 git add
function Invoke-AIResolveFile {
    $file = $script:CfList.SelectedItem
    if (-not $file -or "$file" -like '（*') { return }
    $full = Join-Path $script:CfRepo $file
    if (-not (Test-Path $full)) { return }
    $raw = Get-Content $full -Raw
    if ($raw.Length -gt 60000) {
        [void][System.Windows.Forms.MessageBox]::Show('文件超过 6 万字符，AI 处理不了，请用整文件二选一或手动解决', '提示', 'OK', 'Warning')
        return
    }
    $prompt = $script:AIPromptResolve.Replace('{OURS}', $script:CfOurs).Replace('{THEIRS}', $script:CfTheirs)
    $script:CfDlg.UseWaitCursor = $true
    $script:CfBtnAI.Enabled = $false
    $script:CfBtnAI.Text = 'AI 分析中...'
    try {
        $r = Invoke-AIText $raw $prompt
        if (-not $r) {
            [void][System.Windows.Forms.MessageBox]::Show('AI 调用失败（检查左上角 AI 状态标志）', '提示', 'OK', 'Warning')
            return
        }
        # 剥掉 AI 可能加的 markdown 围栏
        $lines = @($r -split "`r`n")
        if ($lines.Count -gt 2 -and $lines[0] -match '^```') { $lines = $lines[1..($lines.Count - 1)] }
        if ($lines.Count -gt 1 -and $lines[-1] -match '^```') { $lines = $lines[0..($lines.Count - 2)] }
        $r = ($lines -join "`r`n").Trim()
        if (-not $r -or $r -match '(?m)^(<{7}|={7}$|>{7})') {
            Add-Log "!! [$file] AI 输出为空或仍含冲突标记，未应用"
            [void][System.Windows.Forms.MessageBox]::Show('AI 输出不合格（空或仍含冲突标记），未应用，请手动处理', '提示', 'OK', 'Warning')
            return
        }
        if (-not (Show-ApplyDialog "AI 给出的最终代码：$file（确认无误再应用）" $r)) { Add-Log "[$file] 已取消应用 AI 结果"; return }
        # 保留原文件的 BOM 状态写回
        $bytes = [IO.File]::ReadAllBytes($full)
        $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        [IO.File]::WriteAllText($full, $r, [System.Text.UTF8Encoding]::new($hasBom))
        $null = Invoke-Git $script:CfRepo @('add', '--', $file)
        Add-Log "√ [$file] 已应用 AI 合并结果并标记解决"
        Refresh-ConflictList
    } finally {
        $script:CfDlg.UseWaitCursor = $false
        $script:CfBtnAI.Enabled = $true
        $script:CfBtnAI.Text = 'AI 解决此文件'
    }
}

# 冲突处理主窗，返回 'resolved'（已完成合并提交）或 'aborted'（已回退）
function Show-ConflictDialog {
    param([string]$Repo, [string]$Name, [string]$Ours, [string]$Theirs)
    $script:CfRepo = $Repo
    $script:CfOurs = $Ours
    $script:CfTheirs = $Theirs
    $script:CfResult = 'aborted'
    $script:CfAllFiles = Get-ConflictFiles $Repo

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "「$Name」合并冲突处理"
    $dlg.ClientSize = New-Object System.Drawing.Size(900, 640)
    $dlg.MinimumSize = New-Object System.Drawing.Size(760, 520)
    $dlg.StartPosition = 'CenterParent'
    $dlg.MinimizeBox = $false
    $dlg.Font = $form.Font
    $script:CfDlg = $dlg

    $tip = New-Object System.Windows.Forms.Label
    $tip.Text = "绿色 = $Ours（当前所在，ours）；蓝色 = $Theirs（要合入的，theirs）。左边选文件逐个处理；已解决的文件带 √，点击可查看最终改动，提交前可「查看全部最终改动」做最后确认。"
    $tip.AutoSize = $true
    $tip.MaximumSize = New-Object System.Drawing.Size(876, 0)
    $tip.Location = New-Object System.Drawing.Point(12, 8)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Font = New-Object System.Drawing.Font('Consolas', 9)
    $list.Location = New-Object System.Drawing.Point(12, 56)
    $list.Size = New-Object System.Drawing.Size(236, 532)
    $list.IntegralHeight = $false
    $list.HorizontalScrollbar = $true
    $list.Anchor = 'Top,Bottom,Left'
    $script:CfList = $list
    $list.add_SelectedIndexChanged({ Show-ConflictFile })

    $rtb = New-Object System.Windows.Forms.RichTextBox
    $rtb.ReadOnly = $true
    $rtb.DetectUrls = $false
    $rtb.WordWrap = $false
    $rtb.ScrollBars = 'Both'
    $rtb.Font = New-Object System.Drawing.Font('Consolas', 9)
    $rtb.BackColor = [System.Drawing.Color]::White
    $rtb.Location = New-Object System.Drawing.Point(260, 56)
    $rtb.Size = New-Object System.Drawing.Size(628, 430)
    $rtb.Anchor = 'Top,Bottom,Left,Right'
    $script:CfView = $rtb

    $btnOursF = New-Object System.Windows.Forms.Button
    $btnOursF.Text = "此文件用 $(Short-Branch $Ours)"
    $btnOursF.Location = New-Object System.Drawing.Point(260, 502)
    $btnOursF.Size = New-Object System.Drawing.Size(200, 30)
    $btnOursF.Anchor = 'Bottom,Left'
    $btnOursF.add_Click({
        $f = $script:CfList.SelectedItem
        if ($f -and "$f" -notlike '（*') { Resolve-ConflictSide 'ours' @($f) }
    })

    $btnTheirsF = New-Object System.Windows.Forms.Button
    $btnTheirsF.Text = "此文件用 $(Short-Branch $Theirs)"
    $btnTheirsF.Location = New-Object System.Drawing.Point(474, 502)
    $btnTheirsF.Size = New-Object System.Drawing.Size(200, 30)
    $btnTheirsF.Anchor = 'Bottom,Left'
    $btnTheirsF.add_Click({
        $f = $script:CfList.SelectedItem
        if ($f -and "$f" -notlike '（*') { Resolve-ConflictSide 'theirs' @($f) }
    })

    $btnAI = New-Object System.Windows.Forms.Button
    $btnAI.Text = 'AI 解决此文件'
    $btnAI.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnAI.Location = New-Object System.Drawing.Point(688, 502)
    $btnAI.Size = New-Object System.Drawing.Size(200, 30)
    $btnAI.Anchor = 'Bottom,Left'
    $script:CfBtnAI = $btnAI
    $btnAI.add_Click({ Invoke-AIResolveFile })
    if (-not $script:AIAvailable) { $btnAI.Enabled = $false; $btnAI.Text = 'AI 不可用' }

    $btnOursAll = New-Object System.Windows.Forms.Button
    $btnOursAll.Text = "全部用 $(Short-Branch $Ours)"
    $btnOursAll.Location = New-Object System.Drawing.Point(260, 548)
    $btnOursAll.Size = New-Object System.Drawing.Size(150, 30)
    $btnOursAll.Anchor = 'Bottom,Left'
    $btnOursAll.add_Click({
        $files = Get-ConflictFiles $script:CfRepo
        if ($files.Count -gt 0) { Resolve-ConflictSide 'ours' $files }
    })

    $btnTheirsAll = New-Object System.Windows.Forms.Button
    $btnTheirsAll.Text = "全部用 $(Short-Branch $Theirs)"
    $btnTheirsAll.Location = New-Object System.Drawing.Point(418, 548)
    $btnTheirsAll.Size = New-Object System.Drawing.Size(150, 30)
    $btnTheirsAll.Anchor = 'Bottom,Left'
    $btnTheirsAll.add_Click({
        $files = Get-ConflictFiles $script:CfRepo
        if ($files.Count -gt 0) { Resolve-ConflictSide 'theirs' $files }
    })

    $btnDone = New-Object System.Windows.Forms.Button
    $btnDone.Text = '完成合并提交'
    $btnDone.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnDone.Location = New-Object System.Drawing.Point(586, 548)
    $btnDone.Size = New-Object System.Drawing.Size(140, 30)
    $btnDone.Anchor = 'Bottom,Left'
    $btnDone.Enabled = $false
    $script:CfBtnDone = $btnDone
    $btnDone.add_Click({
        $out = Invoke-Git $script:CfRepo @('commit', '--no-edit')
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) {
            [void][System.Windows.Forms.MessageBox]::Show('合并提交失败，看主窗口日志', '提示', 'OK', 'Warning')
            return
        }
        $script:CfResult = 'resolved'
        $script:CfDlg.Close()
    })

    $btnAbort = New-Object System.Windows.Forms.Button
    $btnAbort.Text = '放弃合并'
    $btnAbort.ForeColor = [System.Drawing.Color]::Firebrick
    $btnAbort.Location = New-Object System.Drawing.Point(748, 548)
    $btnAbort.Size = New-Object System.Drawing.Size(140, 30)
    $btnAbort.Anchor = 'Bottom,Left'
    $btnAbort.add_Click({
        $ans = [System.Windows.Forms.MessageBox]::Show(
            '放弃本次合并？（git merge --abort，回到合并前状态，已做的冲突处理丢弃）',
            '确认', 'YesNo', 'Question')
        if ($ans -ne 'Yes') { return }
        $out = Invoke-Git $script:CfRepo @('merge', '--abort')
        if ($out) { Add-Log $out }
        $script:CfResult = 'aborted'
        $script:CfDlg.Close()
    })

    $btnFinal = New-Object System.Windows.Forms.Button
    $btnFinal.Text = '查看全部最终改动'
    $btnFinal.Location = New-Object System.Drawing.Point(260, 586)
    $btnFinal.Size = New-Object System.Drawing.Size(200, 30)
    $btnFinal.Anchor = 'Bottom,Left'
    $btnFinal.add_Click({
        $stat = @((Invoke-Git $script:CfRepo @('diff', '--cached', '--stat')) -split "`r`n")
        $diff = @((Invoke-Git $script:CfRepo @('diff', '--cached')) -split "`r`n")
        Show-DiffDialog "本次合并将提交的全部改动（相对 $($script:CfOurs)，含已解决文件）" (@($stat) + @('') + $diff)
    })

    $dlg.Controls.AddRange(@($tip, $list, $rtb, $btnOursF, $btnTheirsF, $btnAI, $btnOursAll, $btnTheirsAll, $btnDone, $btnAbort, $btnFinal))
    Refresh-ConflictList
    [void]$dlg.ShowDialog($form)
    # 兜底：直接点 X 关窗等于放弃，把没收尾的合并回退掉
    if ($script:CfResult -ne 'resolved') { $null = Invoke-Git $Repo @('merge', '--abort') }
    return $script:CfResult
}

# 还原最近一次合并：未推送 → reset 回合并前；已推送 → 安全的 revert（生成反向提交）
function Invoke-UndoMerge {
    $repo = Get-SelectedRepo
    if (-not $repo) { return }
    $name = $projectBox.SelectedItem
    $current = Invoke-Git $repo @('rev-parse', '--abbrev-ref', 'HEAD')
    # HEAD 必须是合并提交（有两个父提交）才有"合并"可还原
    $parents = @((Invoke-Git $repo @('rev-list', '--parents', '-n', '1', 'HEAD')) -split '\s+')
    if ($parents.Count -lt 3) {
        # 合并提交往往在目标分支上（合并完工具会切回开发分支）——看看所选分支是不是它
        $sel = Get-SelectedBranch
        if ($sel -and $sel -ne $current) {
            $selParents = @((Invoke-Git $repo @('rev-list', '--parents', '-n', '1', $sel)) -split '\s+')
            if ($script:GitExit -eq 0 -and $selParents.Count -ge 3) {
                $ans = [System.Windows.Forms.MessageBox]::Show(
                    "当前分支（$current）最新提交不是合并提交，但所选分支 $sel 的最新提交是。`r`n切换到 $sel 再还原那次合并吗？",
                    '还原合并', 'YesNo', 'Question')
                if ($ans -eq 'Yes') {
                    Invoke-Switch
                    if ((Invoke-Git $repo @('rev-parse', '--abbrev-ref', 'HEAD')) -eq $sel) { Invoke-UndoMerge }
                    return
                }
            }
        }
        Add-Log "[$name] 当前分支（$current）最新提交不是合并提交，没有可还原的合并（还原要在合并的目标分支上做：合进了 main 就先切到 main）"
        return
    }
    $subject = Invoke-Git $repo @('log', '-1', '--pretty=%s')
    $dirty = Invoke-Git $repo @('status', '--porcelain')
    if ($dirty) {
        Add-Log '!! 工作区有未提交修改，先处理掉（提交/暂存）再还原合并，避免被 reset 一起冲掉'
        return
    }
    # 判断这个合并是否已推送到远端
    $pushed = [bool](Invoke-Git $repo @('branch', '-r', '--contains', 'HEAD'))
    if (-not $pushed) {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "还原本地合并「$subject」？`r`n`r`n将执行 git reset --hard HEAD^1，分支回到合并前状态。`r`n该合并还没推送，本操作对别人无影响。",
            '还原合并', 'YesNo', 'Warning')
        if ($ans -ne 'Yes') { Add-Log "[$name] 已取消"; return }
        Add-Log "[$name] git reset --hard HEAD^1 ..."
        $out = Invoke-Git $repo @('reset', '--hard', 'HEAD^1')
        if ($out) { Add-Log $out }
        if ($script:GitExit -eq 0) { Add-Log "[$name] √ 已还原到合并前（$current）" } else { Add-Log '!! 还原失败，看上面输出' }
    } else {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "合并「$subject」已经推送到远端，不能直接抹掉（会影响别人）。`r`n`r`n改用安全方式：git revert -m 1 生成一笔「反向提交」抵消这次合并，之后需要推送才对别人生效。`r`n继续吗？",
            '还原已推送的合并', 'YesNo', 'Warning')
        if ($ans -ne 'Yes') { Add-Log "[$name] 已取消"; return }
        Add-Log "[$name] git revert -m 1 --no-edit HEAD ..."
        $out = Invoke-Git $repo @('revert', '-m', '1', '--no-edit', 'HEAD')
        if ($out) { Add-Log $out }
        if ($script:GitExit -eq 0) {
            Add-Log "[$name] √ 已生成反向提交（本地）。用「提交 / 推送当前分支」推上去才对别人生效"
        } else {
            Add-Log '!! revert 失败（可能有冲突），可执行 git revert --abort 回退'
        }
    }
}

# 合并主流程：当前分支 → 所选分支。没冲突一路走完，出冲突弹冲突处理窗
function Invoke-Merge {
    $repo = Get-SelectedRepo
    if (-not $repo) { return }
    $target = Get-SelectedBranch
    if (-not $target) { Add-Log '!! 先在左边选择目标分支（要合并进去的那个分支）'; return }
    $name = $projectBox.SelectedItem
    $source = Invoke-Git $repo @('rev-parse', '--abbrev-ref', 'HEAD')
    if ($source -eq $target) {
        Add-Log "!! 当前就在 $target 上。合并方向是：当前分支 → 所选分支，请先切到你的开发分支"
        return
    }
    $form.UseWaitCursor = $true
    $btnMerge.Enabled = $false
    try {
        # ① 有未提交改动：弹提交框（提交信息用户自己填）
        $dirty = Invoke-Git $repo @('status', '--porcelain')
        if ($dirty) {
            $msg = Show-CommitDialog $name $dirty $repo
            if (-not $msg) { Add-Log "[$name] 已取消"; return }
            Add-Log "[$name] git add -A && git commit ..."
            $out = Invoke-Git $repo @('add', '-A')
            if ($out) { Add-Log $out }
            $out = Invoke-Git $repo @('commit', '-m', $msg)
            if ($out) { Add-Log $out }
            if ($script:GitExit -ne 0) { Add-Log '!! 提交失败，已中止'; return }
        }
        # ② 更新远端信息，保证预览和合并基于最新代码
        Add-Log "[$name] git fetch --prune ..."
        $out = Invoke-Git $repo @('fetch', '--prune')
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) { Add-Log '!! fetch 失败，已中止（检查网络/VPN）'; return }
        $script:LastFetch[$name] = Get-Date
        # ③ 预览：没有新提交就不用合
        $commits = Invoke-Git $repo @('log', "origin/$target..$source", '--oneline')
        if (-not $commits) { Add-Log "[$name] $source 相对 origin/$target 没有新提交，不需要合并"; return }
        $stat = Invoke-Git $repo @('diff', "origin/$target...$source", '--stat')
        if (-not (Show-MergeConfirm $name $source $target $commits $stat)) { Add-Log "[$name] 已取消"; return }
        # ④ 切到目标分支并更新
        Add-Log "[$name] git switch $target ..."
        $out = Invoke-Git $repo @('switch', $target)
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) { Add-Log '!! 切换目标分支失败，已中止'; return }
        $lblCurrent.Text = "当前分支：$target"
        if (-not (Ensure-Upstream $repo $name $target)) {
            Add-Log "!! 切回 $source，已中止"
            $null = Invoke-Git $repo @('switch', $source)
            $lblCurrent.Text = "当前分支：$source"
            return
        }
        Add-Log "[$name] git pull ..."
        $out = Invoke-Git $repo @('pull')
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) {
            Add-Log "!! 目标分支更新失败，切回 $source，已中止"
            $null = Invoke-Git $repo @('switch', $source)
            $lblCurrent.Text = "当前分支：$source"
            return
        }
        # ⑤ 合并：出冲突自动回退，不留残局
        Add-Log "[$name] git merge $source ..."
        $out = Invoke-Git $repo @('merge', $source)
        if ($out) { Add-Log $out }
        if ($script:GitExit -ne 0) {
            if ($out -notmatch 'CONFLICT') {
                Add-Log '!! 合并失败（非冲突原因），回退并切回原分支'
                $null = Invoke-Git $repo @('merge', '--abort')
                $null = Invoke-Git $repo @('switch', $source)
                $lblCurrent.Text = "当前分支：$source"
                return
            }
            Add-Log "!! 合并产生冲突，弹出处理窗（绿=$target / 蓝=$source）"
            if ((Show-ConflictDialog $repo $name $target $source) -ne 'resolved') {
                Add-Log "[$name] 已放弃合并并回退，切回 $source"
                $null = Invoke-Git $repo @('switch', $source)
                $lblCurrent.Text = "当前分支：$source"
                return
            }
            Add-Log "[$name] √ 冲突已解决，合并提交完成"
        }
        Add-Log "[$name] √ 合并完成（目前只在本地）"
        # ⑥ 推送确认
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "合并完成，还没推送。现在执行 git push（推到 origin/$target）吗？`r`n`r`n是 = 执行 git push，对其他人生效`r`n否 = 先留在本地，之后可在 $target 上自己 git push",
            '推送确认', 'YesNo', 'Question')
        if ($ans -eq 'Yes') {
            Add-Log "[$name] git push ..."
            $out = Invoke-Git $repo @('push')
            if ($out) { Add-Log $out }
            if ($script:GitExit -eq 0) { Add-Log "[$name] √ 已推送到 origin/$target" }
            else { Add-Log '!! 推送失败，合并结果留在本地（可稍后重试 git push）' }
        } else {
            Add-Log "[$name] 未推送，合并结果留在本地 $target"
        }
        # ⑦ 切回你的开发分支
        $out = Invoke-Git $repo @('switch', $source)
        if ($out) { Add-Log $out }
        $lblCurrent.Text = "当前分支：$source"
        Add-Log "[$name] 已切回 $source"
    } finally {
        $form.UseWaitCursor = $false
        $btnMerge.Enabled = $true
    }
}

function Invoke-Pull {
    $repo = Get-SelectedRepo
    if (-not $repo) { return }
    $target = Get-SelectedBranch
    if (-not $target) { Add-Log '!! 请先在左边选择一个分支'; return }
    $name = $projectBox.SelectedItem
    $form.UseWaitCursor = $true
    $btnPull.Enabled = $false
    try {
        $current = Invoke-Git $repo @('rev-parse', '--abbrev-ref', 'HEAD')

        # 本地有未提交修改：弹窗让用户选处理方式（同分支 pull 也可能被本地修改挡住，所以统一先问）
        $state = Resolve-Dirty $repo $name $target '拉取'
        if ($state -eq 'abort') { return }
        $stashed = ($state -eq 'stashed')

        if ($target -ne $current) {
            Add-Log "[$name] git switch $target ..."
            $out = Invoke-Git $repo @('switch', $target)
            if ($out) { Add-Log $out }
            if ($script:GitExit -ne 0) {
                Add-Log '!! 切换分支失败，已中止'
                if ($stashed) { Restore-Stash $repo $name }
                return
            }
            $lblCurrent.Text = "当前分支：$target"
            $script:CurrentBranch = $target
        }

        if (-not (Ensure-Upstream $repo $name $target)) {
            if ($stashed) { Restore-Stash $repo $name }
            return
        }
        Add-Log "[$name] git pull ..."
        $out = Invoke-Git $repo @('pull')
        if ($out) { Add-Log $out }
        if ($script:GitExit -eq 0) {
            Add-Log "[$name] √ 拉取完成（分支 $target）"
            if ($stashed) { Restore-Stash $repo $name }
        } else {
            if ($out -match 'CONFLICT') {
                Add-Log "!! 拉取产生合并冲突，弹出处理窗（绿=$target 本地 / 蓝=origin/$target）"
                if ((Show-ConflictDialog $repo $name $target "origin/$target") -eq 'resolved') {
                    Add-Log "[$name] √ 冲突已解决，拉取合并完成"
                    if ($stashed) { Restore-Stash $repo $name }
                    return
                }
                Add-Log "[$name] 已放弃本次拉取合并，回到拉取前状态"
            } else {
                Add-Log '!! 拉取失败，请看上面的 git 输出'
            }
            if ($stashed) { Add-Log '!! 你的本地修改还留在 stash 里（git stash list 可查），处理完后手动执行 git stash pop 恢复' }
        }
    } finally {
        $form.UseWaitCursor = $false
        $btnPull.Enabled = $true
    }
}

# ---------- 事件 ----------
$script:AllBranches = @()
$script:VisibleBranches = @()
$script:CurrentBranch = ''
$filterBox.add_TextChanged({ Apply-BranchFilter })
$projectBox.add_SelectedIndexChanged({ Refresh-Branches $true })
$btnRefresh.add_Click({ Refresh-Branches $true $true })
$btnPull.add_Click({ Invoke-Pull })
$btnSwitch.add_Click({ Invoke-Switch })
$btnMerge.add_Click({ Invoke-Merge })
$btnCommit.add_Click({ Invoke-CommitPush })
$btnStash.add_Click({ Show-StashDialog })
$branchBox.add_DoubleClick({ Invoke-Pull })

# 右键：先选中鼠标位置的分支，再弹菜单
$branchMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miPin = $branchMenu.Items.Add('置顶 / 取消置顶')
$miPin.add_Click({ Toggle-Pin })
$miLog = $branchMenu.Items.Add('查看最近 20 条提交')
$miLog.add_Click({
    $b = Get-SelectedBranch
    if (-not $b) { return }
    $form.UseWaitCursor = $true
    try {
        $out = Invoke-Git (Get-SelectedRepo) @('log', "origin/$b", '-20', '--date=short', '--pretty=format:%h  %ad  %an  %s')
        Show-TextDialog "origin/$b 最近 20 条提交" $out
    } finally { $form.UseWaitCursor = $false }
})
$miSync = $branchMenu.Items.Add('把该分支合并进当前分支（同步）')
$miSync.add_Click({ Invoke-SyncMerge })
$miUndo = $branchMenu.Items.Add('还原最近一次合并（撤销 merge）')
$miUndo.add_Click({ Invoke-UndoMerge })
$branchBox.ContextMenuStrip = $branchMenu
$branchBox.add_MouseDown({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
        $i = $branchBox.IndexFromPoint($e.Location)
        if ($i -ge 0) { $branchBox.SelectedIndex = $i }
    }
})

# ---------- 启动 ----------
# 按配置的根目录扫描 git 仓库并选中第一个（换目录后也走这里）
function Load-Projects {
    $form.Text = "Git 分支工具 - $($script:Config.repoRoot)"
    $projectBox.Items.Clear()
    $branchBox.Items.Clear()
    $script:AllBranches = @()
    $script:VisibleBranches = @()
    $repoDirs = @(Get-ChildItem $script:Config.repoRoot -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName '.git') })
    foreach ($d in $repoDirs) { [void]$projectBox.Items.Add($d.Name) }
    if ($projectBox.Items.Count -eq 0) {
        Add-Log "!! $($script:Config.repoRoot) 下没有找到 git 仓库（子目录需含 .git），点项目栏右边「…」换目录"
    } else {
        $projectBox.SelectedIndex = 0
    }
}

$btnRoot.add_Click({
    $fb = New-Object System.Windows.Forms.FolderBrowserDialog
    $fb.Description = '选择存放 git 仓库的根目录'
    $fb.SelectedPath = $script:Config.repoRoot
    if ($fb.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    Set-ConfigValue 'repoRoot' $fb.SelectedPath
    Save-Config
    Add-Log "已切换仓库根目录：$($fb.SelectedPath)"
    Load-Projects
})

if ($script:AIAvailable) {
    Add-Log "AI 辅助：检测到「$($script:Config.aiCli)」命令，正在后台做一次真实连通性测试（结果看左上角 ● 标志）"
} else {
    Add-Log "AI 辅助未启用：未检测到命令「$($script:Config.aiCli)」，AI 按钮已置灰（不影响其它功能，装好后重开即可）"
    $lblAI.Text = '● AI 不可用'
    $lblAI.ForeColor = [System.Drawing.Color]::Firebrick
}

if ($SmokeTest) {
    # 无界面自检：扫描项目并对第一个跑一遍分支刷新，把日志打到控制台
    Load-Projects
    Write-Host "SMOKE OK: $($projectBox.Items.Count) 个项目"
    Write-Host $logBox.Text
    return
}

# —— AI 真实连通性探测：后台 Job 调一次 AI，界面 Timer 轮询结果，不卡界面 ——
if ($script:AIAvailable) {
    $probeCli = $script:Config.aiCli
    $probeArgs = @($script:Config.aiArgs | ForEach-Object { "$_" })
    $script:AIProbeJob = Start-Job -ScriptBlock {
        $a = @($using:probeArgs | ForEach-Object { $_.Replace('{PROMPT}', '连通性测试，只回复两个字符：OK') })
        $o = 'ping' | & $using:probeCli @a 2>&1
        [pscustomobject]@{ Exit = $LASTEXITCODE; Out = ("$o".Trim()) }
    }
    $script:AIProbeElapsed = 0
    $script:AITimer = New-Object System.Windows.Forms.Timer
    $script:AITimer.Interval = 1500
    $script:AITimer.add_Tick({
        $job = $script:AIProbeJob
        if (-not $job) { $script:AITimer.Stop(); return }
        if ($job.State -eq 'Running') {
            $script:AIProbeElapsed += 1.5
            if ($script:AIProbeElapsed -ge 60) {
                $script:AITimer.Stop()
                Stop-Job $job -ErrorAction SilentlyContinue
                Remove-Job $job -Force -ErrorAction SilentlyContinue
                $script:AIProbeJob = $null
                $lblAI.Text = '● AI 超时'
                $lblAI.ForeColor = [System.Drawing.Color]::DarkOrange
                Add-Log 'AI 连通性测试超时（60 秒没回复）：AI 按钮仍可用，但实际调用可能很慢'
            }
            return
        }
        $script:AITimer.Stop()
        $r = $null
        try { $r = Receive-Job $job -ErrorAction SilentlyContinue } catch {}
        Remove-Job $job -Force -ErrorAction SilentlyContinue
        $script:AIProbeJob = $null
        if ($r -and $r.Exit -eq 0 -and $r.Out) {
            $lblAI.Text = '● AI 可用'
            $lblAI.ForeColor = [System.Drawing.Color]::FromArgb(0, 128, 0)
            Add-Log "AI 连通性测试通过（后台真实调用了一次 $($script:Config.aiCli)）"
        } else {
            $lblAI.Text = '● AI 不可用'
            $lblAI.ForeColor = [System.Drawing.Color]::Firebrick
            $script:AIAvailable = $false   # 之后打开的提交框里 AI 按钮会置灰
            Add-Log "AI 连通性测试失败：命令存在但调用没成功（多半没登录，终端跑 $($script:Config.aiCli) -p 测试排查）"
        }
    })
    $script:AITimer.Start()
}

$form.add_Shown({ Load-Projects })

[void]$form.ShowDialog()
