#Requires -Version 5.1
<#
.SYNOPSIS
    POE 处理器优先级 / 核心亲和性 图形设置工具 (WinForms GUI)

.DESCRIPTION
    - 默认以管理员权限启动: 普通权限运行时自动申请 UAC 提权重启,
      取消 UAC 则以普通权限继续运行, 可随时点“以管理员重启”
      (打包后的 EXE 同时嵌入了 requireAdmin 清单, 由系统直接提示提权)
    - 勾选要使用的 CPU 逻辑核心(取消勾选即屏蔽该核心)
    - 选择进程优先级(实时/高/高于正常/正常/低于正常/低)
    - 目标进程名为可编辑下拉框, 默认 PathOfExile_x64
    - 输入后需“确认”(回车 / 选中下拉项 / 点“检测” / 点“应用设置”)才记忆,
      且仅当该进程确实存在; 确认后的名字写入同目录 PoePriorityGui.config,
      下次启动直接出现在下拉列表中
    - 记忆可删除: 点“删除”按钮移除当前名字, 或展开下拉列表时按 Delete 删除高亮项
    - “应用设置”立即对正在运行的目标进程生效
    - “后台自动监控”会定时对新启动的目标进程自动套用设置
    - “开机自启(登录时最小化到托盘)”写入当前用户 Run 注册表项
    - 关闭窗口会最小化到系统托盘,双击托盘图标恢复,托盘菜单可退出

.PARAMETER StartMinimized
    启动时直接隐藏到系统托盘(开机自启时使用)
#>
param(
    [switch]$StartMinimized
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:AppTitle    = 'POE 优先级 / 核心 设置工具'
$script:AllowExit   = $false

# 判断当前是否以“编译后的 EXE”方式运行 (ps2exe)
# 若直接跑 powershell.exe 则不是 EXE; 若 MainModule 是非 powershell 的 .exe 则是打包后的可执行文件
$script:RunningExe = $null
try {
    $main = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    if ($main -and $main.ToLower().EndsWith('.exe') -and $main -notmatch 'powershell(_ise)?\.exe$') {
        $script:RunningExe = $main
    }
} catch { }

$script:ScriptPath = if ($PSCommandPath)          { $PSCommandPath }
                     elseif ($script:RunningExe)   { $script:RunningExe }
                     else                          { (Get-Item '.\PoePriorityGui.ps1').FullName }

# ---------- 当前是否已提升(管理员)权限 ----------
$script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# 提权判断发生在界面/日志组件初始化之前, 这里直接写日志文件
$script:LogPath = Join-Path (Split-Path $script:ScriptPath -Parent) 'PoePriorityGui.log'
function Write-StartupLog([string]$msg) {
    try {
        Add-Content -Path $script:LogPath `
            -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $msg) -Encoding UTF8
    } catch { }
}

# ---------- 默认以管理员权限启动 ----------
# 非提权启动时自动申请 UAC 提权重启; 用户取消 UAC 则退回普通权限继续运行。
# 该检查必须在获取单实例互斥锁之前完成, 否则本实例占锁会让提权后的新实例误判“已在运行”。
$script:ElevCancel = $null
if (-not $script:IsAdmin) {
    try {
        $extra = if ($StartMinimized) { @('-StartMinimized') } else { @() }
        if ($script:RunningExe) {
            Start-Process -FilePath $script:RunningExe -ArgumentList $extra -Verb RunAs -ErrorAction Stop
        } else {
            Start-Process -FilePath 'powershell.exe' -ArgumentList `
                (@('-NoProfile','-ExecutionPolicy','Bypass','-File', $script:ScriptPath) + $extra) `
                -Verb RunAs -ErrorAction Stop
        }
        Write-StartupLog '默认以管理员权限启动: 已申请 UAC 提权, 当前普通权限实例退出'
        exit 0
    } catch {
        # 取消 UAC / 无提权能力: 不阻断启动, 后续界面仍可用“以管理员重启”重试
        $script:ElevCancel = $_.Exception.Message
    }
}

# ---------- 单实例: 只允许运行一个 ----------
# 命名互斥锁; Global\ 前缀使普通权限与提权实例共享同一锁
$script:MutexName = 'Global\PoePriorityGui_SingleInstance'
$created = $false
$script:SingleMutex = New-Object System.Threading.Mutex($false, $script:MutexName, [ref]$created)
if (-not $script:SingleMutex.WaitOne(0)) {
    # 已被占用; 给可能正在退出的上一个实例(如“以管理员重启”)最多 2 秒释放
    if (-not $script:SingleMutex.WaitOne(2000)) {
        [System.Windows.Forms.MessageBox]::Show(
            'POE 设置工具已在运行(请查看系统托盘)。',
            $script:AppTitle, 'OK', 'Information') | Out-Null
        $script:SingleMutex.Close()
        exit 0
    }
}

# ---------- 目标进程 / 优先级选项 ----------
$priorityMap = [ordered]@{
    'RealTime (实时)'         = 'RealTime'
    'High (高)'               = 'High'
    'AboveNormal (高于正常)'  = 'AboveNormal'
    'Normal (正常)'           = 'Normal'
    'BelowNormal (低于正常)'  = 'BelowNormal'
    'Low (低)'                = 'Low'
}

# 开机自启注册表位置
$script:RunKey   = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$script:RunValue = 'PoePriorityGui'

# 目标进程名历史(下拉框记忆)保存位置: 与程序同目录
$script:ProcConfigPath = Join-Path (Split-Path $script:ScriptPath -Parent) 'PoePriorityGui.config'

# ---------- 日志配置 ----------
# 日志文件与程序同目录(exe 或 ps1 所在目录)
$script:LogDir    = Split-Path $script:ScriptPath -Parent
$script:MaxLogLines = 400   # 界面积分行上限, 防止文本框无限增长拖垮 UI
$script:LogFileOn   = $true # 是否写文件日志

# ---------- 逻辑核心总数 ----------
$logicalProcessors = [int](Get-CimInstance Win32_ComputerSystem).NumberOfLogicalProcessors
if ($logicalProcessors -lt 1) { $logicalProcessors = 1 }

# ================= 窗体 =================
$form = New-Object System.Windows.Forms.Form
$form.Text = $script:AppTitle
$form.Size = New-Object System.Drawing.Size(600, 740)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.Icon = [System.Drawing.SystemIcons]::Application

# ---------- 目标进程 ----------
$lblProc = New-Object System.Windows.Forms.Label
$lblProc.Text = '目标进程名:'
$lblProc.Location = New-Object System.Drawing.Point(15, 18)
$lblProc.Size = New-Object System.Drawing.Size(76, 22)
$form.Controls.Add($lblProc)

# 可编辑下拉框: 输入后需回车/选列表项/点检测 才确认并记忆; 列表展开时可按 Delete 删除条目
$cboProc = New-Object System.Windows.Forms.ComboBox
$cboProc.DropDownStyle = 'DropDown'      # 可编辑
$cboProc.Location = New-Object System.Drawing.Point(95, 16)
$cboProc.Size = New-Object System.Drawing.Size(185, 24)
$form.Controls.Add($cboProc)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = '检测'
$btnRefresh.Location = New-Object System.Drawing.Point(286, 15)
$btnRefresh.Size = New-Object System.Drawing.Size(58, 26)
$form.Controls.Add($btnRefresh)

$btnDelProc = New-Object System.Windows.Forms.Button
$btnDelProc.Text = '删除'
$btnDelProc.Location = New-Object System.Drawing.Point(350, 15)
$btnDelProc.Size = New-Object System.Drawing.Size(58, 26)
$form.Controls.Add($btnDelProc)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = '状态: 未检测'
$lblStatus.Location = New-Object System.Drawing.Point(414, 18)
$lblStatus.Size = New-Object System.Drawing.Size(168, 22)
$lblStatus.ForeColor = [System.Drawing.Color]::DimGray
$form.Controls.Add($lblStatus)

$tip = New-Object System.Windows.Forms.ToolTip
$tip.SetToolTip($cboProc, '输入进程名后按回车或选中列表项才会被记忆; 展开列表时按 Delete 可删除条目')
$tip.SetToolTip($btnRefresh, '检测并在进程存在时记住该进程名')
$tip.SetToolTip($btnDelProc, '从记忆列表(下拉框)中删除当前进程名')

# ---------- 核心勾选区 ----------
$grpCores = New-Object System.Windows.Forms.GroupBox
$grpCores.Text = "处理器核心 (勾选 = 允许使用该核心, 共 $logicalProcessors 个逻辑核心)"
$grpCores.Location = New-Object System.Drawing.Point(15, 50)
$grpCores.Size = New-Object System.Drawing.Size(565, 220)
$form.Controls.Add($grpCores)

$flow = New-Object System.Windows.Forms.FlowLayoutPanel
$flow.Location = New-Object System.Drawing.Point(12, 28)
$flow.Size = New-Object System.Drawing.Size(540, 150)
$flow.WrapContents = $true
$grpCores.Controls.Add($flow)

$script:coreChecks = @()
for ($i = 0; $i -lt $logicalProcessors; $i++) {
    $cb = New-Object System.Windows.Forms.CheckBox
    $cb.Text = "核心 $i"
    # 默认取消最后两个核心, 其余勾选
    $cb.Checked = ($i -lt ($logicalProcessors - 2))
    $cb.Size = New-Object System.Drawing.Size(120, 24)
    $cb.Tag = $i
    $flow.Controls.Add($cb)
    $script:coreChecks += $cb
}

$btnAll = New-Object System.Windows.Forms.Button
$btnAll.Text = '全选'
$btnAll.Location = New-Object System.Drawing.Point(12, 185)
$btnAll.Size = New-Object System.Drawing.Size(80, 26)
$btnAll.Add_Click({ $script:coreChecks | ForEach-Object { $_.Checked = $true } })
$grpCores.Controls.Add($btnAll)

$btnNone = New-Object System.Windows.Forms.Button
$btnNone.Text = '全不选'
$btnNone.Location = New-Object System.Drawing.Point(100, 185)
$btnNone.Size = New-Object System.Drawing.Size(80, 26)
$btnNone.Add_Click({ $script:coreChecks | ForEach-Object { $_.Checked = $false } })
$grpCores.Controls.Add($btnNone)

$btnLast2 = New-Object System.Windows.Forms.Button
$btnLast2.Text = '取消最后两个核心'
$btnLast2.Location = New-Object System.Drawing.Point(188, 185)
$btnLast2.Size = New-Object System.Drawing.Size(140, 26)
$btnLast2.Add_Click({
    $script:coreChecks | ForEach-Object { $_.Checked = $true }
    $n = $script:coreChecks.Count
    if ($n -ge 1) { $script:coreChecks[$n - 1].Checked = $false }
    if ($n -ge 2) { $script:coreChecks[$n - 2].Checked = $false }
})
$grpCores.Controls.Add($btnLast2)

# ---------- 优先级 ----------
$lblPri = New-Object System.Windows.Forms.Label
$lblPri.Text = '优先级:'
$lblPri.Location = New-Object System.Drawing.Point(15, 285)
$lblPri.Size = New-Object System.Drawing.Size(80, 22)
$form.Controls.Add($lblPri)

$cboPri = New-Object System.Windows.Forms.ComboBox
$cboPri.DropDownStyle = 'DropDownList'
$cboPri.Location = New-Object System.Drawing.Point(100, 283)
$cboPri.Size = New-Object System.Drawing.Size(200, 24)
foreach ($k in $priorityMap.Keys) { [void]$cboPri.Items.Add($k) }
$cboPri.SelectedItem = 'BelowNormal (低于正常)'
$form.Controls.Add($cboPri)

# ---------- 选项 ----------
$chkMonitor = New-Object System.Windows.Forms.CheckBox
$chkMonitor.Text = '后台自动监控(对新启动的目标进程自动套用设置)'
$chkMonitor.Location = New-Object System.Drawing.Point(15, 320)
$chkMonitor.Size = New-Object System.Drawing.Size(560, 24)
$form.Controls.Add($chkMonitor)

$chkAutoStart = New-Object System.Windows.Forms.CheckBox
$chkAutoStart.Text = '开机自启(登录时最小化到系统托盘)'
$chkAutoStart.Location = New-Object System.Drawing.Point(15, 348)
$chkAutoStart.Size = New-Object System.Drawing.Size(560, 24)
$form.Controls.Add($chkAutoStart)

# ---------- 应用按钮 ----------
$btnApply = New-Object System.Windows.Forms.Button
$btnApply.Text = '应用设置'
$btnApply.Location = New-Object System.Drawing.Point(15, 385)
$btnApply.Size = New-Object System.Drawing.Size(160, 40)
$form.Controls.Add($btnApply)

$btnMin = New-Object System.Windows.Forms.Button
$btnMin.Text = '最小化到托盘'
$btnMin.Location = New-Object System.Drawing.Point(185, 385)
$btnMin.Size = New-Object System.Drawing.Size(140, 40)
$btnMin.Add_Click({ Hide-ToTray })
$form.Controls.Add($btnMin)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.Location = New-Object System.Drawing.Point(15, 435)
$txtLog.Size = New-Object System.Drawing.Size(565, 220)
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9)
$form.Controls.Add($txtLog)

# ---------- 日志按钮 ----------
$btnOpenLog = New-Object System.Windows.Forms.Button
$btnOpenLog.Text = '打开日志'
$btnOpenLog.Location = New-Object System.Drawing.Point(335, 385)
$btnOpenLog.Size = New-Object System.Drawing.Size(120, 40)
$btnOpenLog.Add_Click({
    if (Test-Path $script:LogPath) {
        try { Start-Process notepad.exe $script:LogPath } catch { Write-Log ('打开日志失败: ' + $_.Exception.Message) }
    } else {
        Write-Log ('日志文件尚未生成: ' + $script:LogPath)
    }
})
$form.Controls.Add($btnOpenLog)

$btnClearLog = New-Object System.Windows.Forms.Button
$btnClearLog.Text = '清空日志'
$btnClearLog.Location = New-Object System.Drawing.Point(460, 385)
$btnClearLog.Size = New-Object System.Drawing.Size(120, 40)
$btnClearLog.Add_Click({
    $txtLog.Clear()
    try { if (Test-Path $script:LogPath) { Clear-Content $script:LogPath -ErrorAction Stop } } catch { }
    Write-Log '日志已清空'
})
$form.Controls.Add($btnClearLog)

# ---------- 权限状态 / 以管理员重启 ----------
$lblElev = New-Object System.Windows.Forms.Label
$lblElev.Location = New-Object System.Drawing.Point(15, 668)
$lblElev.Size = New-Object System.Drawing.Size(300, 24)
if ($script:IsAdmin) {
    $lblElev.ForeColor = [System.Drawing.Color]::Green
    $lblElev.Text = '权限: 管理员 (可设置提权进程)'
} else {
    $lblElev.ForeColor = [System.Drawing.Color]::DarkOrange
    $lblElev.Text = '权限: 普通 (无法设置提权的游戏进程)'
}
$form.Controls.Add($lblElev)

$btnAdmin = New-Object System.Windows.Forms.Button
$btnAdmin.Text = '以管理员重启'
$btnAdmin.Location = New-Object System.Drawing.Point(400, 664)
$btnAdmin.Size = New-Object System.Drawing.Size(180, 30)
$btnAdmin.Add_Click({ Invoke-RelaunchElevated })
# 默认已提权时无需再提供重启入口
$btnAdmin.Visible = -not $script:IsAdmin
$form.Controls.Add($btnAdmin)

# ================= 托盘 =================
$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = [System.Drawing.SystemIcons]::Application
$notify.Visible = $true
$notify.Text = $script:AppTitle

$trayMenu = New-Object System.Windows.Forms.ContextMenu
$miShow  = $trayMenu.MenuItems.Add('显示主界面')
$miApply = $trayMenu.MenuItems.Add('立即应用设置')
$miExit  = $trayMenu.MenuItems.Add('退出')
$notify.ContextMenu = $trayMenu

$miShow.Add_Click({ Show-FromTray })
$miApply.Add_Click({ Invoke-Apply })
$miExit.Add_Click({ $script:AllowExit = $true; $form.Close() })
$notify.Add_MouseDoubleClick({ Show-FromTray })

# ================= 逻辑函数 =================
function Write-Log([string]$msg) {
    $line = ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg)

    # 1) 文件日志: AppendAllText 打开即写即关, 不长期持有句柄, 避免锁导致卡死
    if ($script:LogFileOn) {
        try {
            # 用系统 ANSI 编码(中文机=GBK)写, 记事本/Get-Content 直接打开不乱码
            [System.IO.File]::AppendAllText($script:LogPath, $line + [Environment]::NewLine, [System.Text.Encoding]::Default)
        } catch { }
    }

    # 2) 界面日志: 追加并限制行数, 防止 TextBox 无限增长拖垮 UI
    try {
        $txtLog.AppendText($line + [Environment]::NewLine)
        $all = $txtLog.Lines
        if ($all.Length -gt $script:MaxLogLines) {
            $drop = $all.Length - $script:MaxLogLines
            $txtLog.Clear()
            $txtLog.Lines = @($all[$drop..($all.Length - 1)])
            $txtLog.SelectionStart = $txtLog.TextLength
            $txtLog.ScrollToCaret()
        }
    } catch { }
}

function Get-TargetProcesses {
    $name = ([string]$cboProc.Text).Trim()
    if ([string]::IsNullOrWhiteSpace($name)) { return @() }
    return @(Get-Process -Name $name -ErrorAction SilentlyContinue)
}

# ---------- 进程名历史(下拉框记忆) ----------
function Read-ProcHistory {
    # 从配置文件读取历史进程名数组, 失败返回空
    try {
        if (Test-Path $script:ProcConfigPath) {
            $obj = Get-Content $script:ProcConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($obj.PSObject.Properties['ProcessNames'] -and $obj.ProcessNames) {
                return @($obj.ProcessNames | ForEach-Object { [string]$_ })
            }
        }
    } catch { }
    return @()
}

function Write-ProcConfig([string[]]$list) {
    try {
        @{ ProcessNames = @($list) } | ConvertTo-Json | Set-Content -Path $script:ProcConfigPath -Encoding UTF8
        return $true
    } catch {
        Write-Log ('保存进程名失败: ' + $_.Exception.Message)
        return $false
    }
}

function Test-InHistory([string[]]$list, [string]$name) {
    # Windows 进程名不区分大小写
    return [bool]($list | Where-Object { $_.ToLower() -eq $name.ToLower() })
}

function Set-ProcComboItems([string[]]$list) {
    # 重建下拉条目并保留当前输入文本
    if ($cboProc.DroppedDown) { $cboProc.DroppedDown = $false }
    $text = $cboProc.Text
    $cboProc.Items.Clear()
    foreach ($item in $list) { [void]$cboProc.Items.Add($item) }
    $cboProc.Text = $text
}

function Save-ProcHistory([string]$procName) {
    $name = $procName.Trim()
    if ([string]::IsNullOrWhiteSpace($name)) { return }
    $list = @(Read-ProcHistory)
    if (Test-InHistory $list $name) { return }   # 已在记忆中, 不重复写文件
    $list += $name
    if (-not (Write-ProcConfig $list)) { return }
    Write-Log ('已记住进程名: ' + $name)
    if ($cboProc.DroppedDown) { return }         # 用户正在浏览列表, 不打断
    Set-ProcComboItems $list
}

function Remove-ProcHistory([string]$procName) {
    $name = $procName.Trim()
    if ([string]::IsNullOrWhiteSpace($name)) { return }
    $list = @(Read-ProcHistory)
    $kept = @($list | Where-Object { $_.ToLower() -ne $name.ToLower() })
    if ($kept.Count -eq $list.Count) {
        Write-Log ('进程名不在记忆中: ' + $name)
        return
    }
    if (-not (Write-ProcConfig $kept)) { return }
    Write-Log ('已删除记忆进程名: ' + $name)
    Set-ProcComboItems $kept
}

# 删除按钮入口: 优先按输入框文本匹配条目, 匹不上再取当前选中项
function Remove-SelectedProcHistory {
    $name = ([string]$cboProc.Text).Trim()
    if (-not (Test-InHistory @(Read-ProcHistory) $name)) {
        $sel = $cboProc.SelectedIndex
        if ($sel -lt 0) { $sel = $cboProc.FindStringExact($name) }
        if ($sel -ge 0) { $name = [string]$cboProc.Items[$sel] }
    }
    Remove-ProcHistory $name
}

# 确认动作(回车 / 选列表项 / 检测 / 应用) -> 进程确实存在才记忆
# $name 缺省取输入框文本; 选中列表项时 Text 尚未刷新, 由调用方传入选中项
function Confirm-ProcName([string]$name) {
    if ([string]::IsNullOrWhiteSpace($name)) { $name = [string]$cboProc.Text }
    $name = $name.Trim()
    # 回填输入框, 保证界面显示与记忆条目一致
    if ((([string]$cboProc.Text).Trim()) -ne $name) { $cboProc.Text = $name }
    if ([string]::IsNullOrWhiteSpace($name)) {
        Write-Log '进程名为空, 未记忆'
        Refresh-Status
        return
    }
    if ($name -match '[\*\?\[\]]') {
        Write-Log ('进程名不支持通配符, 未记忆: ' + $name)
        return
    }
    $procs = @(Get-Process -Name $name -ErrorAction SilentlyContinue)
    Refresh-Status
    if ($procs.Count -lt 1) {
        if ($name.ToLower().EndsWith('.exe')) {
            Write-Log ('进程名无需带 .exe 后缀, 请输入: ' + $name.Substring(0, $name.Length - 4))
        } else {
            Write-Log ('未检测到运行中的进程 ' + $name + ', 未记忆')
        }
        return
    }
    Save-ProcHistory $name
}

function Init-ProcCombo {
    # 用历史进程名填充下拉框; 无历史时默认 PathOfExile_x64
    $list = @(Read-ProcHistory)
    if ($list.Count -lt 1) { $list = @('PathOfExile_x64') }
    foreach ($item in $list) { [void]$cboProc.Items.Add($item) }
    $cboProc.Text = $list[0]
}

function Get-AffinityFromChecks {
    $mask = [long]0
    foreach ($cb in $script:coreChecks) {
        if ($cb.Checked) { $mask = $mask -bor ([long]1 -shl [int]$cb.Tag) }
    }
    return $mask
}

function Get-PriorityFromCombo {
    $text = $cboPri.SelectedItem
    if ($null -eq $text) { return 'Normal' }
    return $priorityMap[[string]$text]
}

function Refresh-Status {
    $procs = Get-TargetProcesses
    if ($procs.Count -ge 1) {
        $ids = ($procs | ForEach-Object { $_.Id }) -join ','
        $lblStatus.Text = "状态: 运行中 (PID $ids)"
        $lblStatus.ForeColor = [System.Drawing.Color]::Green
    } else {
        $lblStatus.Text = '状态: 未运行'
        $lblStatus.ForeColor = [System.Drawing.Color]::Firebrick
    }
}

function Invoke-Apply {
    $procs = Get-TargetProcesses
    if ($procs.Count -lt 1) {
        Write-Log ('未发现进程: {0}' -f ([string]$cboProc.Text).Trim())
        Refresh-Status
        return
    }
    # 能走到这里说明进程确实存在, 点“应用设置”同样视为确认动作
    $typed = ([string]$cboProc.Text).Trim()
    if ($typed -notmatch '[\*\?\[\]]') { Save-ProcHistory $typed }
    $mask = Get-AffinityFromChecks
    $priName = Get-PriorityFromCombo
    if ($mask -eq 0) {
        Write-Log '警告: 未勾选任何核心, 已跳过亲和性设置'
    }
    foreach ($p in $procs) {
        # 优先级与亲和性分开设置, 一个失败不影响另一个
        if ($priName) {
            try {
                $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::$priName
                Write-Log ('已设置优先级 PID={0} -> {1}' -f $p.Id, $priName)
            } catch {
                Write-Log ('优先级失败 PID={0}: {1}' -f $p.Id, $_.Exception.Message)
                Write-AdminHint $_.Exception.Message
            }
        }
        if ($mask -ne 0) {
            try {
                $p.ProcessorAffinity = [IntPtr]$mask
                Write-Log ('已设置相关性 PID={0} -> 0x{1}' -f $p.Id, $mask.ToString('X'))
            } catch {
                Write-Log ('相关性失败 PID={0}: {1}' -f $p.Id, $_.Exception.Message)
                Write-AdminHint $_.Exception.Message
            }
        }
    }
    Refresh-Status
}

function Write-AdminHint([string]$exMsg) {
    if ($exMsg -match 'Access' -or $exMsg -match '拒绝访问' -or $exMsg -match '拒接访问') {
        if (-not $script:IsAdmin) {
            Write-Log '提示: 目标进程以管理员权限运行, 请点“以管理员重启”后重试'
        } else {
            Write-Log '提示: 已具管理员权限仍被拒绝, 目标进程可能受反作弊/保护锁住'
        }
    }
}

function Hide-ToTray {
    $form.WindowState = 'Normal'
    $form.Hide()
    $notify.Visible = $true
    $notify.BalloonTipText = $script:AppTitle + ' 已在后台运行'
    $notify.BalloonTipTitle = $script:AppTitle
    $notify.ShowBalloonTip(1200)
}

function Show-FromTray {
    $form.Show()
    $form.WindowState = 'Normal'
    $form.Activate()
}

function Test-AutoStart {
    try {
        $v = (Get-ItemProperty -Path $script:RunKey -Name $script:RunValue -ErrorAction SilentlyContinue).$script:RunValue
        return [bool]$v
    } catch { return $false }
}

function Set-AutoStart([bool]$enable) {
    try {
        if ($enable) {
            if ($script:RunningExe) {
                # 打包成 EXE 运行: 自启直接指向 EXE, 不经过 powershell.exe
                $cmd = '"{0}" -StartMinimized' -f $script:RunningExe
            } else {
                # 以脚本运行: 指向 powershell.exe -File
                $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -StartMinimized' -f $script:ScriptPath
            }
            Set-ItemProperty -Path $script:RunKey -Name $script:RunValue -Value $cmd
            Write-Log ('已开启开机自启 -> ' + $cmd)
        } else {
            if (Test-Path $script:RunKey) {
                Remove-ItemProperty -Path $script:RunKey -Name $script:RunValue -ErrorAction SilentlyContinue
            }
            Write-Log '已关闭开机自启'
        }
    } catch {
        Write-Log ('自启设置失败: ' + $_.Exception.Message)
    }
}

function Invoke-RelaunchElevated {
    if ($script:IsAdmin) { Write-Log '当前已是管理员权限, 无需重启'; return }
    try {
        if ($script:RunningExe) {
            Start-Process -FilePath $script:RunningExe -Verb RunAs -ErrorAction Stop
        } else {
            Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File', $script:ScriptPath) -Verb RunAs -ErrorAction Stop
        }
        Write-Log '已请求以管理员身份重新启动, 当前窗口将关闭'
        try { $script:SingleMutex.ReleaseMutex() } catch { }
        $script:AllowExit = $true
        $form.Close()
    } catch {
        Write-Log ('管理员重启失败(可能取消了 UAC): ' + $_.Exception.Message)
    }
}

# ================= 事件绑定 =================
$btnApply.Add_Click({ Invoke-Apply })
$btnRefresh.Add_Click({ Confirm-ProcName })
$btnDelProc.Add_Click({ Remove-SelectedProcHistory })

# 输入过程只刷新运行状态, 不写记忆
$cboProc.Add_TextChanged({ Refresh-Status })

# 回车 = 确认当前输入; 列表展开时 Delete = 删除高亮条目
$cboProc.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
        $e.SuppressKeyPress = $true
        Confirm-ProcName
    } elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Delete -and $cboProc.DroppedDown -and $cboProc.SelectedIndex -ge 0) {
        $e.SuppressKeyPress = $true
        Remove-ProcHistory ([string]$cboProc.Items[$cboProc.SelectedIndex])
    }
})

# 从下拉列表选中条目也算确认: 此时 Text 还未刷新, 取已更新的 SelectedIndex
$cboProc.Add_SelectionChangeCommitted({
    $idx = $cboProc.SelectedIndex
    if ($idx -ge 0) { Confirm-ProcName ([string]$cboProc.Items[$idx]) } else { Confirm-ProcName }
})

# 焦点在编辑区时 Enter 也可能只体现在 KeyPress, 补一道; 去重使得重复触发无副作用
$cboProc.Add_KeyPress({
    param($sender, $e)
    if ([int]$e.KeyChar -eq 13) {
        $e.Handled = $true
        Confirm-ProcName
    }
})

$chkAutoStart.Add_Click({ Set-AutoStart $chkAutoStart.Checked })

$form.Add_Resize({
    if ($form.WindowState -eq 'Minimized') { Hide-ToTray }
})

$form.Add_FormClosing([System.Windows.Forms.FormClosingEventHandler]{
    param($sender, $e)
    if (-not $script:AllowExit) {
        $e.Cancel = $true
        Hide-ToTray
    } else {
        $notify.Visible = $false
    }
})

# ---------- 监控定时器 ----------
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 3000
$timer.Add_Tick({
    if ($chkMonitor.Checked) {
        $procs = Get-TargetProcesses
        foreach ($p in $procs) {
            try {
                $mask = Get-AffinityFromChecks
                $priName = Get-PriorityFromCombo
                if ($priName) { $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::$priName }
                if ($mask -ne 0) { $p.ProcessorAffinity = [IntPtr]$mask }
            } catch { }
        }
    }
    Refresh-Status
})
$timer.Start()

# ================= 启动 =================
# 同步开机自启复选框状态
$chkAutoStart.Checked = Test-AutoStart

Init-ProcCombo
Refresh-Status
Write-Log ('工具已启动, 逻辑核心 {0} 个, 当前权限: {1}' -f $logicalProcessors, ($(if ($script:IsAdmin) {'管理员'} else {'普通'})))
if ($script:ElevCancel) {
    Write-Log ('默认提权启动未完成(可点“以管理员重启”): ' + $script:ElevCancel)
}

if ($StartMinimized) {
    Hide-ToTray
} else {
    $form.Show()
}

[System.Windows.Forms.Application]::Run($form)
$notify.Visible = $false
$timer.Stop()
try { $script:SingleMutex.ReleaseMutex() } catch { }
try { $script:SingleMutex.Close() } catch { }
