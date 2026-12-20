#Requires -Version 5.1
<#
.SYNOPSIS
    家庭网络一键体检：分层测内网 / DNS / 公网 / 出口 / 终端，并给出判定与建议。

.DESCRIPTION
    覆盖场景：卡顿、掉线、网页转圈、Wi-Fi 弱、能 ping 通打不开网页、带宽不足、代理残留、IPv6 半通、MTU 异常、双 NAT。

    用法示例：
        .\netcheck.ps1                      # 标准体检（约 60 秒）
        .\netcheck.ps1 -Quick               # 快速体检（约 20 秒，不测速不 tracert）
        .\netcheck.ps1 -MonitorSeconds 600  # 持续盯 10 分钟，抓"卡顿/掉线"现场
        .\netcheck.ps1 -RouterData          # 体检后交互式录入光猫数据，给出光路判定
        .\netcheck.ps1 -PingCount 100       # 加大采样量，看丢包更准

.PARAMETER MonitorSeconds
    持续监控时长（秒）。>0 时进入监控模式，输出 CSV，统计丢包、最长断流、公网 IP 变化次数。

.PARAMETER RouterData
    体检结束后提示手工录入 4 个光猫指标（在线时长 / 收光功率 / 失败原因 / LAN 协商速率），自动判定光路与重拨。

.NOTES
    只读诊断脚本：不改任何系统设置，不安装软件，不上传数据。网络报告保存在本目录。
#>
[CmdletBinding()]
param(
    [string]$Gateway,
    [string[]]$PublicTargets = @('223.5.5.5', '119.29.29.29', '223.6.6.6', '180.76.76.76'),
    [int]$PingCount = 30,
    [string[]]$DnsDomains = @('www.baidu.com', 'www.qq.com', 'www.taobao.com', 'github.com', 'www.12306.cn'),
    [int]$MonitorSeconds = 0,
    [int]$MonitorInterval = 1,
    [switch]$RouterData,
    [switch]$SkipSpeedTest,
    [switch]$SkipTracert,
    [switch]$Quick,
    [double]$PonRxWarnDbm = -25.0,
    [double]$PonRxCriticalDbm = -27.0,
    [string]$OutDir = $PSScriptRoot
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
if (-not $OutDir) { $OutDir = (Get-Location).Path }
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }
if ($Quick) { $PingCount = [Math]::Min($PingCount, 15); $SkipSpeedTest = $true; $SkipTracert = $true }

# ---------------------------------------------------------------- 输出与报告
$script:Lines = New-Object System.Collections.Generic.List[string]
$script:Findings = New-Object System.Collections.Generic.List[object]

function Out-Line {
    param([string]$Text = '', [string]$Color = 'Gray')
    $script:Lines.Add($Text)
    Write-Host $Text -ForegroundColor $Color
}
function Section {
    param([string]$Title)
    if (-not $script:SectionNo) { $script:SectionNo = 0 }
    $script:SectionNo++
    $clean = $Title -replace '^\d+\.\s*', ''
    Out-Line ''
    Out-Line ('─' * 66) 'DarkCyan'
    Out-Line ("  $($script:SectionNo). $clean") 'Cyan'
    Out-Line ('─' * 66) 'DarkCyan'
}
function Get-DisplayWidth {
    param([string]$Text)
    $w = 0
    foreach ($ch in $Text.ToCharArray()) { if ([int]$ch -gt 127) { $w += 2 } else { $w += 1 } }
    return $w
}
function Item {
    param([string]$Label, [string]$Value, [string]$Color = 'Gray')
    $pad = ' ' * [Math]::Max(2, 22 - (Get-DisplayWidth $Label))
    Out-Line ("  " + $Label + $pad + ": " + $Value) $Color
}
function Add-Finding {
    param([string]$Level, [string]$Text, [string]$Advice)
    $script:Findings.Add([pscustomobject]@{ Level = $Level; Text = $Text; Advice = $Advice })
}
function Verdict-Color([string]$Level) {
    switch ($Level) { 'BAD' { 'Red' } 'WARN' { 'Yellow' } 'INFO' { 'Gray' } default { 'Green' } }
}

# ---------------------------------------------------------------- 基础测量
function Invoke-PingSeries {
    param([string]$Target, [int]$Count = 30, [int]$TimeoutMs = 1000, [int]$IntervalMs = 200)
    $ping = New-Object System.Net.NetworkInformation.Ping
    $rtts = New-Object System.Collections.Generic.List[double]
    $sent = 0; $recv = 0; $burst = 0; $maxBurst = 0
    for ($i = 0; $i -lt $Count; $i++) {
        $sent++
        $r = $null
        try { $r = $ping.Send($Target, $TimeoutMs) } catch { $r = $null }
        if ($r -and $r.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
            $recv++; $rtts.Add([double]$r.RoundtripTime); $burst = 0
        }
        else {
            $burst++
            if ($burst -gt $maxBurst) { $maxBurst = $burst }
        }
        if ($IntervalMs -gt 0) { Start-Sleep -Milliseconds $IntervalMs }
    }
    $min = $null; $avg = $null; $max = $null; $jit = $null
    if ($rtts.Count -gt 0) {
        $m = $rtts | Measure-Object -Minimum -Maximum -Average
        $min = [math]::Round($m.Minimum, 1); $max = [math]::Round($m.Maximum, 1); $avg = [math]::Round($m.Average, 1)
        if ($rtts.Count -gt 1) {
            $diffs = for ($k = 1; $k -lt $rtts.Count; $k++) { [math]::Abs($rtts[$k] - $rtts[$k - 1]) }
            $jit = [math]::Round(($diffs | Measure-Object -Average).Average, 1)
        }
        else { $jit = 0 }
    }
    [pscustomobject]@{
        Target = $Target; Sent = $sent; Recv = $recv
        Loss = $(if ($sent -gt 0) { [math]::Round(100 * ($sent - $recv) / $sent, 1) } else { 100 })
        Min = $min; Avg = $avg; Max = $max; Jitter = $jit
        MaxBurstSec = [math]::Round($maxBurst * (($TimeoutMs + $IntervalMs) / 1000.0), 1)
        Raw = $rtts
    }
}

function Test-TcpConnect {
    param([string]$HostName, [int]$Port = 443, [int]$TimeoutMs = 3000)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($HostName, $Port)
        if ($task.Wait($TimeoutMs) -and $client.Connected) {
            [pscustomobject]@{ Ok = $true; Ms = $sw.ElapsedMilliseconds }
        }
        else { [pscustomobject]@{ Ok = $false; Ms = $null } }
    }
    catch { [pscustomobject]@{ Ok = $false; Ms = $null } }
    finally { $client.Close() }
}

function Test-Mtu {
    param([string]$Target = '223.5.5.5')
    foreach ($sz in @(1472, 1464, 1450, 1400, 1300)) {
        $out = (& ping.exe -n 2 -f -l $sz -w 1500 $Target 2>&1 | Out-String)
        if ($out -match 'TTL=|ttl=') { return ($sz + 28) }
    }
    return $null
}

function Get-DnsTiming {
    param([string]$Name, [string]$Server)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        if ($Server) { $null = Resolve-DnsName -Name $Name -Server $Server -DnsOnly -QuickTimeout -ErrorAction Stop }
        else { $null = Resolve-DnsName -Name $Name -DnsOnly -QuickTimeout -ErrorAction Stop }
        [pscustomobject]@{ Ok = $true; Ms = $sw.ElapsedMilliseconds }
    }
    catch { [pscustomobject]@{ Ok = $false; Ms = $sw.ElapsedMilliseconds } }
}

function Test-DownloadSpeed {
    param([string]$Url, [int]$Seconds = 8)
    if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) { return $null }
    $raw = (& curl.exe -s -o NUL -w '%{http_code} %{speed_download} %{size_download}' --max-time $Seconds $Url 2>$null)
    $parts = ("$raw").Trim() -split '\s+'
    if ($parts.Count -lt 3) { return $null }
    $code = $parts[0]; $v = 0.0; $size = 0.0
    if ($code -ne '200') { return $null }
    if (-not [double]::TryParse($parts[1], [ref]$v)) { return $null }
    if (-not [double]::TryParse($parts[2], [ref]$size)) { return $null }
    if ($size -lt 2MB) { return $null }   # 下载量太小说明被重定向或限速，忽略
    if ($v -gt 1000) { return [math]::Round($v * 8 / 1000000, 1) }
    return $null
}

function Get-PublicIp {
    foreach ($u in @('https://api.ipify.org', 'http://ip.3322.net', 'http://members.3322.org/dyndns/getip')) {
        if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
            $t = (& curl.exe -s --max-time 5 $u 2>$null)
            if ("$t" -match '(\d{1,3}(\.\d{1,3}){3})') { return $Matches[1] }
        }
    }
    return $null
}

function Get-WifiInfo {
    $txt = (netsh wlan show interfaces 2>$null) -join "`n"
    if (-not $txt) { return $null }
    $res = @{}
    foreach ($line in ($txt -split "`r?`n")) {
        if ($line -match '^\s*(SSID|信号|Signal|BSSID|接收速率|发送速率|Receive rate|Transmit rate|信道|Channel|身份验证|Authentication|状态|State)\s*:\s*(.+?)\s*$') {
            $k = $Matches[1]; $v = $Matches[2]
            if (-not $res.ContainsKey($k)) { $res[$k] = $v }
        }
    }
    if (-not $res.ContainsKey('SSID')) { return $null }
    return $res
}

function Get-ProxyState {
    $state = @{}
    $reg = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
    $state['WinINET'] = if ($reg -and $reg.ProxyEnable -eq 1) { "$($reg.ProxyServer)" } else { $null }
    $wo = (netsh winhttp show proxy 2>$null | Out-String)
    $state['WinHTTP'] = if ($wo -match '(?im)^\s*(代理服务器|Proxy Server\(s\))\s*:\s*(\S+)') { $Matches[2] } else { $null }
    $vpns = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'Up' -and ($_.Name + ' ' + $_.InterfaceDescription) -match 'VPN|TAP|WireGuard|Tailscale|ZeroTier|Clash|TUN|Npcap'
    } | Select-Object -ExpandProperty Name
    $state['VpnAdapters'] = @($vpns)
    $ports = @(7890, 7897, 10808, 10809, 1080, 8889)
    $state['ProxyPorts'] = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object { $ports -contains $_.LocalPort } | Select-Object -ExpandProperty LocalPort -Unique)
    return $state
}

function Get-ExternalRouterInfo {
    param([string]$Host_, [int]$TimeoutMs = 3000)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $r = Invoke-WebRequest -Uri "http://$Host_/" -TimeoutSec ([Math]::Ceiling($TimeoutMs / 1000)) -UseBasicParsing -ErrorAction Stop
        $title = [regex]::Match($r.Content, '(?is)<title>(.*?)</title>').Groups[1].Value.Trim()
        $brand = '未知'
        if ($r.Content -match 'ZXHN|ZTE|中兴') { $brand = '中兴 ZTE' }
        elseif ($r.Content -match 'HUAWEI|华为|EchoLife') { $brand = '华为' }
        elseif ($r.Content -match 'TP-LINK|tplink') { $brand = 'TP-LINK' }
        elseif ($r.Content -match 'Xiaomi|小米|miwifi') { $brand = '小米' }
        elseif ($r.Content -match 'H3C|华三') { $brand = 'H3C' }
        elseif ($r.Content -match 'ASUS|华硕') { $brand = '华硕' }
        elseif ($r.Content -match 'Tenda|腾达') { $brand = '腾达' }
        [pscustomobject]@{ Reachable = $true; Ms = $sw.ElapsedMilliseconds; Title = $title; Brand = $brand }
    }
    catch {
        [pscustomobject]@{ Reachable = $false; Ms = $sw.ElapsedMilliseconds; Title = ''; Brand = '' }
    }
}

# ---------------------------------------------------------------- 0. 环境
$env0 = [pscustomobject]@{ Time = (Get-Date) }
Section '0. 体检环境'
Out-Line ("  时间      : " + $env0.Time.ToString('yyyy-MM-dd HH:mm:ss'))
Out-Line ("  计算机    : " + $env:COMPUTERNAME + "   系统: " + [System.Environment]::OSVersion.VersionString)

$upAdapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object Status -eq 'Up')
foreach ($a in $upAdapters) {
    $kind = if ($a.PhysicalMediaType -match 'Native 802.11' -or $a.InterfaceDescription -match 'Wireless|Wi-Fi|802.11') { '无线' } else { '有线' }
    Item "网卡[$kind]" ("{0} / {1} / {2}" -f $a.Name, $a.LinkSpeed, $a.InterfaceDescription)
}

$cfg = $null
# 多网卡/VPN/虚拟网卡环境下，优先选择路由度量值最低的 IPv4 默认路由。
$defaultRoutes = @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Where-Object { $_.State -eq 'Alive' } |
    Sort-Object @{ Expression = { [int]$_.RouteMetric + [int]$_.InterfaceMetric } })
foreach ($route in $defaultRoutes) {
    $candidate = Get-NetIPConfiguration -InterfaceIndex $route.InterfaceIndex -ErrorAction SilentlyContinue |
        Where-Object { $_.NetAdapter.Status -eq 'Up' -and $_.IPv4Address -and $_.IPv4DefaultGateway } |
        Select-Object -First 1
    if ($candidate) { $cfg = $candidate; break }
}
if (-not $cfg) {
    $cfg = Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object {
        $_.NetAdapter.Status -eq 'Up' -and $_.IPv4Address -and $_.IPv4DefaultGateway
    } | Select-Object -First 1
}
if (-not $cfg) {
    Out-Line '  未找到可用的 IPv4 默认网关连接，请检查网线/Wi-Fi 是否连通。' 'Red'
}
$localIp = if ($cfg) { $cfg.IPv4Address.IPAddress } else { $null }
$gw = if ($Gateway) { $Gateway } elseif ($cfg) { $cfg.IPv4DefaultGateway.NextHop } else { $null }
$sysDns = if ($cfg) { @($cfg.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ -match '^\d' }) } else { @() }
$ifAlias = if ($cfg) { $cfg.InterfaceAlias } else { '' }

Item '本机 IP' "$localIp （$ifAlias）"
Item '默认网关' "$gw"
Item '系统 DNS' ($(if ($sysDns.Count) { $sysDns -join ', ' } else { '（未配置，使用网关）' }))

$wifi = Get-WifiInfo
if ($wifi) {
    $sig = if ($wifi['信号']) { $wifi['信号'] } elseif ($wifi['Signal']) { $wifi['Signal'] } else { '' }
    $rxRate = if ($wifi['接收速率']) { $wifi['接收速率'] } elseif ($wifi['Receive rate']) { $wifi['Receive rate'] } else { '-' }
    $txRate = if ($wifi['发送速率']) { $wifi['发送速率'] } elseif ($wifi['Transmit rate']) { $wifi['Transmit rate'] } else { '-' }
    $channel = if ($wifi['信道']) { $wifi['信道'] } elseif ($wifi['Channel']) { $wifi['Channel'] } else { '-' }
    Item 'Wi-Fi' ("SSID={0}  信号={1}  接收/发送={2}/{3}  信道={4}" -f $wifi['SSID'], $sig, $rxRate, $txRate, $channel)
}
else { Item 'Wi-Fi' '未连接无线（有线接入）' }

$proxy = Get-ProxyState
if ($proxy['WinINET'] -or $proxy['WinHTTP'] -or $proxy['VpnAdapters'].Count -gt 0) {
    Item '代理/VPN' ("系统代理={0} WinHTTP={1} VPN网卡={2} 代理端口={3}" -f `
            $(if ($proxy['WinINET']) { $proxy['WinINET'] } else { '关' }), `
            $(if ($proxy['WinHTTP']) { $proxy['WinHTTP'] } else { '关' }), `
        ($(if ($proxy['VpnAdapters'].Count) { $proxy['VpnAdapters'] -join ',' } else { '无' })), `
        ($(if ($proxy['ProxyPorts'].Count) { ($proxy['ProxyPorts'] -join ',') } else { '无' }))) 'Yellow'
    Add-Finding 'WARN' "检测到代理或 VPN 痕迹（$($proxy['WinINET'])$($proxy['WinHTTP'])$($proxy['VpnAdapters'] -join ',')）" '先关掉代理/VPN 软件并清空系统代理，再复测；很多"网页卡但 ping 正常"就是它'
}
else { Item '代理/VPN' '未发现' }

$v6 = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object {
        $_.IPAddress -notmatch '^(fe80|::1)' -and $_.PrefixOrigin -in @('RouterAdvertisement', 'Dhcp')
    })
if ($v6.Count -eq 0) {
    Item 'IPv6' '未获取地址（仅 IPv4）' 'Gray'
}
else {
    $v6ok = $false; $v6ms = $null
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        $sw6 = [System.Diagnostics.Stopwatch]::StartNew()
        $code = (& curl.exe -6 -s -o NUL -w '%{http_code}' --max-time 6 http://ipv6.baidu.com 2>$null)
        $v6ms = $sw6.ElapsedMilliseconds
        if ("$code" -match '^(200|30\d|403)$') { $v6ok = $true }
    }
    Item 'IPv6' ("已分配 {0}  连通性={1} {2}ms" -f $v6[0].IPAddress, $(if ($v6ok) { '通' } else { '不通' }), $v6ms) $(if ($v6ok) { 'Gray' } else { 'Yellow' })
    if (-not $v6ok) {
        Add-Finding 'WARN' '拿到 IPv6 地址但 IPv6 访问不通（半通状态）' '这种状态会让浏览器优先走 IPv6 然后超时重试，表现为"打开慢半拍"。可在路由器关掉 IPv6 或让运营商修好'
    }
}

# ---------------------------------------------------------------- 1. 内网层
Section '1. 内网层（本机 → 网关）'
$gwStat = $null
if ($gw) {
    $arp = Get-NetNeighbor -IPAddress $gw -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($arp) { Item '网关 MAC' ("{0} ({1})" -f $arp.LinkLayerAddress, $arp.State) }
    $gwStat = Invoke-PingSeries -Target $gw -Count $PingCount -TimeoutMs 1000 -IntervalMs 100
    Item '丢包率' ("{0}%   ({1}/{2})" -f $gwStat.Loss, ($gwStat.Sent - $gwStat.Recv), $gwStat.Sent) $(if ($gwStat.Loss -gt 1) { 'Red' } else { 'Green' })
    Item '延迟 最小/平均/最大' ("{0} / {1} / {2} ms" -f $gwStat.Min, $gwStat.Avg, $gwStat.Max)
    Item '抖动' ("{0} ms   最长连续超时 {1}s" -f $gwStat.Jitter, $gwStat.MaxBurstSec)
    $gwTcp = Test-TcpConnect -HostName $gw -Port 80 -TimeoutMs 3000
    Item '网关管理页 TCP 80' $(if ($gwTcp.Ok) { "$($gwTcp.Ms) ms" } else { '连不上' })

    if ($gwStat.Loss -gt 1) {
        Add-Finding 'BAD' ("到网关丢包 {0}%" -f $gwStat.Loss) '内网问题优先查：网线水晶头老化 / Wi-Fi 信号弱 / 路由器 CPU 被占（看是否有 BT、PCDN、NAS 满速）'
    }
    elseif ($gwStat.Avg -gt 5) {
        Add-Finding 'WARN' ("到网关平均延迟 {0} ms 偏高" -f $gwStat.Avg) '有线正常应 ≤1ms。若是 Wi-Fi，靠近路由器复测；若有线也高，可能是网线或路由器负载'
    }
    else {
        Add-Finding 'OK' ("内网健康：到网关丢包 {0}%，平均 {1} ms" -f $gwStat.Loss, $gwStat.Avg) '内网这一段没问题，重点看出口和公网'
    }
}

# ---------------------------------------------------------------- 2. DNS
Section '2. DNS 解析'
$dnsRows = @()
foreach ($d in $DnsDomains) {
    $bySys = Get-DnsTiming -Name $d -Server $null
    $byPub = Get-DnsTiming -Name $d -Server '223.5.5.5'
    $dnsRows += [pscustomobject]@{ Domain = $d; Sys = $bySys; Pub = $byPub }
    $c = if (-not $bySys.Ok) { 'Red' } elseif ($bySys.Ms -gt 300) { 'Yellow' } else { 'Green' }
    Out-Line ("  {0,-20} 系统DNS: {1,-12} 指定223.5.5.5: {2}" -f $d, $(if ($bySys.Ok) { "$($bySys.Ms) ms" } else { '失败' }), $(if ($byPub.Ok) { "$($byPub.Ms) ms" } else { '失败' })) $c
}
$sysFail = @($dnsRows | Where-Object { -not $_.Sys.Ok }).Count
$sysSlow = @($dnsRows | Where-Object { $_.Sys.Ok -and $_.Sys.Ms -gt 300 }).Count
$pubFail = @($dnsRows | Where-Object { -not $_.Pub.Ok }).Count
if ($sysFail -gt 0) {
    Add-Finding 'BAD' ("系统 DNS 有 {0} 个域名解析失败" -f $sysFail) '换 DNS：首选 223.5.5.5 / 119.29.29.29，或把 DNS 改成网关。典型表现就是"能 ping 通，网页打不开"'
}
elseif ($sysSlow -gt 0) {
    Add-Finding 'WARN' ("系统 DNS 有 {0} 个域名解析超过 300ms" -f $sysSlow) 'DNS 慢会表现为"点开网页先卡半秒"。建议换公共 DNS 或检查光猫 DNS'
}
else {
    Add-Finding 'OK' 'DNS 解析正常' ''
}
if ($pubFail -gt 0 -and $sysFail -eq 0) { Add-Finding 'INFO' '公共 DNS 解析异常但系统 DNS 正常' '可能只是 223.5.5.5 被限流，可忽略' }

# ---------------------------------------------------------------- 3. 公网层
Section '3. 公网层（本机 → 互联网）'
$pubStats = @()
foreach ($t in $PublicTargets) {
    $st = Invoke-PingSeries -Target $t -Count ([Math]::Max(10, [int]($PingCount / 2))) -TimeoutMs 1000 -IntervalMs 100
    $pubStats += $st
    $latStr = if ($null -ne $st.Avg) { "$($st.Min)/$($st.Avg)/$($st.Max)" } else { '-' }
    $c = if ($st.Recv -eq 0) { 'DarkGray' } elseif ($st.Loss -ge 20) { 'Red' } elseif ($st.Loss -gt 1) { 'Yellow' } else { 'Green' }
    $tail = if ($st.Recv -eq 0) { '（该地址不响应 ICMP，已忽略）' } else { '' }
    Out-Line ("  {0,-16} 丢包 {1,5}%   延迟 {2} ms   抖动 {3} ms   最长连超 {4}s{5}" -f `
            $t, $st.Loss, $latStr, $st.Jitter, $st.MaxBurstSec, $tail) $c
}
# 只把"有响应"的目标计入结论，避免某些公共地址屏蔽 ICMP 造成误判
$alive = @($pubStats | Where-Object { $_.Recv -gt 0 })
$dead = @($pubStats | Where-Object { $_.Recv -eq 0 })
$avgLoss = if ($alive.Count -gt 0) { [math]::Round((($alive | Measure-Object Loss -Average).Average), 1) } else { 100 }
$worstBurst = if ($alive.Count -gt 0) { ($alive | Measure-Object MaxBurstSec -Maximum).Maximum } else { 0 }
$avgLat = if ($alive.Count -gt 0) { [math]::Round((($alive | Measure-Object Avg -Average).Average), 0) } else { $null }
if ($dead.Count -gt 0 -and $alive.Count -gt 0) {
    Out-Line ("  提示：{0} 个目标不响应 ICMP（不影响判定，已剔除）" -f $dead.Count) 'DarkGray'
}

if ($gwStat -and $gwStat.Loss -le 1) {
    if ($avgLoss -ge 5) {
        Add-Finding 'BAD' ("公网平均丢包 {0}%，网关却 0 丢包" -f [math]::Round($avgLoss, 1)) '断点在出口以外：光路 / 运营商 / 光猫 WAN 会话。看第 5 节的光猫判定，必要时报修'
    }
    elseif ($worstBurst -ge 2) {
        Add-Finding 'WARN' ("出现最长 {0}s 的连续丢包，但同时段其他包正常" -f $worstBurst) '这是"秒级全断"特征：典型为宽带重拨、光路瞬断。用 -MonitorSeconds 600 抓现场后再定'
    }
    elseif ($avgLat -and $avgLat -gt 80) {
        Add-Finding 'WARN' ("公网平均延迟 {0} ms 偏高" -f [math]::Round($avgLat, 0)) '国内目标正常 5~40ms。偏高多半是链路绕路或拥塞，晚高峰明显的话找运营商'
    }
    else { Add-Finding 'OK' ("公网连通正常：平均丢包 {0}%，平均延迟 {1} ms" -f [math]::Round($avgLoss, 1), [math]::Round($avgLat, 0)) '' }
}

# TCP 建连（判断"能不能打开"而不只是"能不能 ping"）
$tcpTargets = @(
    [pscustomobject]@{ Name = 'www.baidu.com'; Label = '百度(国内)' },
    [pscustomobject]@{ Name = 'www.qq.com'; Label = '腾讯(国内)' },
    [pscustomobject]@{ Name = 'github.com'; Label = 'GitHub(国外)' }
)
foreach ($tt in $tcpTargets) {
    $r = Test-TcpConnect -HostName $tt.Name -Port 443 -TimeoutMs 4000
    $c = if (-not $r.Ok) { 'Red' } elseif ($r.Ms -gt 1500) { 'Yellow' } else { 'Green' }
    Out-Line ("  443 建连 {0,-14} {1}" -f $tt.Label, $(if ($r.Ok) { "$($r.Ms) ms" } else { '失败/超时' })) $c
    if (-not $r.Ok) {
        Add-Finding 'WARN' ("$($tt.Name) 443 建连失败") '先访问 http://www.baidu.com 验证；若 ping 通但 TCP 不通，多为运营商拦截/线路异常/目标站点被限'
    }
}

# MTU
$mtu = Test-Mtu -Target '223.5.5.5'
if ($mtu) {
    Item 'MTU' ("$mtu 字节" + $(if ($mtu -lt 1500) { '（PPPoE 正常为 1480~1492）' } else { '' }))
    if ($mtu -lt 1400) {
        Add-Finding 'WARN' ("MTU 只有 $mtu" ) '过小会导致部分网站/大文件卡住或打不开，检查宽带类型或路由器 MTU 设置'
    }
}
else {
    Item 'MTU' '探测失败（可能被 ICMP 过滤，可忽略）' 'Yellow'
}

# 路由跳数与双 NAT
if (-not $SkipTracert) {
    $tr = (& tracert.exe -d -h 8 -w 800 223.5.5.5 2>&1 | Out-String)
    $hops = @([regex]::Matches($tr, '(?m)^\s*(\d+)\s+([\d\.]+|\*)\s+([\d\.]+|\*)') | ForEach-Object {
            [pscustomobject]@{ Hop = [int]$_.Groups[1].Value; A = $_.Groups[2].Value; B = $_.Groups[3].Value }
        })
    $priv = '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)'
    $privHops = @($hops | Where-Object { $_.B -match $priv })
    Item '路由跳数' ("共 $($hops.Count) 跳   前两跳: " + (($hops | Select-Object -First 2 | ForEach-Object { "$($_.A)/$($_.B)" }) -join '  '))
    if ($privHops.Count -ge 2) {
        Add-Finding 'WARN' '前两跳都是私网地址，疑似双 NAT（光猫拨号 + 路由器再拨号/再 NAT）' '双 NAT 会增加延迟、影响端口映射和游戏联机；把路由器改为 AP/桥接模式，或让光猫桥接由路由器拨号'
    }
}

# 带宽（参考值）
if (-not $SkipSpeedTest) {
    Section '4. 带宽参考（单线程下载，仅作趋势参考）'
    $urls = @(
        'https://mirrors.tuna.tsinghua.edu.cn/ubuntu-releases/22.04/ubuntu-22.04.5-live-server-amd64.iso',
        'https://mirrors.ustc.edu.cn/ubuntu-releases/22.04/ubuntu-22.04.5-live-server-amd64.iso',
        'https://mirrors.aliyun.com/ubuntu-releases/22.04/ubuntu-22.04.5-live-server-amd64.iso'
    )
    $best = $null; $bestUrl = ''
    foreach ($u in $urls) {
        $mbps = Test-DownloadSpeed -Url $u -Seconds 8
        if ($mbps) {
            Out-Line ("  {0}  →  {1} Mbps" -f ([regex]::Match($u, '//([^/]+)').Groups[1].Value), $mbps)
            if (-not $best -or $mbps -gt $best) { $best = $mbps; $bestUrl = $u }
        }
        else { Out-Line ("  {0}  →  测试失败（跳过）" -f ([regex]::Match($u, '//([^/]+)').Groups[1].Value)) 'DarkGray' }
    }
    if ($best) {
        Item '参考带宽' ("约 {0} Mbps（多线程会更高）" -f $best)
        if ($best -lt 20 -and $avgLoss -lt 2 -and $gwStat -and $gwStat.Loss -le 1) {
            Add-Finding 'WARN' ("单线程只有 {0} Mbps，但延迟和丢包都正常" -f $best) '这是"带宽型"问题不是"波动型"：看是否有设备在下载/看 4K/挂 PCDN，或套餐本身偏低'
        }
    }
}

# ---------------------------------------------------------------- 5. 出口设备（光猫/路由器）
Section '5. 出口设备（光猫 / 路由器）'
$rt = if ($gw) { Get-ExternalRouterInfo -Host_ $gw } else { $null }
if ($rt) {
    if ($rt.Reachable) {
        Item '管理页面' ("http://$gw/  {0} ms" -f $rt.Ms)
        Item '识别型号' ("{0}  {1}" -f $rt.Brand, $rt.Title)
        if ($rt.Ms -gt 1500) {
            Add-Finding 'WARN' ("光猫管理页响应 {0} ms 偏慢" -f $rt.Ms) '设备 CPU/内存吃紧时数据转发也会抖，可考虑重启或让运营商换机'
        }
    }
    else {
        Item '管理页面' '打不开（可能只允许特定网段/端口，或设备无 Web 管理）' 'Yellow'
    }
}

Out-Line ''
Out-Line '  光猫页面上请核对这 4 项（浏览器打开 http://192.168.1.1）：' 'Cyan'
Out-Line '   1) 状态→网络侧信息→IPv4连接信息：在线时长 / WAN IP / 最近一次失败原因' 'Gray'
Out-Line '      正常：在线时长连续数小时以上；失败原因应为空' 'DarkGray'
Out-Line '   2) 状态→网络侧信息→PON链路连接信息：光模块输入功率（收光）' 'Gray'
Out-Line ("      参考告警线：≤ {0} dBm 关注，≤ {1} dBm 高风险；实际阈值以光模块型号/等级规格书为准" -f $PonRxWarnDbm, $PonRxCriticalDbm) 'DarkGray'
    Out-Line '      Rx 是光猫接收的下行光功率；单次读数不能证明故障，建议记录趋势并结合 LOS/掉线计数。' 'DarkGray'
Out-Line '   3) 状态→网络侧信息→统计信息：GEMPORT 计数是否累加（归零=设备重启过）' 'Gray'
Out-Line '   4) 状态→用户侧信息→LAN接口信息：端口速率是否 1000M 全双工 + 客户端列表' 'Gray'

if ($RouterData) {
    Out-Line ''
    Out-Line '  —— 录入光猫数据（直接回车跳过）——' 'Cyan'
    $upSec = Read-Host '  当前"在线时长"（秒，例如 43）'
    $rx = Read-Host '  光模块输入功率 dBm（例如 -28.1）'
    $fail = Read-Host '  最近一次失败原因（例如 678|连接ISP服务器超时，没有就回车）'
    $lanSpd = Read-Host '  LAN 口协商速率（例如 1000，千兆填 1000）'
    if ($upSec -match '^\d+$') {
        $u = [int]$upSec
        if ($u -lt 300) {
            Add-Finding 'BAD' ("PPPoE 在线时长只有 {0} 秒，宽带在反复重拨" -f $u) '这是卡顿的最强证据：每次重拨断网 2~5 秒。带"失败原因 + 在线时长"报修，要求上门查光路'
        }
        elseif ($u -lt 3600) { Add-Finding 'WARN' ("PPPoE 在线时长 {0} 秒，1 小时内重拨过" -f $u) '偶发一次可观察；频繁归零按掉线处理' }
        else { Add-Finding 'OK' ("PPPoE 在线时长 {0:N0} 秒，会话稳定" -f $u) '' }
    }
    if ($rx -match '^-?\d+(\.\d+)?$') {
        $x = 0.0
        $parsed = [double]::TryParse($rx, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$x)
        if ($parsed) {
            if ($x -le $PonRxCriticalDbm) {
                Add-Finding 'WARN' ("收光功率 {0} dBm，达到配置的高风险关注线 {1} dBm" -f $x, $PonRxCriticalDbm) '光功率偏弱，但不等于所有 PON 模块都会掉线。核对光模块型号/等级及厂商接收灵敏度；记录多次读数，并结合 LOS、PON 重注册和丢包判断。建议运营商上门测量光功率及链路损耗。'
            }
            elseif ($x -le $PonRxWarnDbm) {
                Add-Finding 'WARN' ("收光功率 {0} dBm，低于配置的关注线 {1} dBm" -f $x, $PonRxWarnDbm) '光功率偏弱，建议观察趋势并核对设备规格。检查光纤是否过度弯折、受压，连接器是否松动/污染；不要直视光纤端面或自行清洁带光接口。'
            }
            else { Add-Finding 'INFO' ("收光功率 {0} dBm，高于当前脚本关注线" -f $x) '仍应以光模块型号/等级规格书和光猫告警状态为准。' }
        }
    }
    if ($fail) {
        $meaning = switch -Regex ($fail) {
            '678|676|815' { 'ISP 服务器无响应（线路/光衰/BRAS 侧）' }
            '691|619' { '账号密码错或被顶号' }
            '651|678' { '网卡/线路不通' }
            default { '见运营商错误码表' }
        }
        Add-Finding 'BAD' ("最近一次拨号失败：$fail（$meaning）" ) '把这条原文截图给客服，比说"我网卡"有效得多'
    }
    if ($lanSpd -match '^\d+$' -and [int]$lanSpd -lt 100) {
        Add-Finding 'WARN' ("LAN 口只协商到 $lanSpd Mbps" ) '换一根超五类以上的网线；水晶头氧化、线序不对都会降速'
    }
}

# ---------------------------------------------------------------- 6. 结论
Section '6. 体检结论'
$order = @{ BAD = 0; WARN = 1; OK = 2; INFO = 3 }
$sorted = $script:Findings | Sort-Object { $order[$_.Level] }
foreach ($f in $sorted) {
    $tag = switch ($f.Level) { 'BAD' { '[异常]' } 'WARN' { '[注意]' } 'OK' { '[正常]' } default { '[信息]' } }
    Out-Line ("  {0} {1}" -f $tag, $f.Text) (Verdict-Color $f.Level)
    if ($f.Advice) { Out-Line ("         → {0}" -f $f.Advice) 'DarkGray' }
}

$bad = @($script:Findings | Where-Object Level -eq 'BAD').Count
$warn = @($script:Findings | Where-Object Level -eq 'WARN').Count
Out-Line ''
if ($bad -eq 0 -and $warn -eq 0) {
    Out-Line '  本次体检未发现明显问题。若仍然卡，请用 -MonitorSeconds 600 抓现场，或换设备/换网线对比。' 'Green'
}
else {
    Out-Line ("  发现 {0} 项异常、{1} 项注意。建议按上面的箭头顺序处理，先解决最上面那条。" -f $bad, $warn) 'Yellow'
}

# ---------------------------------------------------------------- 7. 报告落盘
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
$reportPath = Join-Path $OutDir "netcheck-$stamp.txt"
$header = @(
    '家庭网络体检报告',
    ("生成时间: " + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')),
    ("计算机  : " + $env:COMPUTERNAME),
    ''
)
($header + $script:Lines) | Set-Content -LiteralPath $reportPath -Encoding UTF8
Out-Line ''
Out-Line ("  报告已保存: " + $reportPath) 'DarkCyan'

# ---------------------------------------------------------------- 8. 持续监控
if ($MonitorSeconds -gt 0 -and $gw) {
    Section ("7. 持续监控 {0} 秒（每秒 1 条，Ctrl+C 可提前结束）" -f $MonitorSeconds)
    $csvPath = Join-Path $OutDir "netcheck-monitor-$stamp.csv"
    'time,gateway_ms,public_target,public_ms,result,public_ip' | Set-Content -LiteralPath $csvPath -Encoding UTF8

    $pGw = New-Object System.Net.NetworkInformation.Ping
    $pPub = New-Object System.Net.NetworkInformation.Ping
    $pubT = $PublicTargets[0]
    $end = (Get-Date).AddSeconds($MonitorSeconds)
    $gwSent = 0; $gwRecv = 0; $pubSent = 0; $pubRecv = 0
    $burst = 0; $maxBurst = 0; $dropEvents = 0; $wasDown = $false
    $lastIp = $null; $ipChanges = 0; $tick = 0
    $events = New-Object System.Collections.Generic.List[string]

    while ((Get-Date) -lt $end) {
        $tick++
        $now = Get-Date
        $g = $null; $p = $null
        try { $g = $pGw.Send($gw, 1000) } catch { $g = $null }
        try { $p = $pPub.Send($pubT, 1000) } catch { $p = $null }
        $gwSent++; $pubSent++
        $gwOk = $g -and $g.Status -eq 'Success'
        $pubOk = $p -and $p.Status -eq 'Success'
        if ($gwOk) { $gwRecv++ }
        if ($pubOk) { $pubRecv++ }

        if (-not $pubOk) {
            $burst++
            if (-not $wasDown) { $wasDown = $true; $dropEvents++; $events.Add(("$($now.ToString('HH:mm:ss'))  公网中断开始")) }
            if ($burst -gt $maxBurst) { $maxBurst = $burst }
        }
        else {
            if ($wasDown) { $events.Add(("$($now.ToString('HH:mm:ss'))  恢复，中断约 $burst 秒")) }
            $wasDown = $false; $burst = 0
        }

        $curIp = ''
        if ($tick % 30 -eq 1) {
            $curIp = Get-PublicIp
            if ($curIp) {
                if ($lastIp -and $curIp -ne $lastIp) {
                    $ipChanges++
                    $events.Add(("$($now.ToString('HH:mm:ss'))  公网IP变化 $lastIp → $curIp（疑似重拨）"))
                    Write-Host ("  ! $($now.ToString('HH:mm:ss')) 公网IP变化 $lastIp → $curIp") -ForegroundColor Red
                }
                $lastIp = $curIp
            }
        }

        $line = "{0},{1},{2},{3},{4},{5}" -f $now.ToString('HH:mm:ss'),
            $(if ($gwOk) { $g.RoundtripTime } else { '' }), $pubT,
            $(if ($pubOk) { $p.RoundtripTime } else { '' }),
            $(if ($pubOk) { 'ok' } else { 'timeout' }), $curIp
        Add-Content -LiteralPath $csvPath -Value $line -Encoding UTF8

        if ($tick % 10 -eq 0) {
            Write-Host ("  {0} 网关 {1} ms   公网 {2}   丢包 {3:P1}" -f $now.ToString('HH:mm:ss'),
                $(if ($gwOk) { $g.RoundtripTime } else { 'x' }),
                $(if ($pubOk) { "$($p.RoundtripTime) ms" } else { '超时' }),
                (($pubSent - $pubRecv) / [double]$pubSent)) -ForegroundColor DarkGray
        }
        Start-Sleep -Milliseconds ([Math]::Max(0, 1000 * $MonitorInterval - 200))
    }

    Section '8. 监控汇总'
    Item '网关丢包' ("丢 {0} / 发 {1}" -f ($gwSent - $gwRecv), $gwSent)
    Item '公网丢包' ("丢 {0} / 发 {1}  ({2}%)" -f ($pubSent - $pubRecv), $pubSent, [math]::Round(100 * ($pubSent - $pubRecv) / [Math]::Max(1, $pubSent), 1))
    Item '中断次数' "$dropEvents 次"
    Item '最长单次中断' "$maxBurst 秒"
    Item '公网 IP 变化' "$ipChanges 次"
    if ($events.Count) {
        Out-Line ''
        Out-Line '  事件时间线：' 'Cyan'
        foreach ($e in $events) { Out-Line ("   " + $e) 'Yellow' }
    }
    Out-Line ''
    if ($dropEvents -ge 2 -or $maxBurst -ge 3) {
        Add-Finding 'BAD' ("监控 {0} 秒内断流 {1} 次，最长 {2} 秒" -f $MonitorSeconds, $dropEvents, $maxBurst) '成串超时 + 会话中断 = 掉线类故障（光路/重拨）。带这份 CSV 和光猫截图报修'
    }
    elseif ($ipChanges -ge 1) {
        Add-Finding 'WARN' ("公网 IP 变化 {0} 次" -f $ipChanges) 'IP 变化说明宽带重新拨号过，核对光猫"在线时长"是否跟着归零'
    }
    else { Add-Finding 'OK' '监控期间未出现成串断流' '' }

    $monLines = @('', '监控汇总', ("窗口: " + $MonitorSeconds + " 秒"), $script:Lines[-1])
    Add-Content -LiteralPath $csvPath -Value '' -Encoding UTF8
    Add-Content -LiteralPath $csvPath -Value ("# 网关丢包 {0}/{1}；公网丢包 {2}/{3}；断流 {4} 次；最长 {5} 秒；IP变化 {6} 次" -f `
            ($gwSent - $gwRecv), $gwSent, ($pubSent - $pubRecv), $pubSent, $dropEvents, $maxBurst, $ipChanges) -Encoding UTF8
    Out-Line ("  监控数据: " + $csvPath) 'DarkCyan'

    # 主报告在监控前生成；将监控阶段新增的诊断结论追加进去，避免报告遗漏最终 Findings。
    $monitorFindings = @($script:Findings | Where-Object { $_.Text -match '监控|公网 IP 变化' })
    if ($monitorFindings.Count -gt 0) {
        Add-Content -LiteralPath $reportPath -Value '' -Encoding UTF8
        Add-Content -LiteralPath $reportPath -Value '监控阶段补充结论' -Encoding UTF8
        foreach ($mf in $monitorFindings) {
            Add-Content -LiteralPath $reportPath -Value ("[{0}] {1}" -f $mf.Level, $mf.Text) -Encoding UTF8
            if ($mf.Advice) { Add-Content -LiteralPath $reportPath -Value ("建议：{0}" -f $mf.Advice) -Encoding UTF8 }
        }
    }
}

Write-Host ''
Write-Host '  体检结束。' -ForegroundColor Cyan
