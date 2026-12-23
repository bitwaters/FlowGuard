import SwiftUI
import AppKit
import ServiceManagement

@MainActor enum Theme {
    static func apply(_ mode:String) {
        NSApp.appearance = mode == "light" ? NSAppearance(named:.aqua) : mode == "dark" ? NSAppearance(named:.darkAqua) : nil
    }
}

struct SettingBlock<Content:View>:View {
    let name:String
    @ViewBuilder var content:()->Content
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(name).font(.system(size:13,weight:.semibold)).padding(.leading,3)
            VStack(alignment:.leading,spacing:10) { content() }
                .padding(.horizontal,15).padding(.vertical,12).frame(maxWidth:.infinity,alignment:.leading).panel()
        }
    }
}

struct Setup:View {
    @ObservedObject var m:Model
    @AppStorage("FlowGuardTheme") private var theme = "auto"
    @AppStorage("FlowGuardShowSpeed") private var speeds = true
    @State private var resetting = false
    @State private var launch = SMAppService.mainApp.status
    @State private var restore:LocalCopy?
    @State private var discard = false
    @State private var hasBackup = false
    @State private var askServices = false
    @State private var accessExpanded = false

    var body:some View {
        VStack(spacing:0) {
            if m.validState {
                Picker("设置页面",selection:$m.preferencesPage) {
                    ForEach(PreferencesPage.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width:408).padding(.vertical,18)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    if !m.validState { recovery }
                    else {
                        switch m.preferencesPage {
                        case .general: general; HealthPreferences(m:m); storage; modeCard
                        case .protection:
                            if m.freeActive || m.freePreparing { FreeSettings(m:m) }
                            else if !m.managing {
                                PrefHeader(icon:m.modeIcon,color:m.modeColor,heading:m.activeLabel,detail:m.activeSummary) {
                                    Button("查看异常"){m.switchTo(.blocks)}
                                }
                                SettingBlock(name:"监控范围") { Text("本机流量、CPU 和进程活动。无需 LuLu 或辅助功能。").hint() }
                            } else if m.readOnlyProfile {
                                PrefHeader(icon:m.modeIcon,color:m.modeColor,heading:m.activeLabel,detail:m.activeSummary) {
                                    Button("查看配置"){m.settings(.profiles)}
                                }
                            } else {
                                if m.offline && !m.freeActive {
                                    SetupCard(m:m,free:false)
                                    if m.readyForSetup { protection }
                                } else { protection }
                                if m.strictActive {
                                    SettingBlock(name:"联网助手") {
                                        DisclosureGroup("拦截提醒",isExpanded:fold("alerts")) { ReminderPage(m:m) }
                                        Divider()
                                        DisclosureGroup("功能与服务",isExpanded:fold("services")) { ServicePage(m:m) }
                                    }
                                }
                            }
                            modeCard
                        case .profiles:
                            if m.managing {
                                ProfilePage(m:m)
                                if m.freeView { FreeBackupPanel(m:m) }
                                if m.strictActive { ruleFiles }
                            } else {
                                PrefHeader(icon:"square.3.layers.3d",color:blue,heading:"配置管理",detail:"轻量监控只显示本机保存的规则。回到管理模式后可核对和切换配置。") {
                                    Button("选择模式…"){m.wizard=true}
                                }
                                SettingBlock(name:"本机记录") {
                                    if m.monitorCopies.isEmpty {
                                        Text("还没有核对过的配置。进入联网管理后可建立专用规则。").hint()
                                    }
                                    ForEach(m.monitorCopies) { copy in
                                        HStack(spacing:10) {
                                            let free = copy.name.hasPrefix("自由联网")
                                            Tile(icon:free ? "network":"lock.shield",color:free ? blue:teal,size:34)
                                            VStack(alignment:.leading,spacing:3) {
                                                Text(copy.name).fontWeight(.medium)
                                                Text(free ? "已禁止 \(m.freeCount) 项 · 共 \(copy.count) 条规则" : "共 \(copy.count) 条规则").hint()
                                            }
                                            Spacer()
                                            Button("查看规则") { m.viewingRules=copy }.buttonStyle(.link)
                                                .accessibilityLabel("查看"+copy.name+"的规则")
                                        }
                                        Divider()
                                    }
                                    Text("快照仅供查看，不包含待同步的更改。未读取当前防火墙状态。").hint()
                                }
                            }
                        case .help: version; HelpContent().panel(); advanced
                        }
                    }
                }.frame(maxWidth:682).padding(.horizontal,22).padding(.top,10).padding(.bottom,24).frame(maxWidth:.infinity)
            }.id(m.preferencesPage)
        }.background(cloud)
        .onAppear { hasBackup = FileManager.default.fileExists(atPath:m.copyURL.path) }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            launch = SMAppService.mainApp.status
            if m.managing { m.inspect() }
        }
        .confirmationDialog("恢复已备份的白名单？",isPresented:Binding(get:{restore != nil},set:{if !$0 { restore = nil }}),titleVisibility:.visible,presenting:restore) { copy in
            Button("恢复为草稿") { m.loadCopy(copy) }
            Button("取消",role:.cancel) {}
        } message:{ copy in
            Text("备份于 " + copy.time.formatted() + "，共 \(copy.revision.selection.apps.count) 个程序。替换当前选择和同步方式，保留现有锁定项。核对并应用后才会修改规则。")
        }
        .confirmationDialog("撤销尚未应用的更改？",isPresented:$discard,titleVisibility:.visible) {
            Button("撤销更改",role:.destructive) { m.revertSelection() }
            Button("取消",role:.cancel) {}
        } message:{ Text("回到上次核对通过的白名单。不会改动 LuLu。") }
    }
    var version:some View {
        Text("FlowGuard  " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? BuildInfo.version) + "  ·  构建 " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? BuildInfo.build)).hint().frame(maxWidth:.infinity)
    }
    var recovery:some View {
        SettingBlock(name:"只读模式") {
            Text("本地设置无法核实，已暂停保存和同步。请先备份 State.json。修复后可重新读取，或备份并重置为轻量监控。")
                .fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("显示目录") { NSWorkspace.shared.open(m.base) }
                Button("备份原文件") {
                    do { _ = try m.backupUnreadableState() }
                    catch { m.error = error.localizedDescription }
                }
                Button("重新读取") { m.recoverState(reset:false) }
                Spacer()
                Button("备份并重置…",role:.destructive) { resetting = true }
            }
            .confirmationDialog("备份后重置本机设置？",isPresented:$resetting,titleVisibility:.visible) {
                Button("备份并重置",role:.destructive) { m.recoverState(reset:true) }
                Button("取消",role:.cancel) {}
            } message: { Text("原文件将另存到应用数据目录。统计和选择将清空，LuLu 原有规则保持不变。") }
        }
    }
    func fold(_ key:String) -> Binding<Bool> {
        Binding(get:{ m.expandedPreference == key },set:{ m.expandedPreference = $0 ? key : "" })
    }
    var modeCard:some View {
        SettingBlock(name:m.preferencesPage == .general ? "使用模式" : "其他模式") {
            if m.preferencesPage == .general {
                row(m.activeLabel,m.modeIcon,m.modeColor,m.activeSummary) {
                    Button("切换模式…"){m.wizard=true}.disabled(m.blocksQuit || m.pendingReview != nil)
                }
            } else {
                if m.managing { row("轻量监控","eye",.gray,"只统计流量，LuLu 继续按原规则运行。") { Button("切换…"){m.showMonitorChoice()} } }
                if !m.freeView { row("自由联网","network",.blue,"推荐 · 默认允许，只限制已禁止的程序。") { Button("切换…"){m.chooseStrategy(free:true)} } }
                if !m.strictActive { row("严格白名单","lock.shield",teal,"进阶 · 未放行的程序可能无法使用。") { Button("切换…"){m.chooseStrategy(free:false)} } }
            }
        }
    }
    var storage:some View {
        SettingBlock(name:"流量记录") {
            HStack {
                Text("本机保存最近 35 天的统计")
                Spacer()
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([m.url]) }
            }
            Text("包含 Wi-Fi、热点和局域网。代理或共享服务可能影响流量归属。").hint()
        }
    }
    var general:some View {
        SettingBlock(name:"外观与启动") {
            HStack {
                Text("外观")
                Spacer()
                Picker("外观",selection:$theme) {
                    Text("跟随系统").tag("auto"); Text("浅色").tag("light"); Text("深色").tag("dark")
                }.labelsHidden().pickerStyle(.segmented).fixedSize().onChange(of:theme) { _,new in Theme.apply(new) }
            }
            Divider()
            HStack {
                Text("菜单栏显示网速")
                Spacer()
                Toggle("显示网速",isOn:$speeds).labelsHidden().toggleStyle(FlowSwitch())
                    .onChange(of:speeds) { _,show in m.statusUpdate?(show ? m.menuSpeed : "") }
            }
            Divider()
            HStack {
                Text("登录时启动")
                Spacer()
                if launch == .requiresApproval {
                    Button("在系统设置中确认") { SMAppService.openSystemSettingsLoginItems() }
                }
                Toggle("登录时启动",isOn:Binding(get:{ launch == .enabled || launch == .requiresApproval },set:{ on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch { m.error = "无法更改登录项。请在系统设置中检查「登录项与扩展」。\n" + error.localizedDescription }
                    launch = SMAppService.mainApp.status
                })).labelsHidden().toggleStyle(FlowSwitch())
            }
        }
    }
    private func row<Content:View>(_ title:String,_ symbol:String,_ color:Color,_ subtitle:String = "",@ViewBuilder _ control:()->Content) -> some View {
        HStack(spacing:10) {
            Tile(icon:symbol,color:color)
            VStack(alignment:.leading,spacing:3) {
                Text(title)
                if !subtitle.isEmpty { Text(subtitle).hint().fixedSize(horizontal:false,vertical:true) }
            }
            Spacer(minLength:5)
            control()
        }.frame(minHeight:28)
    }
    var headline:String {
        if m.rulesConfirmed { return "白名单保护已开启" }
        if m.readOnlyProfile { return "正在使用「" + m.profileTitle(m.firewall.profile) + "」" }
        if !m.setupPhase.isEmpty { return m.setupPhase }
        return m.offline ? "准备开启白名单保护" : m.syncText
    }
    var synopsis:String {
        if m.rulesConfirmed { return "\(m.firewall.installed?.count ?? 0) 条规则生效中，未放行的应用无法新建连接。" }
        if m.readOnlyProfile { return "当前配置由 LuLu 管理，专用白名单同步已暂停。" }
        return m.offline ? "先选择允许联网的应用，再开启专用配置。" : m.syncDetail
    }
    @ViewBuilder var protection:some View {
        PrefHeader(icon:m.rulesConfirmed ? "checkmark.shield.fill" : m.readOnlyProfile ? "eye.fill" : "shield",color:m.rulesConfirmed ? Color(red:0.03,green:0.68,blue:0.55) : blue,heading:headline,detail:synopsis) {
            if let profile = m.activeProfile { Button("查看规则") { m.viewingRules = profile } }
        }
        if m.offline || (!m.automatic && m.canReturn && m.firewall.validationIssue != nil) {
            SettingBlock(name:"专用白名单") {
                HStack {
                    Text("已选 \(m.activeDraftCount) 组应用和服务")
                    Spacer()
                    if m.readOnlyProfile, let p = m.profiles.items.first(where:{$0.dedicated}) {
                        Button("切回专用配置") { m.requestProfile(p) }
                    } else {
                        Button(m.offline ? "开启保护" : "继续配置") { m.presentSetup() }.buttonStyle(PrimaryButtonStyle()).disabled(!m.canEdit || m.blocksQuit)
                    }
                }
                if !m.readOnlyProfile { DisclosureGroup("首次配置步骤") { SetupSteps().padding(.top,10) } }
            }
        }
        if !m.offline { syncBlock }
        if !m.readOnlyProfile { scope; runtime }
        if m.canReturn {
            HStack { Text("开启保护前 · " + (m.ledger.returnProfile ?? "")).hint(); Spacer()
                Button("恢复原配置…") { m.presentSetup(restore:true) }.disabled(!m.canEdit || m.blocksQuit)
            }
        }
    }
    var syncBlock:some View {
        VStack(alignment:.leading,spacing:9) {
            SettingBlock(name:"同步设置") {
                row("通过 LuLu 同步","arrow.triangle.2.circlepath",.blue) {
                    Toggle("通过 LuLu 同步",isOn:Binding(get:{m.automatic},set:{ if $0 { m.enableSync() } else { m.disableSync() } }))
                        .labelsHidden().toggleStyle(FlowSwitch()).disabled(m.syncing || !m.canEdit || (!m.automatic && m.enableIssue != nil))
                }
                if m.automatic {
                    Divider()
                    row("同步方式","bolt.fill",.orange) {
                        Picker("同步方式",selection:Binding(get:{m.syncMode},set:{m.selectSyncMode($0)})) {
                            ForEach(SyncMode.allCases,id:\.self) { mode in Text(mode.title).tag(mode) }
                        }.labelsHidden().pickerStyle(.segmented).frame(width:257).disabled(m.syncing || !m.canEdit)
                    }
                }
                Divider()
                row("同步状态","checkmark.circle.fill",m.canShowOK ? .green : .orange,m.syncText + (m.lastVerified.map { " · " + $0.formatted(date:.omitted,time:.standard) } ?? "")) {
                    if m.dirty && m.ledger.confirmedSelection != nil {
                        Button("撤销更改") { discard = true }.disabled(m.blocksQuit || !m.canEdit || m.ledger.pendingImport != nil)
                    }
                    if m.automatic && m.authorized && !m.canShowOK && !m.pausedForFocus {
                        Button(m.applyTitle) { m.queueSync(immediate:true) }.disabled(!m.canEdit || m.blocksQuit)
                    }
                    Button { m.refreshStatus() } label:{ Label(m.reviewing ? "核对中" : "重新核对",systemImage:"arrow.clockwise") }
                        .buttonStyle(.link).disabled(m.syncing || m.reviewing || m.waiting)
                }
            }
            Text(m.automatic ? m.syncMode.detail : (m.enableIssue ?? "联动已关闭，可在「高级」中导出规则。")).hint().padding(.leading,5)
        }
    }
    var scope:some View {
        SettingBlock(name:"专用配置的保护范围") {
            DisclosureGroup {
                ForEach(Policy.system.keys.sorted(),id:\.self) { path in
                    let name = URL(fileURLWithPath:path).lastPathComponent
                    let p = Program(path:path,name:name)
                    HStack {
                        VStack(alignment:.leading,spacing:3) { Text(p.displayName); Text(p.detail).hint() }
                        Spacer()
                        Text(name).hint().help(path)
                    }
                }
            } label:{ row("LuLu 内置例外","desktopcomputer",.gray) {
                Text("\(Policy.system.count) 项" + (m.firewall.enabled && m.firewall.systemVerified && !m.offline ? " · 默认放行" : "")).hint()
            } }
            Divider()
            DisclosureGroup {
                ForEach(SystemServices.basics) { p in
                    HStack {
                        VStack(alignment:.leading,spacing:3) { Text(p.displayName + " · " + p.name); Text(p.detail).hint() }
                        Spacer()
                        Text(m.ledger.allowed[p.id] != nil ? (m.rulesConfirmed ? "已放行" : "已选") : "未选择").hint()
                    }.help(p.path)
                }
                Text("首次设置会预选已核验的基础服务。以后可在应用管理中单独关闭，不会自动重新勾选。").hint()
            } label:{
                row("基础系统服务","network",.blue) {
                    Text("\(SystemServices.basics.count - m.missingBasics.count) / \(SystemServices.basics.count) 项").hint()
                }
            }
            if !m.missingBasics.isEmpty && !m.readOnlyProfile {
                HStack {
                    Text("建议放行 · " + m.missingBasics.map(\.displayName).joined(separator:"、")).hint().lineLimit(2)
                    Spacer()
                    Button("补齐基础服务…") { askServices = true }.disabled(!m.canEdit || m.blocksQuit || m.dirty)
                }
                .confirmationDialog("允许以下系统服务联网？",isPresented:$askServices,titleVisibility:.visible) {
                    Button("确认放行") { m.includeBasicServices() }
                    Button("取消",role:.cancel) {}
                } message:{ Text(m.missingBasics.map { $0.displayName + " · " + $0.name }.joined(separator:"\n") +
                    "\n只添加核验过 Apple 签名的程序，允许访问任意目标地址。" + (m.autoApply && !m.offline ? "将自动同步到专用配置。" : "仅保存到草稿。")) }
            }
            Divider()
            DisclosureGroup {
                if m.locked.isEmpty { Text("在应用行的更多菜单中锁定已选择的程序，避免误关。").hint() }
                ForEach(m.locked.sorted(),id:\.self) { key in
                    Label(m.ledger.allowed[key]?.name ?? key,systemImage:"lock.fill").hint(violet).help(key)
                }
            } label:{ row("锁定程序","lock.fill",.purple) { Text("\(m.locked.count) 项").hint() } }
        }
    }
    var runtime:some View {
        let f = m.firewall
        return SettingBlock(name:"运行状态") {
            DisclosureGroup {
                HStack {
                    Text(f.setupIssue ?? f.title).hint()
                    Spacer()
                    Button(f.version.isEmpty ? "LuLu 官网" : "打开 LuLu") { m.openLuLu() }.disabled(m.waiting || m.syncing)
                }
                ForEach(f.warnings,id:\.self) { message in Text(message).hint(amber) }
            } label:{ row("LuLu " + f.version,"shield.lefthalf.filled",.teal) { Text(f.enabled ? "扩展已启用" : f.title).hint() } }
            Divider()
            DisclosureGroup(isExpanded:$accessExpanded) {
                Text("此权限可以控制其他应用。FlowGuard 仅用它操作 LuLu 与导入窗口。更新后若授权失效，请移除旧条目再添加新版。").hint()
                HStack {
                    Button("在访达中显示应用") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                    Spacer()
                    Button("打开辅助功能") { m.openPermissionSettings() }
                }
            } label:{ row("辅助功能","hand.raised.fill",.blue) { Text(m.authorized ? "已授权" : "未授权").hint(m.authorized ? secondaryInk : amber) } }
        }.onAppear { accessExpanded = !m.authorized }
    }
    @ViewBuilder var advanced:some View {
        if m.freeView || m.strictActive {
            SettingBlock(name:"诊断") {
                row("联网诊断","stethoscope",.blue,"检查被拦截的连接与应用组件") {
                    Button("开始诊断") { m.diagnostics = DiagnosticRequest() }.disabled(!m.canEdit || m.blocksQuit)
                }
                Divider()
                row("防火墙兼容性","shield.fill",.teal,m.firewall.version == LuLuRelease.version && m.firewall.enabled ? "LuLu 4.6.0 · 扩展已启用" : m.firewall.title) {
                    Button("重新检查") { m.refreshStatus() }.disabled(m.reviewing || m.syncing)
                }
                if let elapsed = m.timing {
                    Divider()
                    row("上次同步","timer",.orange,elapsed.stages?.summary ?? "") { Text(elapsed.summary).hint() }
                }
                if !m.syncError.isEmpty { Text(m.syncError).hint(amber).textSelection(.enabled) }
            }
        }
        Button("关于 FlowGuard") { NSApp.orderFrontStandardAboutPanel(nil) }.buttonStyle(.link)
    }
    var ruleFiles:some View {
        SettingBlock(name:"数据与规则") {
            if m.managing {
                DisclosureGroup {
                    Text("保存最近一份已核对白名单和同步方式，仅存本机。恢复后需手动确认。").hint()
                    HStack {
                        Button(hasBackup ? "更新备份" : "创建备份") { if m.makeCopy() { hasBackup = true } }.disabled(!m.rulesConfirmed || m.blocksQuit)
                        if hasBackup {
                            Button("恢复备份…") {
                                do { restore = try m.readCopy() } catch { m.error = error.localizedDescription }
                            }.disabled(m.offline || m.blocksQuit || !m.canEdit)
                        }
                        Spacer()
                        if !m.rulesConfirmed { Text("需先核对专用配置").hint(amber) }
                    }
                } label:{ row("备份与恢复","clock.arrow.circlepath",.blue) { Text(hasBackup ? "已有备份" : "未备份").hint() } }
                Divider()
                DisclosureGroup {
                    Text("导出包含应用名称、签名和本机路径，妥善保存。仅向专用配置导入。").hint()
                    HStack {
                        if let rules = m.ledger.lastRules {
                            Button("导出上次核对的规则…") { m.exportVerified(rules) }
                        }
                        if !m.automatic && !m.readOnlyProfile { Button("生成草稿…") { m.generate() }.disabled(!m.canEdit) }
                        if m.exportToCheck != nil { Button("核对文件…") { m.checkExport() }.disabled(m.blocksQuit) }
                        if m.ledger.lastRules == nil && m.automatic { Text("请先完成首次同步。").hint() }
                    }
                } label:{ row("导出与核对规则","doc.text.fill",.purple) { EmptyView() } }
                Divider()
            }
            row("流量记录","chart.bar.fill",.cyan,"本机保存最近 35 天") { Button("查看统计") { m.switchTo(.history) } }
        }
    }
}
struct HelpContent:View {
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            GuideLine("1","查看流量","列表每 2 秒更新。今日用量包含这台 Mac 的热点、普通 Wi-Fi 和局域网流量。")
            GuideLine("2","管理联网","打开表示允许。自由联网默认允许，严格白名单默认拒绝。展开应用可核对共享服务和终端命令。")
            GuideLine("3","切换配置","在标题旁或菜单栏选择配置。两种专用配置分别保存。轻量监控和其他配置不改规则。")
            GuideLine("4","同步规则","同步时 LuLu 窗口可能短暂出现。导入使用临时桌面链接，云同步可能记录链接名称和路径。")
            GuideLine("5","依赖排查","Safari 无法打开网页时检查网页网络服务。Git 推送失败时，在异常诊断查看 Git 传输或 SSH 的拦截信息。")
            GuideLine("6","仍有流量","关闭开关限制新连接。已有连接可能继续传输，可退出对应程序，或在更多菜单中打开联网诊断。")
        }.fixedSize(horizontal:false,vertical:true).padding(12)
    }
}

struct LocalCopy:Codable {
    let time:Date
    let revision:RuleRevision
    let mode:SyncMode
}

@MainActor extension Model {
    var copyURL:URL { base.appendingPathComponent("Whitelist.backup.json") }
    func makeCopy() -> Bool {
        guard canEdit, !blocksQuit, rulesConfirmed, let rules = ledger.lastRules else { return false }
        do {
            let copy = LocalCopy(time:Date(),revision:RuleRevision(rules:rules,selection:ledger.selection),mode:syncMode)
            try copy.revision.validate()
            try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(copy).write(to:copyURL,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:copyURL.path)
            notice = "已在本机备份 \(rules.count) 条规则和同步方式。"
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func readCopy() throws -> LocalCopy {
        let info = try copyURL.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
        guard info.isSymbolicLink == false, let size = info.fileSize, size < 8_000_000 else { throw FlowError.issue("备份文件异常。") }
        let copy = try JSONDecoder().decode(LocalCopy.self,from:Data(contentsOf:copyURL))
        try copy.revision.validate()
        return copy
    }
    func loadCopy(_ copy:LocalCopy) {
        guard canEdit, !blocksQuit, !offline, ledger.pendingImport == nil else { error = "请先核对当前专用配置。"; return }
        do {
            try copy.revision.validate()
            var desired = copy.revision.selection
            for path in locked {
                desired.apps[path] = ledger.allowed[path]
                desired.pins[path] = ledger.pinnedIdentities?[path]
                if path == TerminalScope.executable { desired.commands = ledger.includeTerminalCommands }
            }
            desired.locks.formUnion(locked)
            preparing = true
            let read = client.identity, planned = desired, current = ledger.selection
            Task {
                let issue = await Task.detached { planned.identityProblem(read) }.value
                preparing = false
                guard current == ledger.selection, canEdit, !offline, !blocksQuit else { error = "当前选择已改变，未恢复。"; return }
                if let issue { error = issue; return }
                let old = ledger
                cancelQueue(); waitingForPermission = false
                planned.apply(to:&ledger)
                ledger.syncMode = copy.mode
                ledger.requiresApproval = dirty
                guard save() else { ledger = old; return }
                programs.merge(planned.apps) { _,new in new }
                verifiedSelection = nil
                settings(.protection)
                notice = dirty ? "已恢复草稿。请核对后再应用更改。" : "已恢复同步方式，白名单与当前规则一致。"
            }
        } catch { self.error = error.localizedDescription }
    }
    func revertSelection() {
        guard canEdit, !blocksQuit, ledger.pendingImport == nil, var desired = ledger.confirmedSelection,
              let baseline = ledger.lastRules, desired.matches(baseline) else { return }
        guard locked.isSubset(of:desired.apps.keys) else { error = "撤销会移除新锁定的程序，请先核对锁定项。"; return }
        desired.locks.formUnion(locked)
        let previous = ledger
        cancelQueue(); waitingForPermission = false
        desired.apply(to:&ledger); ledger.requiresApproval = false
        if !save() { ledger = previous; return }
        syncError = ""; notice = "已撤销未应用的更改。"; inspect()
    }
    func exportVerified(_ rules:Policy.SetOfRules) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "FlowGuard.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let path = url.resolvingSymlinksInPath().path
            guard !path.hasPrefix(base.resolvingSymlinksInPath().path + "/"),
                  !path.hasPrefix(ProfileCheck.root.path + "/") else { throw FlowError.issue("请选择应用数据目录以外的位置。") }
            let data = try JSONEncoder().encode(rules)
            guard try Policy.matchesExport(data,plan:rules) else { throw FlowError.issue("导出前核对失败。") }
            try data.write(to:url,options:.atomic)
            notice = "已导出 \(rules.count) 条规则。"
        } catch { self.error = error.localizedDescription }
    }
}
