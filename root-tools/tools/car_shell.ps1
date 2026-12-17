param(
    [Parameter(Mandatory = $true)][string]$Ip,
    [int]$Port = 4444,
    [string[]]$Cmds,
    [switch]$Interactive,
    [double]$WarmupSec = 4.0,   # 原包要求:连接后必须等 ~4 秒再发命令
    [double]$IdleSec = 3.0,     # 每条命令后,静默这么久视为输出结束
    [int]$TimeoutSec = 40       # 单条命令的最长等待
)
# car_shell.ps1 — car_shell.py 的 PowerShell 等效工具（本机无 Python）
#   一次性 root shell 连接:4444 = ESP32 载荷(任何 TCP 连接都会消耗它!),4445 = 固化后的常驻服务
#   警告:对 4444 要么直接正式连接,要么完全不碰——不要先探测端口
# 用法:
#   .\car_shell.ps1 -IP 192.168.137.25 -Port 4444 -Cmds "id"
#   .\car_shell.ps1 -IP <车机IP> -Port 4444 -Cmds "id","uname -a","mount -o remount,rw /"
#   多条命令 = 同一条 -Cmds 字符串内用换行分隔(如从 er6固化序列.md 复制粘贴)
#   .\car_shell.ps1 -IP <车机IP> -Port 4445 -Interactive

$ErrorActionPreference = 'Stop'
$client = New-Object System.Net.Sockets.TcpClient
try {
    $iar = $client.BeginConnect($Ip, $Port, $null, $null)
    if (-not $iar.AsyncWaitHandle.WaitOne(15000)) { throw '连接超时(15s):端口未开放或不可达' }
    $client.EndConnect($iar)
} catch {
    Write-Host "TCP 连接 $Ip`:$Port 失败:$($_.Exception.Message)"
    Write-Host '注意:4444 是一次性会话,本次尝试若已建立 TCP 连接则已消耗,重连需重新冷启动车机。'
    exit 1
}
Write-Host "已连接 $Ip`:$Port —— 握手等待 $WarmupSec 秒(勿提前发命令)"
$stream = $client.GetStream()
Start-Sleep -Seconds ([Math]::Ceiling($WarmupSec))

$script:start = Get-Date
function Recv-UntilIdle {
    param([double]$Timeout)
    $buf = New-Object byte[] 8192
    $sb = New-Object System.Text.StringBuilder
    $script:start = Get-Date
    while ($true) {
        $task = $stream.ReadAsync($buf, 0, $buf.Length)
        while (-not $task.AsyncWaitHandle.WaitOne(200)) {
            if (((Get-Date) - $script:start).TotalSeconds -gt $Timeout) { try { $client.Close() } catch {}; break }
        }
        $n = 0
        if ($task.AsyncWaitHandle.WaitOne(0)) { try { $n = $task.Result } catch { $n = 0 } }
        if ($n -le 0) { return $sb.ToString() }   # 对端关闭/超时
        [void]$sb.Append([System.Text.Encoding]::UTF8.GetString($buf, 0, $n))
        $script:start = Get-Date
    }
}

$pre = Recv-UntilIdle 1.0
if ($pre.Trim()) { Write-Host '--- 连接期输出 ---'; Write-Host $pre }

$cmds = @()
if ($Cmds) { foreach ($c in $Cmds) { foreach ($l in ($c -split "`r?`n")) { if ($l.Trim()) { $cmds += $l } } } }

if ($Interactive) {
    Write-Host '交互模式:输入命令回车发送,Ctrl+C 退出'
    while ($true) {
        $line = Read-Host 'cmd>'
        if (-not $line) { continue }
        $b = [System.Text.Encoding]::UTF8.GetBytes($line + "`n")
        $stream.Write($b, 0, $b.Length)
        Write-Host (Recv-UntilIdle $IdleSec)
    }
} elseif ($cmds.Count -gt 0) {
    foreach ($cmd in $cmds) {
        Write-Host "`n===> $cmd"
        $b = [System.Text.Encoding]::UTF8.GetBytes($cmd + "`n")
        try { $stream.Write($b, 0, $b.Length) } catch { Write-Host '发送失败(会话已终止)'; break }
        $r = Recv-UntilIdle $TimeoutSec
        if ($r.Trim()) { Write-Host $r.TrimEnd() } else { Write-Host '(无输出)' }
    }
} else {
    Write-Host '未给 -Cmds:仅测连接,握手期输出如上。'
}
try { $client.Close() } catch {}
Write-Host "`n连接已关闭。4444 会话到此消耗;4445 常驻服务断开后约 1 秒自动重绑,可立即重连。"
