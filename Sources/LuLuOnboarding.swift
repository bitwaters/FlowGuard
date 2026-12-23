import SwiftUI
import ApplicationServices

// These observations are prerequisites, never a receipt for a policy change.
enum LuLuReadiness:Equatable {
    case checking, absent, occupied, incompatible, stopped, unknown, pendingRemoval, extensionNeeded, initializing, disabled, available

    static func derive(present:Bool, valid:Bool, running:Bool, state:Firewall,
                       provider:Bool, preferences:Bool, disabled:Bool) -> Self {
        if state.pendingRemoval { return .pendingRemoval }
        if !present { return state.enabled ? .occupied : .absent }
        if !valid || state.version != LuLuRelease.version { return .incompatible }
        if !running { return .stopped }
        if state.extensionUnknown { return .unknown }
        if !state.enabled { return .extensionNeeded }
        if disabled { return .disabled }
        guard provider, preferences, !state.profile.isEmpty else { return .initializing }
        return .available
    }
    static func providerActive(_ list:String) -> Bool {
        list.split(separator:"\n").contains { line in
            let path = line.trimmingCharacters(in:.whitespaces)
            return path.hasPrefix("/Library/SystemExtensions/") &&
                path.hasSuffix("/com.objective-see.lulu.extension.systemextension/Contents/MacOS/com.objective-see.lulu.extension")
        }
    }
    static func scan() -> Self {
        let present = !LuLuInstaller.absent(Firewall.app)
        let state = Firewall.inspect(nil)
        let running = (try? LuLuTarget.running()) != nil
        let valid = present && (running || (try? LuLuInstaller.validate(Firewall.app,assess:false)) != nil)
        var provider = false, preferences = false, disabled = false
        if valid && running && state.enabled {
            provider = providerActive((try? NetReader.run("/bin/ps",["-axo","comm="])) ?? "")
            if let prefs = try? NSDictionary(contentsOf:ProfileCheck.root.appendingPathComponent("preferences.plist"),error:()),
               let current = try? ProfileCheck.current(), current == state.profile,
               let active = try? SavedProfile.read(current) {
                preferences = true
                disabled = (prefs["disabled"] as? NSNumber)?.boolValue == true ||
                    (active.options["disabled"] as? NSNumber)?.boolValue == true
            }
        }
        return derive(present:present,valid:valid,running:running,state:state,provider:provider,
                      preferences:preferences,disabled:disabled)
    }
    var installed:Bool {
        switch self {
        case .checking,.absent,.occupied,.incompatible,.pendingRemoval: return false
        default:return true
        }
    }
    var detail:String {
        switch self {
        case .checking: return "正在检查本机安装状态…"
        case .absent: return "从 Objective-See 官方仓库下载约 6.7 MB，验签后安装并打开。"
        case .occupied: return "发现旧扩展仍在运行。请先核对网络扩展，必要时重启 Mac。"
        case .incompatible: return "现有 LuLu 版本或签名不匹配。已保留原件，请核对官方版本。"
        case .stopped: return "安装已完成。打开 LuLu 继续设置。"
        case .unknown: return "暂时无法核实网络扩展，正在自动重试。"
        case .pendingRemoval: return "旧扩展等待移除。请保存工作并重启 Mac，再继续安装。"
        case .extensionNeeded: return "在 LuLu 点「下一步」，启用网络扩展并允许过滤网络内容。"
        case .initializing: return "请在 LuLu 允许过滤网络内容并完成向导，正在等待过滤服务和配置。"
        case .disabled: return "请在 LuLu 菜单栏中启用防火墙。"
        case .available: return "网络扩展已启用，过滤服务正在运行，已读到配置。"
        }
    }
}

@MainActor extension Model {
    var readyForSetup:Bool { installPhase == nil && prerequisites == .available && authorized }
    var needsLuLuGuide:Bool {
        managing && offline && !freeActive && !readOnlyProfile &&
            (firewall.version != LuLuRelease.version || !firewall.enabled || firewall.profile.isEmpty || !authorized || activeProfile == nil)
    }
    func observeLuLu() async {
        guard startServices else { return }
        let token = UUID()
        setupObserver = token
        while !Task.isCancelled && token == setupObserver {
            if installPhase == nil && !syncing && !freeBusy {
                let next = await Task.detached(priority:.utility) { LuLuReadiness.scan() }.value
                guard !Task.isCancelled, token == setupObserver else { return }
                if installPhase == nil {
                    let changed = prerequisites != next
                    if changed {
                        prerequisites = next
                        if next == .available { installIssue = ""; offerPinnedVersion = false }
                    }
                    let granted = client.trusted()
                    if authorized != granted { authorized = granted }
                    if managing && (changed || (next == .available && activeProfile == nil)) { inspect() }
                }
            }
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
        }
    }
    func installOrLaunchLuLu(download:Bool) {
        guard installTask == nil, !blocksQuit, startServices,
              (!download || prerequisites == .absent) else { return }
        installIssue = ""
        let pinned = offerPinnedVersion
        offerPinnedVersion = false
        installPhase = download ? .checkingRelease : .opening
        installTask = Task { [weak self] in
            guard let self else { return }
            defer {
                installPhase = nil
                installTask = nil
                if managing { inspect() }
            }
            do {
                if download {
                    if !pinned {
                        do {
                            guard try await LuLuInstaller.confirmLatest() else {
                                offerPinnedVersion = true
                                installIssue = "官网版本已变化。当前仅支持已核验的 LuLu " + LuLuRelease.version + "。"
                                return
                            }
                        } catch is URLError {
                            if !Task.isCancelled {
                                offerPinnedVersion = true
                                installIssue = "暂时无法查询最新版。可以直接下载已核验的兼容版本。"
                            }
                            return
                        }
                    }
                    try Task.checkCancellation()
                    installPhase = .downloading(0)
                    try await LuLuInstaller.install { [weak self] value in
                        await self?.receiveInstallPhase(value)
                    }
                }
                try Task.checkCancellation()
                installPhase = .opening
                try await Task.detached(priority:.userInitiated) {
                    try LuLuInstaller.validate(Firewall.app,assess:true)
                }.value
                try Task.checkCancellation()
                let running = NSRunningApplication.runningApplications(withBundleIdentifier:"com.objective-see.lulu.app")
                if !running.isEmpty {
                    let target = try LuLuTarget.running()
                    target.activate(options:[.activateAllWindows])
                } else {
                    _ = try await NSWorkspace.shared.openApplication(at:Firewall.app,configuration:.init())
                }
                prerequisites = .checking
            } catch {
                if !Task.isCancelled { installIssue = error.localizedDescription }
            }
        }
    }
    private func receiveInstallPhase(_ next:InstallPhase) { installPhase = next }

    func askForSetupAccess() {
        guard startServices, prerequisites == .available else { return }
        authorized = client.trusted()
        guard !authorized else { return }
        requestedSetupAccess = true
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
        openPermissionSettings()
    }
    func openExtensionSettings() {
        if let url = URL(string:"x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct LuLuChecklist:View {
    @ObservedObject var m:Model
    var state:LuLuReadiness { m.prerequisites }
    var busy:Bool { m.installPhase != nil }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            line(1,"安装 LuLu " + LuLuRelease.version,m.installPhase?.label ?? (state.installed ? "已安装到「应用程序」" : state.detail),state.installed,!state.installed) {
                if case .downloading(let percent) = m.installPhase {
                    Button("取消下载"){m.installTask?.cancel()}.help("停止下载，不安装 LuLu")
                    ProgressView(value:Double(percent),total:100).frame(width:70)
                } else if busy || state == .checking {
                    ProgressView().controlSize(.small)
                } else if state == .absent {
                    Button(m.offerPinnedVersion ? "安装 "+LuLuRelease.version : m.installIssue.isEmpty ? "下载并安装 LuLu" : "重新下载安装") {
                        m.installOrLaunchLuLu(download:true)
                    }.buttonStyle(PrimaryButtonStyle()).disabled(m.blocksQuit)
                } else if state == .incompatible {
                    Link("前往官网",destination:LuLuRelease.site)
                }
            }
            if !m.installIssue.isEmpty && !busy {
                Text(m.installIssue).hint(danger).lineLimit(3).help(m.installIssue)
                Link("查看官网安装说明",destination:LuLuRelease.site)
            }
            Divider()
            line(2,"启用网络过滤", state.installed ? state.detail : "安装后，按 macOS 提示启用 LuLu 网络扩展和过滤。",state == .available,state.installed && state != .available) {
                switch state {
                case .stopped,.disabled,.initializing:
                    Button(state == .stopped ? "打开 LuLu" : "返回 LuLu"){m.installOrLaunchLuLu(download:false)}.disabled(busy)
                case .extensionNeeded,.unknown,.occupied:
                    Button("登录项与扩展"){m.openExtensionSettings()}
                default: EmptyView()
                }
            }
            Divider()
            line(3,"允许辅助功能", m.authorized ? "已授权 FlowGuard 操作 LuLu 和导入窗口。" :
                    "此权限可控制应用界面。仅为 FlowGuard 2.8.1 开启，用于同步 LuLu 规则。",m.authorized,state == .available && !m.authorized) {
                if state == .available && !m.authorized {
                    VStack(spacing:6) {
                        Button("前往授权"){m.askForSetupAccess()}.buttonStyle(PrimaryButtonStyle())
                        if m.requestedSetupAccess {
                            Button("在访达中显示"){ NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }.buttonStyle(.link)
                        }
                    }
                }
            }
        }.task { await m.observeLuLu() }
    }
    func line<A:View>(_ number:Int,_ title:String,_ detail:String,_ done:Bool,_ active:Bool,@ViewBuilder action:()->A) -> some View {
        HStack(alignment:.center,spacing:12) {
            Image(systemName:done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.system(size:19,weight:.medium)).foregroundStyle(done ? teal : active ? blue : secondaryInk)
                .accessibilityLabel(done ? "已完成" : active ? "当前步骤" : "待完成")
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.system(size:13,weight:.semibold))
                Text(detail).hint().fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
            action().fixedSize()
        }
    }
}

struct SetupCard:View {
    @ObservedObject var m:Model
    let free:Bool
    var body:some View {
        SettingBlock(name:"联网保护准备") {
            LuLuChecklist(m:m)
            Divider()
            HStack {
                Text(m.readyForSetup ? "已就绪，确认前不会切换配置。" : "完成上面的步骤后会自动更新。").hint()
                Spacer()
                Button(free ? "核对自由联网" : "选择放行应用") {
                    if free { m.offerFree() } else { m.switchTo(.library) }
                }.buttonStyle(PrimaryButtonStyle()).disabled(!m.readyForSetup || m.activeProfile == nil || m.blocksQuit)
            }
        }
    }
}
