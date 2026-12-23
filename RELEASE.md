# FlowGuard v2.8.1 · 一键安装 LuLu

适用于 macOS 15 及以上，Apple 芯片与 Intel 共用一个安装包。首次使用推荐选择「自由联网」。仅查看网速和用量可直接选「轻量监控」，无需 LuLu 或辅助功能。

> [!IMPORTANT]
> **首次启动提示「Apple 无法验证」时，请点「完成」，不要点「移到废纸篓」。**
>
> 确认文件来自本项目的 GitHub Releases、SHA-256 校验一致且信任此版本后，打开 **系统设置 → 隐私与安全性**，向下滚动到 **安全性**，点 FlowGuard 旁的 **「仍要打开」**，按提示验证身份并点「打开」。
>
> FlowGuard 使用 Ad Hoc 签名，未经 Apple 公证。若提示文件损坏、将损坏电脑、含恶意软件或校验不符，请停止安装。[Apple 官方说明](https://support.apple.com/zh-cn/102445)

## 本次更新

- 欢迎页和「设置 → 联网保护」提供 LuLu 安装向导，显示下载进度，支持取消和重试。
- 从 Objective-See 官方仓库下载已适配的 LuLu 4.6.0，核对版本、文件大小、SHA-256、开发者签名和系统安全评估，保留已有安装。
- 自动识别网络扩展、过滤服务、配置和辅助功能状态。准备完成后再核对并确认要启用的模式，无需手动刷新。

## 安装或升级

1. 下载 [通用 DMG](https://github.com/bitwaters/FlowGuard/releases/download/v2.8.1/FlowGuard-2.8.1-universal.dmg) 和 [SHA256SUMS](https://github.com/bitwaters/FlowGuard/releases/download/v2.8.1/SHA256SUMS)。在「终端」运行 `shasum -a 256 "$HOME/Downloads/FlowGuard-2.8.1-universal.dmg"`，与清单中的 DMG 一行核对。
2. 升级前先备份规则，等待同步完成，按 ⌘Q 退出旧版。双击 DMG，将 **FlowGuard 2.8.1** 拖至 **Applications（应用程序）**，推出安装盘，再从「应用程序」打开。遇到「无法验证」时按上方说明操作。
3. 若升级后自动同步提示权限失效，请在「隐私与安全性 → 辅助功能」仅移除旧版 FlowGuard 条目，点「＋」重新添加并开启 2.8.1。

## 一键安装 LuLu

1. 选择 **自由联网 → 下一步 → 下载并安装 LuLu**。已进入轻量监控时，从「设置 → 通用 → 切换模式…」进入。
2. 在 LuLu 点「下一步」，按 macOS 提示启用 LuLu 网络扩展、允许过滤网络内容并完成向导。授权后 LuLu 会按自身策略管理连接。
3. 回到 FlowGuard，点 **「前往授权」**，在「隐私与安全性 → 辅助功能」开启 FlowGuard 2.8.1。该权限可控制应用界面，FlowGuard 用它操作 LuLu 和导入窗口。
4. 等三项检查通过，点 **「核对自由联网」**，检查要沿用的限制，最后点 **「确认开启」**。在「应用管理」关闭开关会限制新连接，已有传输可能继续。严格白名单会阻止未放行的新连接，请先核对远程工具、浏览器及其助手。

[图文教程与常见问题](https://github.com/bitwaters/FlowGuard/blob/v2.8.1/docs/GUIDE.md) · [安全与隐私](https://github.com/bitwaters/FlowGuard/blob/v2.8.1/SECURITY.md)
