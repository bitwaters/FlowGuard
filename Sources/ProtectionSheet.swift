import AppKit
import SwiftUI

@MainActor final class ProtectionPicker:ObservableObject {
    @Published var draft:ProtectionDraft
    @Published var items:[ProtectionChoice]
    @Published var query = ""
    @Published var filter = 0
    @Published var expanded = Set<String>()
    @Published var pending = Set<String>()
    @Published var scanning = false
    @Published var issue = ""
    private var generation = UUID()
    private let simulated:Bool
    private var offeredServices = false
    init(selection:RuleSelection, preview:[ProtectionChoice]? = nil) {
        draft = ProtectionDraft(selection)
        items = preview ?? []
        simulated = preview != nil
    }
    var busy:Bool { scanning || !pending.isEmpty }
    var visible:[ProtectionChoice] {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return items.filter { choice in
            if !text.isEmpty { return choice.matches(text) || draft.entries(choice.id).contains { $0.name.localizedCaseInsensitiveContains(text) } }
            switch filter {
            case 1: return choice.reason.suggested
            case 2: return draft.selected(choice.id)
            default: return true
            }
        }
    }
    func scan(_ m:Model) {
        guard !simulated, !busy, !m.restoring else { return }
        scanning = true
        let token = generation
        let input = ProtectionInventory.snapshot(m)
        Task {
            let initial = m.smartProtection && !offeredServices && m.ledger.lastRules == nil && m.ledger.managedByThisInstallation != true
            let (fresh,verified) = await Task.detached(priority:.userInitiated) { (input.scan(),initial ? SystemServices.verified() : [:]) }.value
            guard generation == token else { return }
            if initial {
                draft.preselectServices(verified)
                offeredServices = true
            }
            // A selected app remains visible even if it disappears during a rescan.
            let ids = Set(fresh.map(\.id))
            items = fresh + items.filter { draft.selected($0.id) && !ids.contains($0.id) }
            scanning = false
        }
    }
    func set(_ choice:ProtectionChoice, on:Bool, model:Model) {
        let id = choice.id
        guard !scanning, !pending.contains(id), !draft.locked(id), on != draft.selected(id) else { return }
        issue = ""
        if !on { draft.remove(id); expanded.remove(id); return }
        if draft.restore(id) { return }
        let token = generation
        let known = model.programs.values.filter { $0.ownerID == id }
        pending.insert(id)
        Task {
            let result = await Task.detached(priority:.userInitiated) { Result { try choice.verifiedPlan(known:known) } }.value
            guard generation == token else { return }
            defer { pending.remove(id) }
            do { try draft.include(result.get(),for:choice) }
            catch { issue = error.localizedDescription }
        }
    }
    func discard() { generation = UUID() }
}

struct ProtectionSheet:View {
    @ObservedObject var m:Model
    @StateObject private var picker:ProtectionPicker
    @State private var showSystem = false
    @State private var showDetails = false
    init(m:Model,preview:[ProtectionChoice]? = nil) {
        self.m = m
        _picker = StateObject(wrappedValue:ProtectionPicker(selection:m.ledger.selection,preview:preview))
    }
    private var ready:Bool {
        m.firewall.version == LuLuRelease.version && m.firewall.enabled && !m.firewall.profile.isEmpty
    }
    private var disabled:Bool {
        if m.blocksQuit || !m.setupAccess { return true }
        return !m.restoring && (!ready || picker.busy || !picker.draft.hasNonSystemChoice)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Label(m.restoring ? "恢复原配置" : "开启白名单保护",systemImage:"checkmark.shield.fill")
                    .font(.system(size:17,weight:.semibold)).foregroundStyle(teal)
                Spacer()
                if !m.restoring {
                    Text((m.firewall.profile.isEmpty ? "待核对" : m.firewall.profile) + "  →  " + ManagedProfile.name)
                        .chip(secondaryInk).lineLimit(1)
                }
            }
            if m.restoring {
                Text("将停止自动同步并切回「" + (m.ledger.returnProfile ?? "") + "」。保留专用配置和本机白名单。")
                    .fixedSize(horizontal:false,vertical:true)
            } else {
                Text("请先选好需要联网的应用。确认后将放行主程序和已核实的常用助手，其他应用默认禁止新连接。")
                    .font(.system(size:13)).foregroundStyle(ink)
                controls
                list
                if NetworkComponents.needsWeb(picker.draft.choices) {
                    HStack {
                        Text("Safari 加载网页需要 WebKit。放行后其他应用也可能使用它。").hint(amber)
                        Spacer()
                        if let service = m.webService {
                            Button("勾选共享服务") {
                                let choice = ProtectionChoice(program:service,reason:.optional)
                                if !picker.items.contains(where:{ $0.id == choice.id }) { picker.items.append(choice) }
                                picker.set(choice,on:true,model:m)
                            }.disabled(picker.busy)
                        }
                    }
                }
                summary
                if !picker.issue.isEmpty {
                    HStack {
                        Text(picker.issue).hint(danger).fixedSize(horizontal:false,vertical:true)
                        Spacer()
                        Button { picker.issue = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                    }
                }
                if !ready {
                    HStack {
                        Text(m.firewall.setupIssue ?? "请先检查 LuLu 及网络扩展。").hint(amber)
                        Spacer()
                        Button(m.firewall.version.isEmpty ? "LuLu 官网" : "打开 LuLu") { m.openLuLu() }
                        Button("重新检查") { m.inspect() }
                    }
                }
                if picker.draft.choices.includeTerminalCommands {
                    Label("已包含系统终端启动的全部命令和脚本。",systemImage:"terminal").hint(amber)
                }
                safety
            }
            if !m.setupAccess {
                VStack(alignment:.leading,spacing:6) {
                    Text("辅助功能可控制其他应用界面。请只授权 FlowGuard 2.8.1，本应用仅用它操作 LuLu 和导入窗口。").hint()
                    HStack {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                        Button("打开辅助功能设置") { m.openPermissionSettings() }
                    }
                }
            }
            Divider()
            HStack(spacing:12) {
                if m.setupAccess {
                    Label("辅助功能已授权",systemImage:"checkmark.circle.fill").hint(teal)
                }
                Spacer()
                Button("取消") { picker.discard(); m.setupDialog = false }.keyboardShortcut(.cancelAction)
                Button(m.restoring ? "确认恢复" : "确认开启") {
                    let choice = m.restoring ? nil : picker.draft
                    Task { await m.runSetup(proposal:choice) }
                }.buttonStyle(PrimaryButtonStyle()).disabled(disabled)
            }
        }
        .padding(22).frame(width:m.restoring ? 460 : 650).background(cloud)
        .onAppear { picker.scan(m) }
        .onChange(of:m.catalogRevision) { _,_ in if !picker.busy { picker.scan(m) } }
        .onDisappear { picker.discard() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if m.setupDialog { m.setupAccess = m.client.trusted() }
        }
    }
    private var controls:some View {
        HStack(spacing:10) {
            Picker("查看",selection:$picker.filter) {
                Text("全部 \(picker.items.count)").tag(0)
                Text("建议放行 \(picker.items.filter { $0.reason.suggested }.count)").tag(1)
                Text("已勾选 \(picker.draft.choices.ownerCount)").tag(2)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
                .onChange(of:picker.filter) { _,_ in picker.query = "" }
            HStack(spacing:5) {
                Image(systemName:"magnifyingglass").foregroundStyle(secondaryInk)
                TextField("搜索全部应用",text:$picker.query).textFieldStyle(.plain)
                if !picker.query.isEmpty {
                    Button { picker.query = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.padding(.horizontal,9).frame(height:28).background(surface,in:RoundedRectangle(cornerRadius:7))
            Button { picker.scan(m) } label: { Image(systemName:"arrow.clockwise") }
                .disabled(picker.busy).help("重新检测本机应用").accessibilityLabel("重新检测本机应用")
        }
    }
    private var list:some View {
        let rows = picker.visible
        let height = NSScreen.main?.visibleFrame.height ?? 790
        return Group {
            if picker.scanning {
                HStack { ProgressView().controlSize(.small); Text("正在检测本机应用…").hint() }
            } else if rows.isEmpty {
                VStack(spacing:10) {
                    Text(!picker.query.isEmpty ? "未找到匹配的应用" : picker.filter == 2 ? "还没有勾选应用" : "没有更多建议，请按需选择应用").hint()
                    Button("查看全部") { picker.query = ""; picker.filter = 0 }.buttonStyle(.link)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(rows) { choice in
                            ProtectionChoiceRow(m:m,picker:picker,item:choice)
                            Divider().padding(.leading,51)
                        }
                    }
                }.id(String(picker.filter) + picker.query)
            }
        }
        .frame(maxWidth:.infinity).frame(height:min(273,max(146,height - (m.setupAccess ? 395 : 458) - (NetworkComponents.needsWeb(picker.draft.choices) ? 42 : 0))))
        .panel().clipShape(RoundedRectangle(cornerRadius:14))
    }
    private var summary:some View {
        HStack(spacing:7) {
            if !picker.pending.isEmpty {
                ProgressView().controlSize(.small)
                Text("正在核对 \(picker.pending.count) 组应用签名").hint(teal)
            } else if !picker.draft.hasNonSystemChoice {
                Text("请至少勾选一个应用，基础服务可取消").hint(amber)
            } else {
                Text("已选 \(picker.draft.choices.ownerCount) 组 · \(picker.draft.choices.allowed.count) 个程序").hint(teal)
            }
            Spacer()
            Button { showSystem.toggle() } label: {
                Label("另保留 \(Policy.system.count) 项系统例外和 DNS",systemImage:"info.circle")
            }.buttonStyle(.link).font(.system(size:12))
            .popover(isPresented:$showSystem) {
                VStack(alignment:.leading,spacing:7) {
                    Text("系统基础服务").font(.headline)
                    Text("另保留 LuLu 内置例外和 DNS。校时、网络配置和安全检查在首次设置时预选，可取消。").hint()
                    ForEach(Policy.system.keys.sorted(),id:\.self) { path in
                        let name = URL(fileURLWithPath:path).lastPathComponent
                        HStack { Text(Program(path:path,name:name).displayName); Spacer(); Text(name).hint() }.help(path)
                    }
                }.padding(16).frame(width:330)
            }
        }
    }
    private var safety:some View {
        VStack(alignment:.leading,spacing:5) {
            Label("建议仅供参考，请核对远程工具。若断网，可在 LuLu 切回原配置。",systemImage:"exclamationmark.triangle").hint(amber)
            HStack {
                Text("确认后自动切换专用配置并同步。LuLu 窗口会短暂出现。").hint()
                Button("了解详情") { showDetails.toggle() }.buttonStyle(.link).font(.system(size:12))
                    .popover(isPresented:$showDetails) {
                        Text("将创建或切换到 FlowGuard RC1，关闭该配置的 localhost 自动放行，按选择更新整份规则。启用后使用「" + m.syncMode.title + "」。临时桌面链接使用随机名称，桌面云同步可能记录名称或路径。")
                            .padding(16).frame(width:320)
                    }
            }
        }
    }
}

private struct ProtectionChoiceRow:View {
    @ObservedObject var m:Model
    @ObservedObject var picker:ProtectionPicker
    let item:ProtectionChoice
    var body:some View {
        let id = item.id
        let entries = picker.draft.entries(id)
        let selected = !entries.isEmpty
        let locked = picker.draft.locked(id)
        let pending = picker.pending.contains(id)
        let open = picker.expanded.contains(id)
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:11) {
                Toggle(item.title,isOn:Binding(get:{selected},set:{ picker.set(item,on:$0,model:m) }))
                    .labelsHidden().toggleStyle(.checkbox).tint(teal)
                    .disabled(locked || pending).help(locked ? "已锁定，可在应用管理的行末菜单解除" : "勾选表示允许联网")
                Button {
                    picker.set(item,on:!selected,model:m)
                } label: {
                  HStack(spacing:11) {
                    ServiceIcon(p:item.program,size:31)
                    VStack(alignment:.leading,spacing:3) {
                        Text(item.title).font(.system(size:13.5,weight:.semibold)).foregroundStyle(ink)
                        .lineLimit(1).truncationMode(.middle)
                        Text(pending ? "核对主程序和助手的签名…" : locked ? "已锁定 · 可在应用管理中解除" :
                            item.explanation)
                        .hint(locked ? violet : secondaryInk).lineLimit(1)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                  }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(locked || pending)
                Spacer(minLength:5)
                if pending { ProgressView().controlSize(.small) }
                else if selected {
                    Button {
                        if open { picker.expanded.remove(id) } else { picker.expanded.insert(id) }
                    } label:{
                        HStack(spacing:6) {
                            if locked { Image(systemName:"lock.fill") }
                            Text("\(entries.count) 个程序")
                            Image(systemName:open ? "chevron.up" : "chevron.down").font(.system(size:10))
                        }.chip(locked ? violet : teal)
                    }.buttonStyle(.plain).help("查看已选的主程序和助手")
                } else if item.reason.suggested { Text("建议放行").chip(teal) }
            }.help(item.program.path)
            if open && selected {
                VStack(alignment:.leading,spacing:6) {
                    ForEach(entries) { p in
                        Label(p.name,systemImage:picker.draft.original.locks.contains(p.id) ? "lock.fill" : "checkmark")
                            .hint().help(p.path)
                    }
                    Text("调整单个助手请前往「应用管理」。").hint()
                }.padding(.leading,68)
            }
        }.padding(.horizontal,15).padding(.vertical,10)
         .background(selected ? teal.opacity(0.045) : Color.clear)
    }
}
