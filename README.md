<p align="center">
  <img src="docs/icon.png" width="88" alt="">
</p>

<h1 align="center">FlowGuard · 流量卫士</h1>

<p align="center">
  找出 Mac 上最耗流量的应用和后台服务。连手机热点时，按需限制它们的新连接。<br>
  <sub>macOS 15 及以上 · Apple 芯片与 Intel · 中文界面</sub>
</p>

<p align="center">
  <a href="https://github.com/bitwaters/FlowGuard/releases/download/v2.8.1/FlowGuard-2.8.1-universal.dmg"><img src="docs/download.png" width="238" alt="下载 FlowGuard v2.8.1 通用安装包（DMG）"></a><br>
  <strong>v2.8.1 正式版</strong> · <a href="docs/GUIDE.md">中文安装教程</a> · <a href="https://github.com/bitwaters/FlowGuard/releases/tag/v2.8.1">版本说明</a> · <a href="https://github.com/bitwaters/FlowGuard/releases/download/v2.8.1/FlowGuard-2.8.1-universal.zip">备用 ZIP</a> · <a href="https://github.com/bitwaters/FlowGuard/releases/download/v2.8.1/SHA256SUMS">校验清单</a>
</p>

> [!IMPORTANT]
> **首次打开提示「Apple 无法验证」？点「完成」，不要点「移到废纸篓」。**
>
> 请先确认安装包来自本项目的 GitHub Releases，且 SHA-256 与同版校验清单一致。确认信任后，进入 **系统设置 → 隐私与安全性**，向下滚动到 **安全性**，找到 FlowGuard 旁的 **「仍要打开」**，按提示验证身份并点「打开」。
>
> FlowGuard 使用 Ad Hoc 签名，未经 Apple 公证。如果提示文件损坏、将损坏电脑、含恶意软件，或校验不符，请停止安装。[Apple 官方说明](https://support.apple.com/zh-cn/102445)

<p align="center">
  <img src="docs/live.png" width="960" alt="自由联网模式按下载速度排序，屏保与墙纸下载已禁止新连接，原下载仍在传输">
  <br>
  <sub>联网监控 · 2.8.0 模拟数据</sub>
</p>

## 安装 FlowGuard

1. 下载[通用 DMG](https://github.com/bitwaters/FlowGuard/releases/download/v2.8.1/FlowGuard-2.8.1-universal.dmg)，按[中文教程](docs/GUIDE.md)核对同一版本的 `SHA256SUMS`。升级前先备份规则，等同步完成后按 ⌘Q 退出旧版。
2. 双击 DMG，把 FlowGuard 拖到 **Applications（应用程序）**。推出安装盘，从「应用程序」打开。遇到「无法验证」时按上方提示操作。
3. **只想看流量**，选「轻量监控 → 开始监控」，无需 LuLu 或辅助功能。**想限制应用联网**，按下方步骤开启自由联网。

<details>
<summary>核对 v2.8.1 通用 DMG 的 SHA-256</summary>

在「终端」运行以下命令。

```bash
shasum -a 256 "$HOME/Downloads/FlowGuard-2.8.1-universal.dmg"
```

结果应为 `2b2527826f8bcecdd7acb4120b5d66cd334ce2606a70dc591d0cda952e2bcf80`。若不一致，请停止安装。

</details>

## 一键安装 LuLu

在欢迎页选 **自由联网 → 下一步**。如果已进入轻量监控，从「设置 → 通用 → 切换模式…」进入。已在配置联网保护的用户可回到「设置 → 联网保护」继续。

<p align="center">
  <img src="docs/installer.png" width="552" alt="FlowGuard 的准备联网保护页面，第一行右侧是下载并安装 LuLu 按钮，后两行分别检查网络过滤和辅助功能">
</p>

1. 点 **「下载并安装 LuLu」**。FlowGuard 从 [Objective-See 官方仓库](https://github.com/objective-see/LuLu/releases/tag/v4.6.0)下载并验证 LuLu 4.6.0，安装后自动打开。已有安装不会被覆盖。
2. 在 LuLu 点「下一步」，按 macOS 提示启用 **LuLu 网络扩展**，允许过滤网络内容，完成 LuLu 向导。
3. 回到 FlowGuard，点 **「前往授权」**，在「隐私与安全性 → 辅助功能」开启 **FlowGuard 2.8.1**。这项权限用于操作 LuLu 和导入窗口。三行状态会自动更新，无需手动刷新。
4. 点 **「核对自由联网」**，检查要保留的限制，再点 **「确认开启」**。到「应用管理」关闭一个不需要联网的应用，等底栏显示「已同步」。开关打开表示允许联网，关闭表示限制新连接。

[查看详细步骤、升级授权与常见问题](docs/GUIDE.md)

## 选择适合你的模式

| 你想做什么 | 选择哪种模式 | 如何操作 |
| --- | --- | --- |
| 先找出谁用掉了流量 | **轻量监控** | 按下载速度或今日用量排序，点行首箭头查看具体进程 |
| 只关掉几个耗流量的后台应用 | **自由联网（推荐）** | 默认允许联网，关闭不需要的应用开关，等底栏显示「已同步」 |
| 仅允许指定应用联网 | **严格白名单（进阶）** | 先核对远程工具、网页服务和必要组件，再确认启用 |

切回轻量监控只会暂停写入，LuLu 仍会执行现有规则。自动切换和同步时可能短暂显示 LuLu 窗口。

## 如何找出耗流量的程序

1. 在「联网监控」按下载速度排序，展开正在传输的项目，确认是哪个应用或后台服务在联网。
2. 在「应用管理」核对主程序及其助手，确认作用范围后再关闭开关。已建立的连接可能继续传输。
3. 如果下载还在继续，先保存工作，再从行尾「…」选择结束进程。使用「禁止联网并结束进程」时，请保持 FlowGuard 在前台直至完成。若提示未提交，先检查同步状态和进程是否仍在运行。
4. 如果服务反复重启或 CPU 占用升高，在「异常诊断」查看原因和建议。例如屏保下载频繁重试时，可改用本地静态墙纸与屏保。

<details>
<summary>查看异常诊断示例</summary>

![异常诊断显示屏保下载服务的联网重试、CPU 占用和重启次数，使用模拟数据](docs/diagnostics.png)

</details>

## 从源码构建

在已安装 Swift 编译器和命令行开发工具的 Mac 上，进入项目根目录运行以下命令。

```bash
./build.sh test
./build.sh package
```

安装包、源码和校验清单生成在 `dist/` 目录。本地编译的版本请使用本地同时生成的校验清单。

[安装和使用教程](docs/GUIDE.md) · [版本说明](RELEASE.md) · [安全与隐私](SECURITY.md) · [界面规范](docs/UI-REFERENCE.md) · [验收清单](docs/ACCEPTANCE.md)
