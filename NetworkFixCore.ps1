<#
  NetworkFixTool - Windows 网络排查与修复（针对网卡错误 56 / 所有网卡一起失效）
  用法：双击 NetworkFix.bat（会自动请求管理员权限）
  说明：
    - 诊断模式只读，不改系统，生成报告到桌面。
    - 修复模式会先建还原点并备份相关注册表，再做修复；深度重置和 SFC 会单独询问。
    - 不会删除仍在正常工作的第三方过滤驱动，只清理指向已不存在文件/服务的残留项。
#>

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# ---------- 管理员权限（由启动器 bat 提权） ----------
$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host '需要管理员权限，请双击 NetworkFixGUI.bat 或 NetworkFix.bat 运行。' -ForegroundColor Red
    exit
}

# ---------- 路径与日志 ----------
$stamp      = Get-Date -Format 'yyyyMMdd-HHmmss'
$desktop    = [Environment]::GetFolderPath('Desktop')
$workDir    = Join-Path $desktop ("NetworkFix-{0}" -f $stamp)
New-Item -ItemType Directory -Path $workDir -Force | Out-Null
$logFile    = Join-Path $workDir 'report.txt'
$backupDir  = Join-Path $workDir 'registry-backup'
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

function Write-Log {
    param([string]$Text = '', [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
    Add-Content -Path $logFile -Value $Text -Encoding UTF8
}
function Write-Section {
    param([string]$Title)
    Write-Log ''
    Write-Log ('=' * 60) 'Cyan'
    Write-Log $Title 'Cyan'
    Write-Log ('=' * 60) 'Cyan'
}
function Invoke-Cmd {
    param([string]$Command, [switch]$Live)
    Write-Log ("> {0}" -f $Command) 'DarkGray'
    if ($Live) {
        # 长时间命令实时输出（sfc / DISM / netcfg -d），中文可能乱码但不影响执行
        $out = & cmd.exe /c $Command 2>&1
        foreach ($line in $out) { Write-Log ([string]$line) }
        return $out
    }
    # 短命令先落文件再按系统默认编码（中文 Windows 为 GBK）读取，避免报告乱码
    $tmp = [IO.Path]::GetTempFileName()
    try {
        & cmd.exe /c ('{0} > "{1}" 2>&1' -f $Command, $tmp) | Out-Null
        $out = Get-Content -Path $tmp -Encoding Default -ErrorAction SilentlyContinue
    } finally {
        Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
    }
    foreach ($line in $out) { Write-Log ([string]$line) }
    return $out
}
function Ask-YesNo {
    param([string]$Question, [bool]$DefaultYes = $false)
    $hint = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    $ans = Read-Host ("{0} {1}" -f $Question, $hint)
    if ([string]::IsNullOrWhiteSpace($ans)) { return $DefaultYes }
    return ($ans -match '^(y|yes)$')
}

$NetClassKey = 'HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
$NetClassPs  = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
$VmwareClsid = 'HKLM\SOFTWARE\Classes\CLSID\{3d09c1ca-2bcc-40b7-b9bb-3f3ec143a87b}'
$VmwarePs    = 'HKLM:\SOFTWARE\Classes\CLSID\{3d09c1ca-2bcc-40b7-b9bb-3f3ec143a87b}'

function Get-Code56Devices {
    $result = @()
    try {
        $devices = Get-PnpDevice -Class Net -PresentOnly -ErrorAction Stop
        foreach ($d in $devices) {
            $code = $null
            try {
                $code = (Get-PnpDeviceProperty -InstanceId $d.InstanceId `
                    -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop).Data
            } catch {}
            if ($code -eq 56) { $result += $d }
        }
    } catch {
        Write-Log ("读取网卡状态失败：{0}" -f $_.Exception.Message) 'Yellow'
    }
    return $result
}

function Show-Diagnosis {
    Write-Section '诊断报告'
    Write-Log ("时间：{0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        Write-Log ("系统：{0}  版本 {1}  Build {2}" -f $os.Caption, $os.Version, $os.BuildNumber)
        $cs = Get-CimInstance Win32_ComputerSystem
        Write-Log ("机器：{0} {1}" -f $cs.Manufacturer, $cs.Model)
    } catch {}

    Write-Section '网卡设备（PresentOnly）'
    try {
        $devices = Get-PnpDevice -Class Net -PresentOnly -ErrorAction Stop
        if (-not $devices) { Write-Log '没有找到任何网卡设备。' 'Yellow' }
        foreach ($d in $devices) {
            $code = $null
            try {
                $code = (Get-PnpDeviceProperty -InstanceId $d.InstanceId `
                    -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop).Data
            } catch {}
            $color = if ($code -eq 56) { 'Red' } elseif ($d.Status -eq 'OK') { 'Green' } else { 'Yellow' }
            Write-Log ("[{0}] {1}  ProblemCode={2}" -f $d.Status, $d.FriendlyName, $code) $color
            Write-Log ("    InstanceId: {0}" -f $d.InstanceId) 'DarkGray'
        }
    } catch {
        Write-Log ("Get-PnpDevice 失败，改用 pnputil：{0}" -f $_.Exception.Message) 'Yellow'
        Invoke-Cmd 'pnputil /enum-devices /class Net' | Out-Null
    }

    Write-Section '关键服务状态'
    foreach ($name in @('RpcSs','NetSetupSvc','DeviceInstall','Wlansvc','NlaSvc','Netman','Dhcp','Dnscache')) {
        try {
            $svc = Get-CimInstance Win32_Service -Filter ("Name='{0}'" -f $name) -ErrorAction Stop
            if ($svc) {
                $color = if ($svc.StartMode -eq 'Disabled') { 'Red' } else { 'Gray' }
                Write-Log ("{0,-15} State={1,-10} StartMode={2}" -f $name, $svc.State, $svc.StartMode) $color
            } else {
                Write-Log ("{0,-15} 不存在" -f $name) 'Red'
            }
        } catch {
            Write-Log ("{0,-15} 查询失败" -f $name) 'Yellow'
        }
    }
    Write-Log '注：NetSetupSvc 是手动触发型服务，平时 STOPPED、启动后自己退出都正常；被 Disabled 才异常。' 'DarkGray'

    Write-Section '网络组件（netcfg -s n）'
    $netcfg = Invoke-Cmd 'netcfg -s n'
    $suspects = @('Famatech','Radmin','TAP-Windows','tap0901','Wintun','WireGuard','VMware','vmware_bridge','VirtualBox','vboxnet','npcap','ZeroTier','Tailscale','Hamachi','Clash','sing-box','Huorong','hrndis6')
    $found = @()
    foreach ($s in $suspects) {
        if (($netcfg -join "`n") -match [regex]::Escape($s)) { $found += $s }
    }
    if ($found.Count -gt 0) {
        Write-Log ("发现可疑虚拟网卡/过滤组件：{0}" -f ($found -join ', ')) 'Yellow'
        Write-Log '如果故障是装了它们之后出现的，优先在「设置-应用」里卸载对应软件再重启。' 'Yellow'
    } else {
        Write-Log '未发现常见虚拟网卡/过滤组件。' 'Green'
    }

    Write-Section '注册表残留检查'
    if (Test-Path $VmwarePs) {
        $dll = $null
        try { $dll = (Get-ItemProperty -Path (Join-Path $VmwarePs 'InprocServer32') -ErrorAction Stop).'(default)' } catch {}
        Write-Log ("VMware Bridge CLSID 存在，指向：{0}" -f $dll) 'Yellow'
        if ($dll -and -not (Test-Path ([Environment]::ExpandEnvironmentVariables($dll)))) {
            Write-Log '该 dll 文件不存在，这是典型的残留项，会卡住所有网卡的类配置。修复模式会备份后删除它。' 'Red'
        }
    } else {
        Write-Log 'VMware Bridge CLSID 不存在（正常）。' 'Green'
    }

    foreach ($valueName in @('UpperFilters','LowerFilters')) {
        try {
            $val = (Get-ItemProperty -Path $NetClassPs -Name $valueName -ErrorAction Stop).$valueName
            Write-Log ("Net 类 {0} = {1}" -f $valueName, (@($val) -join ', ')) 'Yellow'
            foreach ($f in @($val)) {
                if ([string]::IsNullOrWhiteSpace($f)) { continue }
                $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$f"
                if (-not (Test-Path $svcKey)) {
                    Write-Log ("  - {0}：对应服务不存在，属于残留，修复模式会移除这一项。" -f $f) 'Red'
                } else {
                    Write-Log ("  - {0}：服务存在，保留不动（如怀疑它，请卸载对应软件）。" -f $f)
                }
            }
        } catch {
            Write-Log ("Net 类 {0} 不存在（正常）。" -f $valueName) 'Green'
        }
    }

    Write-Section 'TCP/IP 组件查询（netcfg -q ms_tcpip）'
    Invoke-Cmd 'netcfg -q ms_tcpip' | Out-Null

    Show-ConnectivityDiagnosis

    Write-Section 'setupapi.dev.log 最近的错误行（!!!）'
    try {
        $hits = Select-String -Path 'C:\Windows\INF\setupapi.dev.log' -Pattern '!!!' -ErrorAction Stop |
                Select-Object -Last 30
        if ($hits) {
            foreach ($h in $hits) { Write-Log ("{0}: {1}" -f $h.LineNumber, $h.Line.Trim()) 'Yellow' }
        } else {
            Write-Log '没有 !!! 错误行。' 'Green'
        }
    } catch {
        Write-Log ("读取日志失败：{0}" -f $_.Exception.Message) 'Yellow'
    }
}

function Backup-Registry {
    Write-Section '备份注册表'
    $keys = @(
        @{ Path = $NetClassKey;  File = 'net-class.reg' },
        @{ Path = $VmwareClsid;  File = 'vmware-clsid.reg' },
        @{ Path = 'HKLM\SYSTEM\CurrentControlSet\Services\NetSetupSvc';    File = 'NetSetupSvc.reg' },
        @{ Path = 'HKLM\SYSTEM\CurrentControlSet\Services\DeviceInstall';  File = 'DeviceInstall.reg' }
    )
    foreach ($k in $keys) {
        $dest = Join-Path $backupDir $k.File
        $out = & reg.exe export $k.Path $dest /y 2>&1
        if (Test-Path $dest) {
            Write-Log ("已备份 {0} -> {1}" -f $k.Path, $k.File) 'Green'
        } else {
            Write-Log ("跳过（键不存在或导出失败）：{0}" -f $k.Path) 'DarkGray'
        }
    }
    Write-Log ("备份目录：{0}" -f $backupDir)
}

function Repair-Services {
    Write-Section '修复关键服务启动类型'
    $plan = @(
        @{ Name = 'NetSetupSvc';   Start = 'demand' },
        @{ Name = 'DeviceInstall'; Start = 'demand' },
        @{ Name = 'Wlansvc';       Start = 'auto'   },
        @{ Name = 'NlaSvc';        Start = 'auto'   },
        @{ Name = 'Netman';        Start = 'demand' },
        @{ Name = 'Dhcp';          Start = 'auto'   },
        @{ Name = 'Dnscache';      Start = 'auto'   }
    )
    foreach ($p in $plan) {
        Invoke-Cmd ("sc.exe config {0} start= {1}" -f $p.Name, $p.Start) | Out-Null
    }
    foreach ($name in @('NetSetupSvc','DeviceInstall','Wlansvc')) {
        Invoke-Cmd ("sc.exe start {0}" -f $name) | Out-Null
    }
    Write-Log '注：NetSetupSvc 启动后自己退出（STOPPED、退出码 0）是正常现象。' 'DarkGray'
}

function Repair-VmwareClsid {
    Write-Section '清理 VMware 残留 CLSID（如有）'
    if (-not (Test-Path $VmwarePs)) {
        Write-Log '不存在，跳过。' 'Green'
        return
    }
    $dll = $null
    try { $dll = (Get-ItemProperty -Path (Join-Path $VmwarePs 'InprocServer32') -ErrorAction Stop).'(default)' } catch {}
    if ($dll -and (Test-Path ([Environment]::ExpandEnvironmentVariables($dll)))) {
        Write-Log ("指向的文件仍存在（{0}），保留不动。" -f $dll) 'Yellow'
        return
    }
    try {
        Remove-Item -Path $VmwarePs -Recurse -Force -ErrorAction Stop
        Write-Log '已删除残留 CLSID（已备份，可从 registry-backup 还原）。' 'Green'
    } catch {
        Write-Log ("删除失败：{0}" -f $_.Exception.Message) 'Red'
    }
    # dll 已不存在，说明 VMware 已卸载/被移动。桥接协议组件本身在
    # “选择要卸载的干扰网络组件”一步按用户勾选卸载，这里只删残留 CLSID。
    Write-Log '残留 CLSID 已清理；桥接组件按前面勾选的结果处理。' 'Yellow'
}

function Repair-ClassFilters {
    Write-Section '清理 Net 类残留过滤驱动项（如有）'
    foreach ($valueName in @('UpperFilters','LowerFilters')) {
        $val = $null
        try { $val = (Get-ItemProperty -Path $NetClassPs -Name $valueName -ErrorAction Stop).$valueName } catch {}
        if ($null -eq $val) {
            Write-Log ("{0} 不存在，跳过。" -f $valueName) 'Green'
            continue
        }
        $keep = @()
        foreach ($f in @($val)) {
            if ([string]::IsNullOrWhiteSpace($f)) { continue }
            $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$f"
            $orphan = $false
            if (-not (Test-Path $svcKey)) {
                $orphan = $true
            } else {
                $img = $null
                try { $img = (Get-ItemProperty -Path $svcKey -Name 'ImagePath' -ErrorAction Stop).ImagePath } catch {}
                if ($img) {
                    $expanded = [Environment]::ExpandEnvironmentVariables($img)
                    $expanded = $expanded -replace '^\\SystemRoot\\', ($env:SystemRoot + '\')
                    $expanded = $expanded -replace '^system32\\', ($env:SystemRoot + '\System32\')
                    $fileOnly = ($expanded -split '\s+')[0].Trim('"')
                    if ($fileOnly -match '\.(sys|dll)$' -and -not (Test-Path $fileOnly)) { $orphan = $true }
                }
            }
            if ($orphan) {
                Write-Log ("移除残留项 {0} 中的 {1}" -f $valueName, $f) 'Yellow'
            } else {
                $keep += $f
                Write-Log ("保留 {0} 中的 {1}（服务和文件都在）" -f $valueName, $f)
            }
        }
        try {
            if ($keep.Count -eq 0) {
                Remove-ItemProperty -Path $NetClassPs -Name $valueName -Force -ErrorAction Stop
                Write-Log ("{0} 已清空并删除该值。" -f $valueName) 'Green'
            } else {
                Set-ItemProperty -Path $NetClassPs -Name $valueName -Value ([string[]]$keep) -Type MultiString -Force -ErrorAction Stop
                Write-Log ("{0} 已更新，保留：{1}" -f $valueName, ($keep -join ', ')) 'Green'
            }
        } catch {
            Write-Log ("修改 {0} 失败：{1}" -f $valueName, $_.Exception.Message) 'Red'
        }
    }
}

function Repair-Stack {
    Write-Section '重置 Winsock / TCP-IP'
    Invoke-Cmd 'netsh winsock reset' | Out-Null
    Invoke-Cmd 'netsh int ip reset' | Out-Null
    Invoke-Cmd 'ipconfig /flushdns' | Out-Null
}

function Repair-Devices {
    Write-Section '重装错误 56 的网卡设备'
    $bad = Get-Code56Devices
    if ($bad.Count -eq 0) {
        Write-Log '当前没有错误 56 的网卡，跳过。' 'Green'
        return
    }
    foreach ($d in $bad) {
        Write-Log ("移除设备：{0}" -f $d.FriendlyName) 'Yellow'
        Invoke-Cmd ('pnputil /remove-device "{0}"' -f $d.InstanceId) | Out-Null
    }
    Start-Sleep -Seconds 2
    Invoke-Cmd 'pnputil /scan-devices' | Out-Null
    Start-Sleep -Seconds 5
    $still = Get-Code56Devices
    if ($still.Count -eq 0) {
        Write-Log '重装后错误 56 已消失。' 'Green'
    } else {
        Write-Log ("重装后仍有 {0} 块网卡报 56，通常需要重启后再生效，或做深度重置。" -f $still.Count) 'Yellow'
    }
}

function Test-VmwareOrphan {
    if (-not (Test-Path $VmwarePs)) { return $false }
    $dll = $null
    try { $dll = (Get-ItemProperty -Path (Join-Path $VmwarePs 'InprocServer32') -ErrorAction Stop).'(default)' } catch {}
    if ($dll -and (Test-Path ([Environment]::ExpandEnvironmentVariables($dll)))) { return $false }
    return $true
}

function Get-ThirdPartyComponents {
    # 扫描所有绑在网卡上的第三方组件（非微软 ms_*），这些是干扰网络的常见来源
    $map = [ordered]@{}
    try {
        $bindings = Get-NetAdapterBinding -AllBindings -ErrorAction Stop |
            Where-Object { $_.ComponentID -and $_.ComponentID -notlike 'ms_*' }
        foreach ($b in $bindings) {
            $id = $b.ComponentID.ToLower()
            if (-not $map.Contains($id)) {
                $map[$id] = [pscustomobject]@{
                    Id = $id; Name = $b.DisplayName; Adapters = @(); EnabledOn = 0
                }
            }
            $map[$id].Adapters += $b.Name
            if ($b.Enabled) { $map[$id].EnabledOn++ }
        }
    } catch {
        Write-Log ("读取网卡绑定失败：{0}" -f $_.Exception.Message) 'Yellow'
    }
    # 有些组件已注册但没绑到当前网卡上，用 netcfg 再补查已知干扰项
    $known = @('vmware_bridge','hrndis6','vboxnetlwf','npcap','tap0901','wintun','radminvpn','famatech')
    try {
        $nc = (& netcfg.exe -s n 2>&1 | Out-String)
        foreach ($id in $known) {
            if ($nc -match ("(?im)^\s*{0}\s" -f [regex]::Escape($id)) -and -not $map.Contains($id)) {
                $map[$id] = [pscustomobject]@{ Id = $id; Name = $id; Adapters = @(); EnabledOn = 0 }
            }
        }
    } catch {}
    $notes = @{
        'vmware_bridge' = 'VMware 桥接协议；VMware 已卸载/移动时是残留，会卡住所有网卡'
        'hrndis6'       = '火绒过滤驱动；网络重置后容易挡流量，卸载后需重装火绒恢复防护'
        'vboxnetlwf'    = 'VirtualBox 桥接过滤驱动'
        'npcap'         = 'Npcap 抓包驱动'
        'tap0901'       = 'TAP 虚拟网卡驱动（OpenVPN 等）'
        'wintun'        = 'Wintun 虚拟网卡驱动（WireGuard/代理类）'
    }
    # 通用残留判定：已知组件对应的驱动服务不存在，或服务指向的驱动文件不存在
    $serviceMap = @{
        'vmware_bridge' = 'VMnetBridge'; 'hrndis6' = 'hrndis6'
        'vboxnetlwf' = 'VBoxNetLwf'; 'npcap' = 'npcap'
        'tap0901' = 'tap0901'; 'wintun' = 'wintun'
    }
    $result = @()
    foreach ($id in $map.Keys) {
        $item = $map[$id]
        $recommended = $false
        $orphanNote = $null
        if ($id -eq 'vmware_bridge' -and (Test-VmwareOrphan)) {
            $recommended = $true
            $orphanNote = '残留：VMware 已卸载/移动，桥接组件指向的 dll 不存在'
        }
        if ($id -eq 'hrndis6') { $recommended = $true }
        if ($serviceMap.ContainsKey($id)) {
            $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$($serviceMap[$id])"
            if (-not (Test-Path $svcKey)) {
                $recommended = $true
                $orphanNote = "残留：对应驱动服务 $($serviceMap[$id]) 不存在"
            } else {
                $img = $null
                try { $img = (Get-ItemProperty -Path $svcKey -Name 'ImagePath' -ErrorAction Stop).ImagePath } catch {}
                if ($img) {
                    $expanded = [Environment]::ExpandEnvironmentVariables($img)
                    $expanded = $expanded -replace '^\\SystemRoot\\', ($env:SystemRoot + '\')
                    $expanded = $expanded -replace '^system32\\', ($env:SystemRoot + '\System32\')
                    $fileOnly = ($expanded -split '\s+')[0].Trim('"')
                    if ($fileOnly -match '\.(sys|dll)$' -and -not (Test-Path $fileOnly)) {
                        $recommended = $true
                        $orphanNote = "残留：驱动文件不存在（$fileOnly）"
                    }
                }
            }
        }
        if ($orphanNote) {
            $notes[$id] = if ($notes[$id]) { "$($notes[$id])；$orphanNote" } else { $orphanNote }
        }
        $result += [pscustomobject]@{
            Id = $id; Name = $item.Name; Adapters = $item.Adapters
            EnabledOn = $item.EnabledOn; Recommended = $recommended
            Note = $notes[$id]
        }
    }
    return $result
}

function Get-UninstallableApps {
    # 通用检测：常见会往网卡上挂过滤驱动/虚拟网卡的软件本体，可调用其官方卸载程序
    $patterns = @(
        @{ Label = '火绒';        Regex = 'Huorong|火绒' },
        @{ Label = 'VMware';      Regex = 'VMware' },
        @{ Label = 'VirtualBox';  Regex = 'VirtualBox' },
        @{ Label = 'Radmin VPN';  Regex = 'Radmin' },
        @{ Label = 'Hamachi';     Regex = 'Hamachi' },
        @{ Label = 'ZeroTier';    Regex = 'ZeroTier' },
        @{ Label = 'Tailscale';   Regex = 'Tailscale' },
        @{ Label = 'Npcap';       Regex = 'Npcap|WinPcap' },
        @{ Label = 'OpenVPN';     Regex = 'OpenVPN' },
        @{ Label = 'WireGuard';   Regex = 'WireGuard' },
        @{ Label = '360安全卫士'; Regex = '360安全卫士|360杀毒' },
        @{ Label = '腾讯电脑管家'; Regex = '腾讯电脑管家' }
    )
    $apps = @()
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($p in $paths) {
        try {
            $entries = Get-ItemProperty -Path $p -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -and $_.UninstallString }
            foreach ($e in $entries) {
                foreach ($pat in $patterns) {
                    if ($e.DisplayName -match $pat.Regex) {
                        $apps += [pscustomobject]@{
                            Label = $pat.Label; Name = $e.DisplayName
                            UninstallString = $e.UninstallString
                        }
                        break
                    }
                }
            }
        } catch {}
    }
    return @($apps | Sort-Object Name -Unique)
}

function Get-VirtualAdapters {
    # 通用检测：虚拟网卡设备（虚拟机/VPN/代理类），可选卸载设备本身
    $keywords = 'VMware|VirtualBox|TAP-Windows|Wintun|WireGuard|Radmin|Famatech|Hamachi|ZeroTier|Tailscale|Clash|sing-box|Npcap|Loopback'
    $result = @()
    try {
        $devices = Get-PnpDevice -Class Net -PresentOnly -ErrorAction Stop
        foreach ($d in $devices) {
            if ($d.FriendlyName -match $keywords) {
                $result += [pscustomobject]@{ Name = $d.FriendlyName; InstanceId = $d.InstanceId }
            }
        }
    } catch {}
    return $result
}

function Select-UninstallTargets {
    param($Components, $Apps, $Devices)
    Write-Section '选择要卸载的干扰网络组件/软件/虚拟网卡'
    $total = $Components.Count + $Apps.Count + $Devices.Count
    if ($total -eq 0) {
        Write-Log '没有发现第三方干扰组件、相关软件或虚拟网卡。' 'Green'
        return @{ Components = @(); Apps = @(); Devices = @() }
    }
    $n = 0
    $index = @{}
    foreach ($c in $Components) {
        $n++; $index[$n] = @{ Kind = 'Component'; Item = $c }
        $tag = if ($c.Recommended) { '【推荐卸载】' } else { '【可选】' }
        $bound = if ($c.Adapters.Count -gt 0) { "绑在：{0}" -f ($c.Adapters -join ', ') } else { '已注册未绑定' }
        Write-Log ("  {0}. {1} 组件 {2} ({3}) {4}" -f $n, $tag, $c.Name, $c.Id, $bound) $(if ($c.Recommended) { 'Yellow' } else { 'Gray' })
        if ($c.Note) { Write-Log ("     {0}" -f $c.Note) 'DarkGray' }
    }
    foreach ($a in $Apps) {
        $n++; $index[$n] = @{ Kind = 'App'; Item = $a }
        Write-Log ("  {0}. 【可选】卸载软件本体：{1}（打开它自己的卸载窗口，需手动确认）" -f $n, $a.Name)
    }
    foreach ($d in $Devices) {
        $n++; $index[$n] = @{ Kind = 'Device'; Item = $d }
        Write-Log ("  {0}. 【可选】卸载虚拟网卡设备：{1}" -f $n, $d.Name)
    }
    Write-Host ''
    Write-Host '  直接回车 = 只卸载【推荐卸载】的组件'
    Write-Host '  输入 A   = 卸载全部第三方组件（不含软件本体和虚拟网卡）'
    Write-Host '  输入编号 = 只卸载选中的，如 1,3,5'
    Write-Host '  输入 N   = 都不卸载'
    $ans = Read-Host '请选择'
    $selComp = @(); $selApps = @(); $selDevices = @()
    if ([string]::IsNullOrWhiteSpace($ans)) {
        $selComp = @($Components | Where-Object { $_.Recommended })
    } elseif ($ans.Trim() -match '^[nN]$') {
        # 都不卸载
    } elseif ($ans.Trim() -match '^[aA]$') {
        $selComp = @($Components)
    } else {
        foreach ($tok in ($ans -split '[,，\s]+')) {
            if ($tok -match '^\d+$' -and $index.ContainsKey([int]$tok)) {
                $entry = $index[[int]$tok]
                if ($entry.Kind -eq 'Component') { $selComp += $entry.Item }
                elseif ($entry.Kind -eq 'App') { $selApps += $entry.Item }
                else { $selDevices += $entry.Item }
            }
        }
    }
    if ($selComp.Count -gt 0) {
        Write-Log ("将卸载组件：{0}" -f (($selComp | ForEach-Object { $_.Id }) -join ', ')) 'Yellow'
    }
    if ($selApps.Count -gt 0) {
        Write-Log ("将卸载软件本体：{0}" -f (($selApps | ForEach-Object { $_.Name }) -join ', ')) 'Yellow'
    }
    if ($selDevices.Count -gt 0) {
        Write-Log ("将卸载虚拟网卡：{0}" -f (($selDevices | ForEach-Object { $_.Name }) -join ', ')) 'Yellow'
    }
    if ($selComp.Count -eq 0 -and $selApps.Count -eq 0 -and $selDevices.Count -eq 0) {
        Write-Log '不卸载任何东西。'
    }
    return @{ Components = @($selComp); Apps = @($selApps); Devices = @($selDevices) }
}

function Uninstall-SelectedTargets {
    param($Selection)
    if ($Selection.Components.Count -eq 0 -and $Selection.Apps.Count -eq 0 -and $Selection.Devices.Count -eq 0) { return }
    Write-Section '卸载选中的干扰组件/软件/虚拟网卡'
    foreach ($d in $Selection.Devices) {
        Write-Log ("卸载虚拟网卡设备：{0}" -f $d.Name) 'Yellow'
        Invoke-Cmd ('pnputil /remove-device "{0}"' -f $d.InstanceId) | Out-Null
    }
    foreach ($c in $Selection.Components) {
        Write-Log ("卸载组件 {0} ({1}) ..." -f $c.Name, $c.Id) 'Yellow'
        Invoke-Cmd ("netcfg -u {0}" -f $c.Id) | Out-Null
    }
    if ($Selection.Components.Count -gt 0) {
        $nc = Invoke-Cmd 'netcfg -s n'
        foreach ($c in $Selection.Components) {
            if (($nc -join "`n") -match ("(?im)^\s*{0}\s" -f [regex]::Escape($c.Id))) {
                Write-Log ("警告：{0} 卸载后仍在组件列表里，可能需要重启后再查，或卸载对应软件本体。" -f $c.Id) 'Red'
            } else {
                Write-Log ("已确认 {0} 不在组件列表里，卸载干净。" -f $c.Id) 'Green'
            }
        }
    }
    foreach ($a in $Selection.Apps) {
        Write-Log ("调用 {0} 的官方卸载程序，请在弹出的窗口里完成确认..." -f $a.Name) 'Yellow'
        try {
            $cmd = $a.UninstallString.Trim()
            if ($cmd -match '^"([^"]+)"\s*(.*)$') {
                if ([string]::IsNullOrWhiteSpace($Matches[2])) {
                    Start-Process -FilePath $Matches[1] -Wait -ErrorAction Stop
                } else {
                    Start-Process -FilePath $Matches[1] -ArgumentList $Matches[2] -Wait -ErrorAction Stop
                }
            } else {
                Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', $cmd) -Wait -ErrorAction Stop
            }
            Write-Log ("{0} 卸载程序已结束。" -f $a.Name) 'Green'
        } catch {
            Write-Log ("调用卸载程序失败，请去「设置-应用」手动卸载 {0}：{1}" -f $a.Name, $_.Exception.Message) 'Red'
        }
    }
}

function Repair-ProxyBindingsDns {
    Write-Section '关代理 / 恢复协议绑定 / DNS 改自动 / 续租 IP'
    try {
        $inet = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
        $proxyOn = (Get-ItemProperty -Path $inet -Name 'ProxyEnable' -ErrorAction SilentlyContinue).ProxyEnable
        $proxySrv = (Get-ItemProperty -Path $inet -Name 'ProxyServer' -ErrorAction SilentlyContinue).ProxyServer
        Write-Log ("当前手动代理：ProxyEnable={0} ProxyServer={1}" -f $proxyOn, $proxySrv)
        if ($proxyOn -eq 1) {
            Set-ItemProperty -Path $inet -Name 'ProxyEnable' -Value 0 -ErrorAction Stop
            Write-Log '已关闭手动代理（原代理地址保留在注册表，需要时可在设置里重新打开）。' 'Green'
        }
    } catch {
        Write-Log ("处理代理失败：{0}" -f $_.Exception.Message) 'Yellow'
    }
    try {
        $upAdapters = @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })
        foreach ($ad in $upAdapters) {
            foreach ($cid in @('ms_tcpip','ms_tcpip6')) {
                try { Enable-NetAdapterBinding -Name $ad.Name -ComponentID $cid -ErrorAction Stop } catch {}
            }
            try { Set-DnsClientServerAddress -InterfaceAlias $ad.Name -ResetServerAddresses -ErrorAction Stop } catch {}
            Write-Log ("已恢复 {0} 的 IPv4/IPv6 绑定并把 DNS 改回自动。" -f $ad.Name)
        }
        if ($upAdapters.Count -eq 0) { Write-Log '没有处于连接状态的网卡，跳过绑定/DNS 修复。' 'Yellow' }
    } catch {
        Write-Log ("恢复绑定失败：{0}" -f $_.Exception.Message) 'Yellow'
    }
    Invoke-Cmd 'netsh winhttp reset proxy' | Out-Null
    Invoke-Cmd 'ipconfig /flushdns' | Out-Null
    Invoke-Cmd 'ipconfig /release' | Out-Null
    Invoke-Cmd 'ipconfig /renew' | Out-Null
}

function Test-Connectivity {
    Write-Section '连通性测试（IP / 网关 / 外网 / DNS）'
    $ok = $false
    try {
        $configs = @(Get-NetIPConfiguration -ErrorAction Stop |
            Where-Object { $_.IPv4Address -and $_.IPv4DefaultGateway })
        if ($configs.Count -eq 0) {
            Write-Log '没有任何网卡拿到 IPv4 地址和默认网关：要么没连上 WiFi/网线，要么 DHCP 被挡（干扰组件/路由器问题）。' 'Red'
        }
        foreach ($cfg in $configs) {
            $ip = $cfg.IPv4Address[0].IPAddress
            $gw = $cfg.IPv4DefaultGateway[0].NextHop
            $dns = ($cfg.DNSServer | Where-Object { $_.AddressFamily -eq 2 } |
                    ForEach-Object { $_.ServerAddresses }) -join ', '
            Write-Log ("{0}：IP={1} 网关={2} DNS={3}" -f $cfg.InterfaceAlias, $ip, $gw, $dns)
            if ($ip -like '169.254.*') {
                Write-Log '  IP 是 169.254 开头，没拿到 DHCP 地址。' 'Red'
                continue
            }
            $gwOk = Test-Connection -ComputerName $gw -Count 2 -Quiet -ErrorAction SilentlyContinue
            Write-Log ("  ping 网关 {0}：{1}" -f $gw, $(if ($gwOk) { '通' } else { '不通' })) $(if ($gwOk) { 'Green' } else { 'Red' })
            $wanOk = Test-Connection -ComputerName '223.5.5.5' -Count 2 -Quiet -ErrorAction SilentlyContinue
            Write-Log ("  ping 外网 223.5.5.5：{0}" -f $(if ($wanOk) { '通' } else { '不通' })) $(if ($wanOk) { 'Green' } else { 'Red' })
            $dnsOk = $false
            try {
                $r = Resolve-DnsName -Name 'www.baidu.com' -DnsOnly -ErrorAction Stop
                if ($r) { $dnsOk = $true }
            } catch {}
            Write-Log ("  DNS 解析 www.baidu.com：{0}" -f $(if ($dnsOk) { '正常' } else { '失败' })) $(if ($dnsOk) { 'Green' } else { 'Red' })
            if ($gwOk -and $wanOk -and $dnsOk) { $ok = $true }
        }
    } catch {
        Write-Log ("连通性测试失败：{0}" -f $_.Exception.Message) 'Yellow'
    }
    if ($ok) {
        Write-Log '结论：网络已通（网关、外网、DNS 都正常）。' 'Green'
    } else {
        Write-Log '结论：网络还不通。看上面哪一层断的：没 IP 查 DHCP/干扰组件，网关不通查路由器连接，外网不通查宽带/认证，DNS 失败改 DNS。' 'Yellow'
    }
    return $ok
}

function Show-ConnectivityDiagnosis {
    Write-Section '第三方干扰组件扫描'
    $comps = Get-ThirdPartyComponents
    if ($comps.Count -eq 0) {
        Write-Log '没有发现第三方组件。' 'Green'
    }
    foreach ($c in $comps) {
        $tag = if ($c.Recommended) { '【推荐卸载】' } else { '【可选】' }
        Write-Log ("{0} {1} ({2}) 绑在：{3}" -f $tag, $c.Name, $c.Id, ($c.Adapters -join ', ')) $(if ($c.Recommended) { 'Yellow' } else { 'Gray' })
        if ($c.Note) { Write-Log ("  {0}" -f $c.Note) 'DarkGray' }
    }
    try {
        $inet = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
        $proxyOn = (Get-ItemProperty -Path $inet -Name 'ProxyEnable' -ErrorAction SilentlyContinue).ProxyEnable
        $proxySrv = (Get-ItemProperty -Path $inet -Name 'ProxyServer' -ErrorAction SilentlyContinue).ProxyServer
        Write-Log ("手动代理：ProxyEnable={0} ProxyServer={1}" -f $proxyOn, $proxySrv) $(if ($proxyOn -eq 1) { 'Yellow' } else { 'Gray' })
    } catch {}
    try {
        $hostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
        $hostLines = @(Get-Content -Path $hostsPath -ErrorAction Stop |
            Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' })
        if ($hostLines.Count -gt 0) {
            Write-Log ("hosts 文件有 {0} 条生效记录（默认应为 0 条，多了可能是劫持或代理软件残留）：" -f $hostLines.Count) 'Yellow'
            foreach ($h in ($hostLines | Select-Object -First 10)) { Write-Log ("  {0}" -f $h.Trim()) 'DarkGray' }
        } else {
            Write-Log 'hosts 文件干净。' 'Green'
        }
    } catch {}
    $vAdapters = Get-VirtualAdapters
    if ($vAdapters.Count -gt 0) {
        Write-Log ("发现虚拟网卡：{0}" -f (($vAdapters | ForEach-Object { $_.Name }) -join ', ')) 'Yellow'
    }
    Test-Connectivity | Out-Null
}

function Invoke-Repair {
    Write-Section '一键修复开始'
    Write-Log '修复前先尝试创建系统还原点（失败不影响继续）...'
    try {
        Enable-ComputerRestore -Drive $env:SystemDrive -ErrorAction Stop
        Checkpoint-Computer -Description 'NetworkFixTool 修复前' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        Write-Log '还原点已创建。' 'Green'
    } catch {
        Write-Log ("还原点创建失败（可能 24 小时内已建过）：{0}" -f $_.Exception.Message) 'Yellow'
    }

    $selection = Select-UninstallTargets (Get-ThirdPartyComponents) (Get-UninstallableApps) (Get-VirtualAdapters)

    Backup-Registry
    Repair-Services
    Repair-VmwareClsid
    Uninstall-SelectedTargets $selection
    Repair-ClassFilters
    Repair-Stack
    Repair-ProxyBindingsDns

    $deep = Ask-YesNo '是否执行深度网络重置 netcfg -d？它会删除并重装所有网卡，虚拟网卡/VPN 配置会被清掉，之后必须重启。一般先不做，重启后还不行再跑一遍选它。' $false
    if ($deep) {
        Write-Section '深度网络重置（netcfg -d）'
        Invoke-Cmd 'netcfg -d' -Live | Out-Null
        Write-Log '深度重置完成，重启后 Windows 会自动重装网卡。' 'Green'
    } else {
        Repair-Devices
    }

    if (Ask-YesNo '是否顺便运行系统文件修复 sfc /scannow？约需 10-20 分钟，之前跑过且无冲突可以跳过。' $false) {
        Write-Section '系统文件修复'
        Invoke-Cmd 'DISM /Online /Cleanup-Image /CheckHealth' -Live | Out-Null
        Invoke-Cmd 'sfc /scannow' -Live | Out-Null
    }

    Write-Section '修复后复查'
    Test-Connectivity | Out-Null
    $bad = Get-Code56Devices
    if ($bad.Count -eq 0) {
        Write-Log '当前没有网卡报错误 56。重启一次后测试 WiFi / 拓展坞网口 / USB 共享。' 'Green'
    } else {
        Write-Log ("仍有 {0} 块网卡报 56。先重启，重启后等 2-3 分钟再看设备管理器；还不行就把桌面上的报告文件夹发给帮你排查的人，或走系统还原/保留文件修复安装。" -f $bad.Count) 'Yellow'
    }
    Write-Log ("报告和注册表备份在：{0}" -f $workDir) 'Cyan'

    if (Ask-YesNo '现在重启电脑吗？' $true) {
        Write-Log '10 秒后重启...' 'Yellow'
        & shutdown.exe /r /t 10 /c 'NetworkFixTool 修复完成，重启生效'
    } else {
        Write-Log '记得手动重启一次再测试网络。' 'Yellow'
    }
}

