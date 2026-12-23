# FlowGuard v2.8.0 · 流量卫士

**手机热点流量突然涨了？** 在「联网监控」里按下载速度排序，展开应用就能看到是哪个进程在传输。选「自由联网」，只关掉不需要的程序，其他应用仍可照常联网。

**[下载 FlowGuard 2.8.0 通用安装包（DMG）](https://github.com/bitwaters/FlowGuard/releases/download/v2.8.0/FlowGuard-2.8.0-universal.dmg)** · [备用 ZIP](https://github.com/bitwaters/FlowGuard/releases/download/v2.8.0/FlowGuard-2.8.0-universal.zip) · [完整中文教程](https://github.com/bitwaters/FlowGuard/blob/main/docs/GUIDE.md)

适用于 **macOS 15 及以上**，Apple 芯片和 Intel 共用一个安装包。只看流量无需安装 LuLu。

## 从 2.4.0 升级有哪些变化

- **自由联网** 是推荐模式。默认允许新连接，找到耗流量的应用后再单独限制。严格白名单单独保存，适合只允许指定应用联网的场景。
- **联网助手** 帮助严格白名单用户排查受阻的连接。例如 Git 推送失败时，可以查看可能被拦截的传输组件、调用来源和影响范围，确认后再决定是否放行。
- **异常诊断** 识别高频联网重试、CPU 持续偏高和进程反复重启。应用退出后仍可查看近期记录，方便追查原因。
- **进程管理** 支持请求正常退出，也可以选择「禁止联网并结束进程」。组合操作会先核对限制，再请求目标进程退出。
- **三种模式共用一套布局**。在应用行内展开查看子进程，从窗口标题旁或菜单栏切换模式。底栏区分待提交和已同步的规则。

## 安装与首次打开

1. 下载上方 DMG。升级前先备份现有规则、记下当前 LuLu 配置并退出旧版。不要同时运行两个版本。
2. 在终端按下方说明核对 SHA-256。双击 DMG，将 **FlowGuard 2.8.0** 拖到 **Applications（应用程序）**，复制完成后推出磁盘映像，从「应用程序」打开。
3. 应用使用 **Ad Hoc 签名，未经 Apple 公证**。遇到无法验证开发者的提示，请先核实来源和校验值。仅在确认信任后，按 [Apple 的说明](https://support.apple.com/zh-cn/102445) 前往「系统设置 → 隐私与安全性」，找到该应用的「仍要打开」。遇到文件损坏、恶意软件警告或校验失败时，请停止安装。
4. 只看用量，选「轻量监控 → 开始监控」。需要限制联网，请先安装 [LuLu 4.6.0](https://objective-see.org/products/lulu.html)，按系统提示启用扩展和网络过滤。
5. 在 FlowGuard 选「自由联网 → 查看配置步骤 → 继续配置」。勾选要继续禁止的项目，按提示在「系统设置 → 隐私与安全性 → 辅助功能」授权新版，再点「确认开启」。该权限可控制应用界面，FlowGuard 用它操作 LuLu 和导入窗口。升级后如果提示未授权，请核对所添加的应用版本。

## 核对下载文件

保存在默认「下载」目录时，在终端运行以下命令。

```bash
shasum -a 256 "$HOME/Downloads/FlowGuard-2.8.0-universal.dmg"
```

输出开头应与以下 DMG 的 SHA-256 一致。其他文件见 [校验清单](https://github.com/bitwaters/FlowGuard/releases/download/v2.8.0/SHA256SUMS)。

```text
64989dd9ba8db54bef1a5dac3ea9d957148d1dd7e23877384862e2768e2c948d
```

## 使用提醒

- 开关打开表示允许，关闭表示限制新连接。已有下载可能继续传输。操作「禁止联网并结束进程」前先保存工作，保持 FlowGuard 在前台直至确认完成。若提示未提交，请核对规则状态和进程后再重试。
- 自动同步可能短暂显示 LuLu 窗口，并使用临时桌面链接。切到轻量监控或退出 FlowGuard 时，LuLu 仍会执行当前配置。需要撤销保护时，请切回原配置。
- 严格白名单会限制未放行应用的新连接。依赖远程控制的用户请先核对必要应用及助手，确保可以在本机恢复原配置。

[查看本次构建](https://github.com/bitwaters/FlowGuard/actions/runs/51281810353) · [安全与隐私](https://github.com/bitwaters/FlowGuard/blob/v2.8.0/SECURITY.md) · [完整变更](https://github.com/bitwaters/FlowGuard/compare/v2.4.0...v2.8.0)
