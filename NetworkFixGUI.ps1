<# NetworkFixTool GUI 版：勾选干扰项 -> 全自动修复。逻辑复用 NetworkFixCore.ps1 #>
. (Join-Path $PSScriptRoot 'NetworkFixCore.ps1')

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Windows 网络排查与修复工具 v5 通用版'
$form.Size = New-Object System.Drawing.Size(980, 680)
$form.StartPosition = 'CenterScreen'
$form.MinimumSize = New-Object System.Drawing.Size(860, 560)
$font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10)
$form.Font = $font

$title = New-Object System.Windows.Forms.Label
$title.Text = '勾选要卸载的干扰项（【推荐卸载】已自动勾好），然后点「全自动修复」'
$title.Location = New-Object System.Drawing.Point(12, 10)
$title.AutoSize = $true
$form.Controls.Add($title)

$list = New-Object System.Windows.Forms.CheckedListBox
$list.Location = New-Object System.Drawing.Point(12, 38)
$list.Size = New-Object System.Drawing.Size(430, 470)
$list.Anchor = 'Top,Bottom,Left'
$list.CheckOnClick = $true
$form.Controls.Add($list)

$logBox = New-Object System.Windows.Forms.RichTextBox
$logBox.Location = New-Object System.Drawing.Point(452, 38)
$logBox.Size = New-Object System.Drawing.Size(500, 470)
$logBox.Anchor = 'Top,Bottom,Left,Right'
$logBox.ReadOnly = $true
$logBox.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
$logBox.ForeColor = [System.Drawing.Color]::Gainsboro
$logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$form.Controls.Add($logBox)

$btnScan = New-Object System.Windows.Forms.Button
$btnScan.Text = '重新扫描'
$btnScan.Location = New-Object System.Drawing.Point(12, 518)
$btnScan.Size = New-Object System.Drawing.Size(100, 36)
$btnScan.Anchor = 'Bottom,Left'
$form.Controls.Add($btnScan)

$btnDiag = New-Object System.Windows.Forms.Button
$btnDiag.Text = '只诊断'
$btnDiag.Location = New-Object System.Drawing.Point(120, 518)
$btnDiag.Size = New-Object System.Drawing.Size(100, 36)
$btnDiag.Anchor = 'Bottom,Left'
$form.Controls.Add($btnDiag)

$btnRepair = New-Object System.Windows.Forms.Button
$btnRepair.Text = '全自动修复'
$btnRepair.Location = New-Object System.Drawing.Point(228, 518)
$btnRepair.Size = New-Object System.Drawing.Size(130, 36)
$btnRepair.Anchor = 'Bottom,Left'
$btnRepair.BackColor = [System.Drawing.Color]::FromArgb(0, 120, 215)
$btnRepair.ForeColor = [System.Drawing.Color]::White
$form.Controls.Add($btnRepair)

$btnReport = New-Object System.Windows.Forms.Button
$btnReport.Text = '打开报告文件夹'
$btnReport.Location = New-Object System.Drawing.Point(366, 518)
$btnReport.Size = New-Object System.Drawing.Size(130, 36)
$btnReport.Anchor = 'Bottom,Left'
$form.Controls.Add($btnReport)

$chkDeep = New-Object System.Windows.Forms.CheckBox
$chkDeep.Text = '深度重置 netcfg -d（清虚拟网卡/VPN 配置，一般不勾）'
$chkDeep.Location = New-Object System.Drawing.Point(12, 562)
$chkDeep.AutoSize = $true
$chkDeep.Anchor = 'Bottom,Left'
$form.Controls.Add($chkDeep)

$chkReboot = New-Object System.Windows.Forms.CheckBox
$chkReboot.Text = '修复后自动重启'
$chkReboot.Location = New-Object System.Drawing.Point(12, 590)
$chkReboot.AutoSize = $true
$chkReboot.Anchor = 'Bottom,Left'
$form.Controls.Add($chkReboot)

$status = New-Object System.Windows.Forms.Label
$status.Text = '就绪'
$status.Location = New-Object System.Drawing.Point(452, 562)
$status.AutoSize = $true
$status.Anchor = 'Bottom,Left'
$form.Controls.Add($status)

# 日志改走 GUI（覆盖核心库的 Write-Log，报告文件照常写）
function Write-Log {
    param([string]$Text = '', [string]$Color = 'Gray')
    $map = @{
        'Red' = [System.Drawing.Color]::LightCoral
        'Green' = [System.Drawing.Color]::LightGreen
        'Yellow' = [System.Drawing.Color]::Khaki
        'Cyan' = [System.Drawing.Color]::LightSkyBlue
        'DarkGray' = [System.Drawing.Color]::Gray
    }
    $c = $map[$Color]
    if (-not $c) { $c = [System.Drawing.Color]::Gainsboro }
    $logBox.SelectionStart = $logBox.TextLength
    $logBox.SelectionLength = 0
    $logBox.SelectionColor = $c
    $logBox.AppendText($Text + "`r`n")
    $logBox.ScrollToCaret()
    Add-Content -Path $logFile -Value $Text -Encoding UTF8
    [System.Windows.Forms.Application]::DoEvents()
}

$script:Items = New-Object System.Collections.ArrayList

function Invoke-Scan {
    $status.Text = '正在扫描...'
    $list.Items.Clear()
    $script:Items.Clear()
    Write-Section '扫描干扰项'
    foreach ($c in (Get-ThirdPartyComponents)) {
        $tag = if ($c.Recommended) { '【推荐卸载】' } else { '【可选】' }
        $bound = if ($c.Adapters.Count -gt 0) { "绑在：{0}" -f ($c.Adapters -join ', ') } else { '已注册未绑定' }
        $text = "{0} 组件 {1} ({2}) {3}" -f $tag, $c.Name, $c.Id, $bound
        $idx = $list.Items.Add($text)
        if ($c.Note) { Write-Log ("     {0}" -f $c.Note) 'DarkGray' }
        $list.SetItemChecked($idx, [bool]$c.Recommended)
        [void]$script:Items.Add(@{ Kind = 'Component'; Item = $c })
        Write-Log $text $(if ($c.Recommended) { 'Yellow' } else { 'Gray' })
    }
    foreach ($a in (Get-UninstallableApps)) {
        $idx = $list.Items.Add("【可选】卸载软件本体：$($a.Name)")
        $list.SetItemChecked($idx, $false)
        [void]$script:Items.Add(@{ Kind = 'App'; Item = $a })
    }
    foreach ($d in (Get-VirtualAdapters)) {
        $idx = $list.Items.Add("【可选】卸载虚拟网卡设备：$($d.Name)")
        $list.SetItemChecked($idx, $false)
        [void]$script:Items.Add(@{ Kind = 'Device'; Item = $d })
    }
    if ($list.Items.Count -eq 0) {
        Write-Log '没有发现第三方干扰组件、相关软件或虚拟网卡。' 'Green'
    }
    Test-Connectivity | Out-Null
    $status.Text = '扫描完成，勾好要卸载的项后点「全自动修复」'
}

function Get-Selection {
    $selComp = @(); $selApps = @(); $selDevices = @()
    foreach ($i in $list.CheckedIndices) {
        $entry = $script:Items[$i]
        if ($entry.Kind -eq 'Component') { $selComp += $entry.Item }
        elseif ($entry.Kind -eq 'App') { $selApps += $entry.Item }
        else { $selDevices += $entry.Item }
    }
    return @{ Components = @($selComp); Apps = @($selApps); Devices = @($selDevices) }
}

function Set-ButtonsEnabled {
    param([bool]$Enabled)
    $btnScan.Enabled = $Enabled
    $btnDiag.Enabled = $Enabled
    $btnRepair.Enabled = $Enabled
    $list.Enabled = $Enabled
}

$btnScan.Add_Click({ Invoke-Scan })
$btnDiag.Add_Click({
    Set-ButtonsEnabled $false
    $status.Text = '正在诊断...'
    try { Show-Diagnosis } catch { Write-Log ("诊断出错：{0}" -f $_.Exception.Message) 'Red' }
    $status.Text = "诊断完成，报告在 $logFile"
    Set-ButtonsEnabled $true
})
$btnReport.Add_Click({ Start-Process explorer.exe $workDir })
$btnRepair.Add_Click({
    $selection = Get-Selection
    $count = $selection.Components.Count + $selection.Apps.Count + $selection.Devices.Count
    $msg = "将卸载勾选的 $count 项，并自动修复服务/绑定/代理/DNS/IP。`n修复前会建还原点并备份注册表。继续吗？"
    $r = [System.Windows.Forms.MessageBox]::Show($msg, '确认修复', 'YesNo', 'Question')
    if ($r -ne 'Yes') { return }
    Set-ButtonsEnabled $false
    $status.Text = '正在修复，请勿关机...'
    try {
        Write-Section '全自动修复开始'
        try {
            Enable-ComputerRestore -Drive $env:SystemDrive -ErrorAction Stop
            Checkpoint-Computer -Description 'NetworkFixTool 修复前' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
            Write-Log '还原点已创建。' 'Green'
        } catch {
            Write-Log ("还原点创建失败（可能 24 小时内已建过）：{0}" -f $_.Exception.Message) 'Yellow'
        }
        Backup-Registry
        Repair-Services
        Repair-VmwareClsid
        Uninstall-SelectedTargets $selection
        Repair-ClassFilters
        Repair-Stack
        Repair-ProxyBindingsDns
        if ($chkDeep.Checked) {
            Write-Section '深度网络重置（netcfg -d）'
            Invoke-Cmd 'netcfg -d' -Live | Out-Null
            Write-Log '深度重置完成，重启后 Windows 会自动重装网卡。' 'Green'
        } else {
            Repair-Devices
        }
        Write-Section '修复后复查'
        $netOk = Test-Connectivity
        $bad = Get-Code56Devices
        if ($bad.Count -eq 0) {
            Write-Log '当前没有网卡报错误 56。' 'Green'
        } else {
            Write-Log ("仍有 {0} 块网卡报 56，重启后等 2-3 分钟再看；还不行就勾深度重置再跑一遍，或把报告发给帮你排查的人。" -f $bad.Count) 'Yellow'
        }
        Write-Log ("报告和注册表备份在：{0}" -f $workDir) 'Cyan'
        $status.Text = if ($netOk) { '修复完成，网络已通' } else { '修复完成，网络仍不通，看日志哪一层断的' }
        if ($chkReboot.Checked) {
            Write-Log '10 秒后重启...' 'Yellow'
            & shutdown.exe /r /t 10 /c 'NetworkFixTool 修复完成，重启生效'
        } else {
            [System.Windows.Forms.MessageBox]::Show('修复完成。建议重启一次再测试网络。', '完成', 'OK', 'Information') | Out-Null
        }
        Invoke-Scan
    } catch {
        Write-Log ("修复出错：{0}" -f $_.Exception.Message) 'Red'
        $status.Text = '修复出错，看日志'
    }
    Set-ButtonsEnabled $true
})

$form.Add_Shown({ Invoke-Scan })
[void]$form.ShowDialog()
