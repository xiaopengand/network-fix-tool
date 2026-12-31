# NetworkFixTool — Windows 网络排查与修复工具

修复 Windows 网卡**错误 56**（Code 56：Windows 仍在设置此设备的类配置）和
**连上 WiFi 但没有网络**，根源定位到残留的第三方过滤组件并勾选卸载。

> Fixes Windows network adapter **Code 56** and "connected but no internet"
> caused by orphaned third-party filter drivers (VMware Bridge, Huorong, etc.).
> Scans bound components, detects orphans, lets you pick what to uninstall,
> then auto-repairs services, bindings, proxy, DNS and IP. GUI + console, PowerShell.

## 这类故障长什么样

- WiFi、有线、拓展坞网口、USB 手机共享**所有网卡一起报错误 56**，PE 里 WiFi 正常
- 删掉残留注册表后网卡恢复、能连 WiFi，但**没有网络**，连接详细信息全空、拿不到 IP
- 装/卸虚拟机、VPN、加速器、杀毒软件之后突然断网；网络重置、重装驱动、sfc 都没用

典型根因：VMware 被卸载或移动后，`vmware_bridge` 桥接组件还绑在所有网卡上，
其 CLSID 指向的 `vmnetbridge.dll` 已不存在，卡住所有网卡的类配置和流量。
火绒 `hrndis6`、VirtualBox、Npcap、TAP/Wintun 等过滤驱动残留同理。

## 功能

- **全自动修复**：建还原点、备份注册表、恢复关键服务启动类型、删残留注册表、
  清理 Net 类残留过滤项、重置 Winsock/TCP-IP、关手动与 WinHTTP 代理、
  恢复 IPv4/IPv6 绑定、DNS 改自动、续租 IP
- **干扰项扫描 + 勾选卸载**：扫描所有绑在网卡上的第三方组件、相关软件本体
  （火绒 / VMware / VirtualBox / Radmin / Hamachi / ZeroTier / Tailscale / Npcap /
  OpenVPN / WireGuard / 360 / 腾讯电脑管家）、虚拟网卡设备；
  自动判定残留（驱动服务或驱动文件已不存在）并标【推荐卸载】，
  卸载后复查组件列表确认卸载干净
- **连通性定位**：自动测 IP / 网关 / 外网 / DNS，报告断在哪一层
- **诊断报告**：网卡错误码、服务、组件、代理、hosts、setupapi 错误行，全部写入桌面报告
- 可选深度重置 `netcfg -d`、sfc 系统文件修复、修复后自动重启

## 用法

GUI 版（推荐）：

1. 下载本仓库（Code → Download ZIP），解压
2. 双击 `NetworkFixGUI.bat`，管理员权限点「是」，窗口打开自动扫描
3. 左边勾选要卸载的干扰项（【推荐卸载】已自动勾好），点「全自动修复」
4. 修复后重启，测试网络

控制台版：双击 `NetworkFix.bat`，直接回车全自动修复，按编号勾选要卸载的项；
输入 `1` 只诊断不改系统，输入 `3` 打开系统还原。

报告和注册表备份在桌面 `NetworkFix-日期时间` 文件夹，`report.txt` 是完整报告。

## 环境

Windows 10/11，自带 PowerShell 5.1 即可，无需安装任何依赖。不要在 PE 里运行。

## 注意

- 卸载杀毒过滤驱动后其网络防护失效，想用请重装该杀毒软件
- 卸载虚拟机桥接组件后虚拟机桥接联网失效，重装虚拟机软件会自动装回
- 深度重置 `netcfg -d` 后 WiFi 密码可能要重输，VPN/虚拟网卡可能要重装，一般先不勾

## 测试

`tests/run-tests.ps1` 为模拟数据单元测试（组件扫描、残留判定、勾选解析、
卸载命令生成、连通性判定），`tests/TEST-REPORT.txt` 为测试报告。

## License

MIT
