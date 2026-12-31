$ErrorActionPreference = 'Continue'
$base = Join-Path $PSScriptRoot '..'
$script:Pass = 0; $script:Fail = 0; $script:Failures = @()
function Assert {
    param([string]$Name, [bool]$Cond)
    if ($Cond) { $script:Pass++; Write-Host "PASS  $Name" }
    else { $script:Fail++; $script:Failures += $Name; Write-Host "FAIL  $Name" }
}

# ---- 1. AST 真语法解析 ----
foreach ($f in @('NetworkFixCore.ps1','NetworkFix.ps1','NetworkFixGUI.ps1')) {
    $tokens = $null; $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $base $f), [ref]$tokens, [ref]$errors)
    Assert "语法解析 $f" ($errors.Count -eq 0)
    foreach ($e in $errors) { Write-Host "      $($e.Message) @line $($e.Extent.StartLineNumber)" }
}

# ---- 2. 提取核心函数定义到当前会话 ----
$coreText = Get-Content (Join-Path $base 'NetworkFixCore.ps1') -Raw -Encoding UTF8
$ast = [System.Management.Automation.Language.Parser]::ParseInput($coreText, [ref]$null, [ref]$null)
$funcAsts = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
foreach ($fa in $funcAsts) { Invoke-Expression $fa.Extent.Text }
Assert "核心函数提取 ($($funcAsts.Count) 个)" ($funcAsts.Count -ge 20)

# 全局变量（核心库顶层本会设置的）
$script:logFile = Join-Path ([IO.Path]::GetTempPath()) 'networkfix-test.log'
$logFile = $script:logFile
$workDir = [IO.Path]::GetTempPath(); $backupDir = $workDir
$NetClassKey = 'HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
$NetClassPs  = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
$VmwareClsid = 'HKLM\SOFTWARE\Classes\CLSID\{3d09c1ca-2bcc-40b7-b9bb-3f3ec143a87b}'
$VmwarePs    = 'HKLM:\SOFTWARE\Classes\CLSID\{3d09c1ca-2bcc-40b7-b9bb-3f3ec143a87b}'

# ---- Mocks ----
$script:Logs = @(); $script:Cmds = @(); $script:ReadQueue = @()
function Write-Log { param([string]$Text = '', [string]$Color = 'Gray') $script:Logs += $Text }
function Invoke-Cmd {
    param([string]$Command, [switch]$Live)
    $script:Cmds += $Command
    if ($Command -eq 'netcfg -s n') { return @('ms_tcpip   TCP/IP', 'ms_msclient  Client') }
    return @('ok')
}
function Read-Host { param([string]$Prompt) $v = $script:ReadQueue[0]; $script:ReadQueue = @($script:ReadQueue | Select-Object -Skip 1); return $v }

# ---- 3. 第三方组件扫描 + 残留判定 ----
function Get-NetAdapterBinding {
    param([switch]$AllBindings)
    return @(
        [pscustomobject]@{ Name='WLAN'; ComponentID='vmware_bridge'; DisplayName='VMware Bridge Protocol'; Enabled=$true },
        [pscustomobject]@{ Name='WLAN'; ComponentID='hrndis6'; DisplayName='Huorong NDIS Filter Driver'; Enabled=$true },
        [pscustomobject]@{ Name='WLAN'; ComponentID='ms_tcpip'; DisplayName='TCP/IPv4'; Enabled=$true },
        [pscustomobject]@{ Name='以太网'; ComponentID='vboxnetlwf'; DisplayName='VirtualBox NDIS6 Bridged Networking Driver'; Enabled=$true },
        [pscustomobject]@{ Name='WLAN'; ComponentID='npcap'; DisplayName='Npcap Packet Driver'; Enabled=$false }
    )
}
$script:ExistingSys = Join-Path ([IO.Path]::GetTempPath()) 'vboxnetlwf.sys'
New-Item -ItemType File -Path $script:ExistingSys -Force | Out-Null
function Test-Path {
    param([string]$Path)
    if ($Path -like '*CLSID*') { return $true }                 # VMware CLSID 存在
    if ($Path -like '*vmnetbridge.dll') { return $false }       # dll 不存在 -> 残留
    if ($Path -like '*Services\VMnetBridge') { return $false }  # 服务不存在 -> 残留
    if ($Path -like '*Services\hrndis6') { return $true }
    if ($Path -like '*Services\VBoxNetLwf') { return $true }
    if ($Path -like '*Services\npcap') { return $false }        # npcap 服务不存在 -> 残留
    if ($Path -eq $script:ExistingSys) { return $true }
    return $false
}
function Get-ItemProperty {
    param([string]$Path, [string]$Name)
    if ($Path -like '*InprocServer32') { return [pscustomobject]@{ '(default)' = 'D:\VMware\vmnetbridge.dll' } }
    if ($Path -like '*Services\VBoxNetLwf') { return [pscustomobject]@{ ImagePath = $script:ExistingSys } }
    if ($Path -like '*Services\hrndis6') { return [pscustomobject]@{ ImagePath = $script:ExistingSys } }
    throw 'not found'
}
$comps = @(Get-ThirdPartyComponents)
Assert '扫描过滤掉微软组件 ms_tcpip' (-not ($comps.Id -contains 'ms_tcpip'))
Assert '扫描到 4 个第三方组件' ($comps.Count -eq 4)
Assert 'VMware 残留标推荐卸载' (($comps | Where-Object Id -eq 'vmware_bridge').Recommended -eq $true)
Assert '火绒标推荐卸载' (($comps | Where-Object Id -eq 'hrndis6').Recommended -eq $true)
Assert 'VirtualBox 正常组件不推荐' (($comps | Where-Object Id -eq 'vboxnetlwf').Recommended -eq $false)
Assert 'Npcap 服务缺失标残留推荐' (($comps | Where-Object Id -eq 'npcap').Recommended -eq $true)

# ---- 4. 勾选解析 ----
$apps = @([pscustomobject]@{ Label='火绒'; Name='火绒安全'; UninstallString='"C:\Huorong\uninst.exe"' })
$devs = @([pscustomobject]@{ Name='VMware Virtual Ethernet Adapter VMnet8'; InstanceId='ROOT\VMWARE\0000' })
$script:ReadQueue = @('')
$sel = Select-UninstallTargets $comps $apps $devs
Assert '回车=只卸推荐项(3个)' ($sel.Components.Count -eq 3 -and $sel.Apps.Count -eq 0 -and $sel.Devices.Count -eq 0)
$script:ReadQueue = @('A')
$sel = Select-UninstallTargets $comps $apps $devs
Assert 'A=全部组件(4个)' ($sel.Components.Count -eq 4)
$script:ReadQueue = @('1,5,6')
$sel = Select-UninstallTargets $comps $apps $devs
Assert '编号选择含组件+软件+虚拟网卡' ($sel.Components.Count -eq 1 -and $sel.Apps.Count -eq 1 -and $sel.Devices.Count -eq 1)
$script:ReadQueue = @('N')
$sel = Select-UninstallTargets $comps $apps $devs
Assert 'N=都不卸' ($sel.Components.Count -eq 0 -and $sel.Apps.Count -eq 0 -and $sel.Devices.Count -eq 0)
$script:ReadQueue = @('99,abc,2')
$sel = Select-UninstallTargets $comps $apps $devs
Assert '非法编号被忽略' ($sel.Components.Count -eq 1)
$sel = Select-UninstallTargets @() @() @()
Assert '无干扰项时直接返回空' ($sel.Components.Count -eq 0)

# ---- 5. 卸载命令生成 ----
$script:Cmds = @()
$sel = @{ Components = @($comps | Where-Object { $_.Id -in @('vmware_bridge','hrndis6') })
          Apps = @(); Devices = $devs }
Uninstall-SelectedTargets $sel
Assert '生成 netcfg -u vmware_bridge' ($script:Cmds -contains 'netcfg -u vmware_bridge')
Assert '生成 netcfg -u hrndis6' ($script:Cmds -contains 'netcfg -u hrndis6')
Assert '生成 pnputil 卸载虚拟网卡' (($script:Cmds -join ' ') -match 'pnputil /remove-device')
Assert '卸载后复查 netcfg -s n' ($script:Cmds -contains 'netcfg -s n')
$script:Cmds = @()
Uninstall-SelectedTargets @{ Components=@(); Apps=@(); Devices=@() }
Assert '空选择不执行任何命令' ($script:Cmds.Count -eq 0)

# ---- 6. 连通性判定 ----
function Get-NetIPConfiguration {
    return @([pscustomobject]@{
        InterfaceAlias = 'WLAN'
        IPv4Address = @([pscustomobject]@{ IPAddress = $script:MockIp })
        IPv4DefaultGateway = if ($script:MockGw) { @([pscustomobject]@{ NextHop = $script:MockGw }) } else { $null }
        DNSServer = @([pscustomobject]@{ AddressFamily = 2; ServerAddresses = @('223.5.5.5') })
    })
}
function Test-Connection { param([string]$ComputerName, [int]$Count, [switch]$Quiet) return $script:MockPing }
function Resolve-DnsName {
    param([string]$Name, [switch]$DnsOnly)
    if ($script:MockDns) { return [pscustomobject]@{ Name = $Name } } else { throw 'dns fail' }
}
$script:MockIp='192.168.1.50'; $script:MockGw='192.168.1.1'; $script:MockPing=$true; $script:MockDns=$true
Assert '连通性全通判定为通' ((Test-Connectivity) -eq $true)
$script:MockDns=$false
Assert 'DNS 失败判定为不通' ((Test-Connectivity) -eq $false)
$script:MockIp='169.254.10.20'; $script:MockDns=$true
Assert '169.254 判定为不通' ((Test-Connectivity) -eq $false)
$script:MockGw=$null; $script:MockIp='192.168.1.50'
Assert '无网关判定为不通' ((Test-Connectivity) -eq $false)

# ---- 7. Ask-YesNo ----
$script:ReadQueue = @(''); Assert 'Ask-YesNo 默认是' ((Ask-YesNo 'q' $true) -eq $true)
$script:ReadQueue = @(''); Assert 'Ask-YesNo 默认否' ((Ask-YesNo 'q' $false) -eq $false)
$script:ReadQueue = @('y'); Assert 'Ask-YesNo y' ((Ask-YesNo 'q' $false) -eq $true)
$script:ReadQueue = @('n'); Assert 'Ask-YesNo n' ((Ask-YesNo 'q' $true) -eq $false)

# ---- 8. 虚拟网卡识别 ----
function Get-PnpDevice {
    param([string]$Class, [switch]$PresentOnly)
    return @(
        [pscustomobject]@{ FriendlyName='Intel(R) Wi-Fi 6 AX201'; InstanceId='PCI\1' },
        [pscustomobject]@{ FriendlyName='VMware Virtual Ethernet Adapter VMnet1'; InstanceId='ROOT\2' },
        [pscustomobject]@{ FriendlyName='TAP-Windows Adapter V9'; InstanceId='ROOT\3' },
        [pscustomobject]@{ FriendlyName='Realtek USB FE Family Controller'; InstanceId='USB\4' }
    )
}
$vdevs = @(Get-VirtualAdapters)
Assert '虚拟网卡识别 2 个、物理网卡不误报' ($vdevs.Count -eq 2)

Write-Host ''
Write-Host "结果：$script:Pass 通过，$script:Fail 失败"
if ($script:Fail -gt 0) { Write-Host ("失败项：" + ($script:Failures -join '；')); exit 1 }
