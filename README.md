<p align="center">
  <img src="docs/icon.png" width="88" alt="">
</p>

<h1 align="center">FlowGuard · 流量卫士</h1>

<p align="center">
  找出 Mac 上最耗流量的应用。连手机热点时，用白名单控制哪些应用可以联网。<br>
  <sub>macOS 15 及以上 · Apple 芯片与 Intel 通用 · 中文界面</sub>
</p>

<p align="center">
  <a href="https://github.com/bitwaters/FlowGuard/releases/download/v2.4.0/FlowGuard-2.4.0-universal.dmg"><img src="docs/download.png" width="238" alt="下载 FlowGuard v2.4.0 通用安装包（DMG）"></a>
</p>

<p align="center">
  <a href="https://github.com/bitwaters/FlowGuard/releases/tag/v2.4.0">v2.4.0 版本说明</a> ·
  <a href="https://github.com/bitwaters/FlowGuard/releases/download/v2.4.0/FlowGuard-2.4.0-universal.zip">备用 ZIP</a> ·
  <a href="#安装与首次打开">安装教程</a> ·
  <a href="#按应用限制联网">白名单设置</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/live-dark.png">
    <img src="docs/live.png" width="960" alt="联网监控按下载速度排序，屏保与墙纸下载正在消耗流量，右侧显示每个应用的联网权限">
  </picture>
  <br>
  <sub>联网管理模式 · 截图使用演示数据。只想查看流量？选择「轻量监控」，无需安装 LuLu。</sub>
</p>

## 我可以用它做什么？

| 你想知道 | 在 FlowGuard 里这样做 |
| --- | --- |
| 热点流量怎么突然用得这么快？ | 在「联网监控」选「正在传输」，按下载速度排序。点应用名展开，查看具体进程。 |
| 哪个应用这周用得最多？ | 在「流量统计」选「近 7 天」，查看每日用量和应用占比。 |
| 怎么保留浏览器联网，限制后台应用？ | 在「应用管理」选择浏览器及必要组件，配合 LuLu 开启白名单保护。 |
| 回到家里的 Wi-Fi 怎么办？ | 从窗口顶部或菜单栏盾牌选择日常配置，在主窗口确认切换。 |

## 安装与首次打开

1. **[下载 DMG 安装包](https://github.com/bitwaters/FlowGuard/releases/download/v2.4.0/FlowGuard-2.4.0-universal.dmg)**，按下方说明核对文件。两种 Mac 芯片共用一个安装包，无需 Xcode。
2. 双击 DMG，把 **FlowGuard 2.4** 拖到旁边的 **Applications（应用程序）** 文件夹。复制完成后推出磁盘映像。
3. 从「应用程序」打开 FlowGuard。推荐先选 **轻量监控 → 开始监控**，无需辅助功能权限，也不会更改防火墙规则。

> [!IMPORTANT]
> 本版采用 Ad Hoc 签名，未经 Apple 公证。如果 macOS 提示无法验证开发者，请先核对下载来源和校验值。只有在确认信任该版本后，才按 [Apple 的安全说明](https://support.apple.com/zh-cn/102445)，在尝试打开后前往「系统设置 → 隐私与安全性」，找到 FlowGuard 并点「仍要打开」。
>
> 若校验失败、文件损坏或系统提示存在恶意软件，请停止安装。请保留系统安全检查。

<details>
<summary>怎么核对下载的 DMG？</summary>

文件保存在默认的「下载」文件夹时，打开「终端」，复制以下命令并按回车。

```bash
shasum -a 256 "$HOME/Downloads/FlowGuard-2.4.0-universal.dmg"
```

输出开头的 64 个字符应与下面的 SHA-256 完全一致。

```text
6789fdc6ee9bb4ed7293da49cd65dc9bae60f3950ad14eeabce0897be8d792c5
```

使用 ZIP 时，请对照[同版本校验清单](https://github.com/bitwaters/FlowGuard/releases/download/v2.4.0/SHA256SUMS)中对应的文件名。校验值只能核对文件内容，无法证明发布者身份。

</details>

### 先找出耗流量的应用

<p align="center">
  <img src="docs/welcome.png" width="500" alt="首次启动时默认选中轻量监控，点击右下角的开始监控">
</p>

打开「联网监控」后等几秒。点「下载」或「上传」列标题排序，再点一次可以反向排序。看到陌生的后台服务时，先展开查看用途。关闭主窗口后，还能从菜单栏查看网速。

![流量统计页面，近七天的流量趋势和各应用用量占比](docs/weekly.png)

流量记录保存在本机。统计只覆盖 FlowGuard 运行期间这台 Mac 上观测到的流量，可能包含局域网通信。其他热点设备的用量不会计入，结果与运营商账单可能不同。

## 按应用限制联网

仅查看流量可以跳过这一节。开启保护后，除系统例外、DNS 和已放行的程序外，其他程序默认无法建立新连接。**远程操作时，请先选好远程工具及其助手，确保能在本机恢复配置。**

1. **准备 LuLu。** 安装 [LuLu 4.6.0](https://objective-see.org/products/lulu.html)，按 macOS 提示启用网络扩展并允许过滤网络内容。已有 LuLu 配置时，先备份规则并记下当前配置名称。
2. **进入联网管理。** 在首次启动向导或「设置 → 通用 → 切换模式」中，选「联网管理 → 查看配置步骤 → 进入应用管理」。
3. **选择要放行的应用。** 点「开启保护」，在「建议放行」中选浏览器、聊天工具等必需应用。点右侧程序数量核对助手。使用 Safari 时，按提示勾选共享的 WebKit 网页网络服务。其他应用也可能通过它联网。
4. **确认开启。** 在「系统设置 → 隐私与安全性 → 辅助功能」中添加并开启 FlowGuard 2.4。核对清单后点「确认开启」，等底栏显示 **已同步**。FlowGuard 会自动创建或切换到专用配置并导入规则，无需手选文件。

<p align="center">
  <img src="docs/protect.png" width="610" alt="开启白名单保护时可勾选应用、查看助手数量，并按提示选择 Safari 所需的共享服务">
</p>

自动同步是实验功能，LuLu 窗口可能短暂出现。辅助功能权限可以控制应用界面，FlowGuard 用它操作 LuLu 及文件窗口。若系统询问桌面访问，这是为了创建临时导入链接。开启桌面云同步时，链接名称和路径可能同步到云端。也可以选择[手动导入](docs/GUIDE.md#手动导入规则)。

### 日常使用与恢复

- **打开开关表示放行。** 在「应用管理」里调整，等底栏显示「已同步」。关闭并同步后，未被其他规则放行的程序将无法建立新连接。已有连接可能继续传输。可在「联网监控 → 仍有流量」查看，先保存工作，再决定是否结束进程。
- **新装的应用**可在「应用管理 → 最近添加」查找。自动发现不会自动放行。应用打不开网页时，重试一次后点「联网诊断」检查被拦截的组件。
- **临时切换配置**时，点窗口顶部的配置名称或菜单栏盾牌，选好目标并在主窗口确认。切回专用配置后，FlowGuard 会重新核对规则。

> [!TIP]
> **需要马上恢复联网？** 在「设置 → 联网保护」点「恢复原配置」，同时关闭自动同步。如果 FlowGuard 无法操作，请在 LuLu「配置文件 → 切换」中选回原配置。仅退出 FlowGuard 或切到轻量监控，LuLu 仍会执行当前规则。

## 更多帮助

[升级与同步设置](docs/GUIDE.md) · [故障排查](docs/GUIDE.md#故障排查) · [权限与隐私](SECURITY.md) · [从源码构建](docs/GUIDE.md#从源码构建) · [反馈问题](https://github.com/bitwaters/FlowGuard/issues)

FlowGuard 按 [GPL-3.0-only](LICENSE) 开源。LuLu 由 Objective-See 独立提供，需单独安装。仓库不含 LuLu 程序、扩展或解析器源码。
