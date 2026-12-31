<# NetworkFixTool 控制台版入口：逻辑在 NetworkFixCore.ps1，GUI 版见 NetworkFixGUI.ps1 #>
. (Join-Path $PSScriptRoot 'NetworkFixCore.ps1')

# ---------- 主菜单 ----------
Clear-Host
Write-Host '============================================================' -ForegroundColor Cyan
Write-Host '  Windows 网络排查与修复工具 v5 通用版（错误 56 / 连上没网）' -ForegroundColor Cyan
Write-Host '============================================================' -ForegroundColor Cyan
Write-Host ''
Write-Host '  直接按回车 = 全自动修复（推荐）：扫描干扰组件让你勾选卸载，'
Write-Host '               自动关代理、恢复绑定、DNS 改自动、续租 IP 并测连通性'
Write-Host '  输入 1     = 只诊断，生成报告，不改系统'
Write-Host '  输入 2     = 全自动修复'
Write-Host '  输入 3     = 打开系统还原'
Write-Host '  输入 0     = 退出'
Write-Host ''
$choice = Read-Host '请选择'
if ([string]::IsNullOrWhiteSpace($choice)) { $choice = '2' }

switch ($choice.Trim()) {
    '1' {
        Show-Diagnosis
        Write-Log ''
        Write-Log ("诊断完成，报告在：{0}" -f $logFile) 'Cyan'
        Start-Process notepad.exe $logFile
    }
    '2' {
        Show-Diagnosis
        Invoke-Repair
    }
    '3' {
        Write-Log '正在打开系统还原，选故障出现之前的还原点即可。'
        Start-Process rstrui.exe
    }
    default {
        Write-Host '已退出。'
    }
}

Write-Host ''
Write-Host ("报告文件夹：{0}" -f $workDir) -ForegroundColor Cyan
Read-Host '按回车关闭窗口'
