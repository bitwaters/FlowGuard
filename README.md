<p align="center">
  <img src="docs/icon.png" width="88" alt="">
</p>

<h1 align="center">FlowGuard · 流量卫士</h1>

<p align="center">
  找出 Mac 上最耗流量的应用和后台服务。连手机热点时，按需限制它们的新连接。<br>
  <sub>macOS 15 及以上 · Apple 芯片与 Intel · 中文界面</sub>
</p>

<p align="center">
  <a href="https://github.com/bitwaters/FlowGuard/releases/download/v2.4.0/FlowGuard-2.4.0-universal.dmg"><img src="docs/download.png" width="238" alt="下载已发布的 FlowGuard v2.4.0 通用安装包（DMG）"></a><br>
  <strong>已发布安装包 v2.4.0</strong> · <a href="https://github.com/bitwaters/FlowGuard/releases/latest">查看最新发布</a> · <a href="https://github.com/bitwaters/FlowGuard/releases/download/v2.4.0/SHA256SUMS">校验清单</a> · <a href="https://github.com/bitwaters/FlowGuard/blob/583322dfa235e4222fc1662295d2080da3383e1d/README.md#安装与首次打开">2.4 安装教程</a>
</p>

> **当前源码为 2.8.0。** 以下截图和教程对应 2.8.0，包含自由联网和异常诊断。上方 2.4.0 安装包尚无这些功能。体验新版请[从源码构建](#从源码构建)。

<p align="center">
  <img src="docs/live.png" width="960" alt="自由联网模式按下载速度排序，屏保与墙纸下载已禁止新连接，原下载仍在传输">
  <br>
  <sub>联网监控 · 2.8.0 模拟数据</sub>
</p>

## 选择适合你的模式

| 你想做什么 | 选择哪种模式 | 如何操作 |
| --- | --- | --- |
| 先找出谁用掉了流量 | **轻量监控** | 按下载速度或今日用量排序，点行首箭头查看具体进程 |
| 只关掉几个耗流量的后台应用 | **自由联网（推荐）** | 默认允许联网，关闭不需要的应用开关，等底栏显示「已同步」 |
| 仅允许指定应用联网 | **严格白名单（进阶）** | 先核对远程工具、网页服务和必要组件，再确认启用 |

轻量监控无需 LuLu。切回轻量监控只会暂停写入，LuLu 仍会执行现有规则。管理联网需要另装 [LuLu](https://objective-see.org/products/lulu.html) 4.6.0 并启用网络过滤。自动切换和同步需要 macOS 辅助功能权限，操作时可能短暂显示 LuLu 窗口。

## 第一次使用

1. 在「联网监控」按下载速度排序，展开正在传输的项目，确认是哪个应用或后台服务在联网。
2. 从标题旁的模式按钮或菜单栏选择「自由联网」，按向导核对专用配置。在「应用管理」关闭目标开关。开关打开表示允许联网，关闭表示限制新连接。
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

打开 `dist/FlowGuard-2.8.0-universal.dmg`，退出旧版，将 FlowGuard 2.8.0 拖入「应用程序」。已有用户请先备份规则，更新后核对辅助功能授权和同步状态。

本项目采用 Ad Hoc 签名，未经 Apple 公证。只运行来自可信来源的构建。下载已发布的安装包时，请对照相应版本的 SHA-256 校验清单。遇到安全提示时，请参阅 [Apple 的说明](https://support.apple.com/zh-cn/102445)，保留系统安全检查。

[2.8 安装和使用教程](docs/GUIDE.md) · [版本说明](RELEASE.md) · [安全与隐私](SECURITY.md) · [界面规范](docs/UI-REFERENCE.md) · [验收清单](docs/ACCEPTANCE.md)
