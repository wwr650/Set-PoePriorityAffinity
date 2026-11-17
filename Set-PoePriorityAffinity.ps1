<#
.SYNOPSIS
    监控 PathOfExile_x64.exe 进程,自动将其优先级设为“低于正常”,
    并将处理器相关性设置为“取消勾选最后两个核心”。

.DESCRIPTION
    - 优先级:BelowNormal(低于正常)
    - 处理器相关性:保留前面的核心,屏蔽最后两个逻辑核心
      (16 核时掩码为 0x3FFF,即勾选 0-13,取消 14-15)
    - 脚本会先处理已存在的进程,然后每隔 IntervalSeconds 秒轮询一次,
      对新出现的进程自动应用设置。已处理过的进程会跳过,避免重复设置。

.PARAMETER ProcessName
    进程名(不含 .exe),默认 PathOfExile_x64

.PARAMETER IntervalSeconds
    轮询间隔秒数,默认 3

.PARAMETER Once
    只处理当前已存在的进程一次,不进入持续监控循环

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Set-PoePriorityAffinity.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Set-PoePriorityAffinity.ps1 -Once
#>

param(
    [string]$ProcessName = 'PathOfExile_x64',
    [int]$IntervalSeconds = 3,
    [switch]$Once
)

# 逻辑核心总数
$logicalProcessors = [int](Get-CimInstance Win32_ComputerSystem).NumberOfLogicalProcessors
if ($logicalProcessors -lt 3) {
    Write-Error "逻辑核心数过少($logicalProcessors),无法取消最后两个核心。"
    exit 1
}

# 计算亲和性掩码:屏蔽最后两个核心 => 保留前 (总数-2) 个核心
# 例如 16 核 => (1<<14)-1 = 0x3FFF (bit 0-13)
$keepCores = $logicalProcessors - 2
$affinityMask = ([long](1) -shl $keepCores) - 1
$affinityIntPtr = [IntPtr]$affinityMask

Write-Host "逻辑核心总数 : $logicalProcessors (编号 0-$($logicalProcessors-1))"
Write-Host "保留核心     : 0-$($keepCores-1)  (取消最后两个: $($keepCores)-$($logicalProcessors-1))"
Write-Host "亲和性掩码   : 0x$($affinityMask.ToString('X')) ($affinityMask)"
Write-Host "目标优先级   : BelowNormal (低于正常)"
Write-Host "进程名       : $ProcessName"
Write-Host "-----------------------------------------"

# 记录已处理过的进程 (名称+启动时间),避免重复设置
$processed = @{}

function Apply-Settings {
    param([System.Diagnostics.Process]$Proc)

    $key = '{0}|{1}' -f $Proc.ProcessName, $Proc.StartTime.ToString('o')
    if ($script:processed.ContainsKey($key)) { return }

    try {
        # 用 PID 重新获取进程对象以拿到可写句柄
        $p = Get-Process -Id $Proc.Id -ErrorAction Stop

        # 1) 优先级:低于正常
        $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal

        # 2) 处理器相关性:取消最后两个核心
        $p.ProcessorAffinity = $affinityIntPtr

        $script:processed[$key] = $true
        Write-Host ("[已设置] PID={0}  优先级=BelowNormal  相关性=0x{1}" -f `
            $p.Id, $affinityMask.ToString('X'))
    }
    catch {
        Write-Warning ("[失败] PID={0} : {1}" -f $Proc.Id, $_.Exception.Message)
    }
}

function Scan-And-Apply {
    $procs = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue
    if (-not $procs) { return $false }
    foreach ($proc in $procs) {
        Apply-Settings -Proc $proc
    }
    return $true
}

if ($Once) {
    if (-not (Scan-And-Apply)) {
        Write-Host "未发现正在运行的 $ProcessName 进程。"
    }
    exit 0
}

Write-Host "开始持续监控(每 $IntervalSeconds 秒检查一次)。按 Ctrl+C 退出。"
while ($true) {
    Scan-And-Apply
    Start-Sleep -Seconds $IntervalSeconds
}
