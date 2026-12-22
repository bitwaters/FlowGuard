import SwiftUI
import AppKit

// An app-owned, nonactivating prompt. No Accessibility/notification permission,
// no activation of FlowGuard or LuLu unless the user explicitly asks to review.
@MainActor final class AssistantPanel {
    private var panel:NSPanel?
    private var expiry:Task<Void,Never>?
    func close() {
        expiry?.cancel(); expiry = nil
        panel?.orderOut(nil); panel = nil
    }
    func show(_ item:KnownService,context:String? = nil,review:@escaping ()->Void) {
        close()
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let box = NSPanel(contentRect:NSRect(x:screen.maxX-378,y:screen.maxY-138,width:362,height:118),
                          styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        box.level = .floating; box.hidesOnDeactivate = false
        box.isOpaque = false; box.backgroundColor = .clear; box.hasShadow = true
        box.isReleasedWhenClosed = false; box.isFloatingPanel = true
        box.contentView = NSHostingView(rootView:BlockToast(service:item,context:context,open:{ [weak self] in self?.close(); review() },
                                                           close:{ [weak self] in self?.close() }))
        panel = box
        box.orderFrontRegardless()
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds:10_000_000_000)
            if !Task.isCancelled { self?.close() }
        }
    }
}
struct BlockToast:View {
    let service:KnownService
    var context:String? = nil
    let open:()->Void
    let close:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Label("FlowGuard",systemImage:"shield.lefthalf.filled").foregroundStyle(teal).fontWeight(.semibold)
                Spacer()
                Button(action:close) { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("关闭提醒")
            }
            Text(service.title + "被拦截").font(.headline)
            Text(context ?? service.impact).lineLimit(1).hint()
            Button("查看原因与放行范围…",action:open).buttonStyle(.link)
        }.padding(14).frame(width:362,height:118).background(.regularMaterial,in:RoundedRectangle(cornerRadius:15))
    }
}

struct ServiceDialog:View {
    @ObservedObject var m:Model
    let change:ServiceChange
    var body:some View {
        let s = change.service
        VStack(alignment:.leading,spacing:14) {
            Label((change.granting ? "允许联网 · " : "撤销放行 · ") + s.title,systemImage:"checkmark.shield")
                .font(.title2.bold()).foregroundStyle(teal)
            Text(s.explanation).fixedSize(horizontal:false,vertical:true)
            if let caller = change.source {
                Text("可能的调用链 · " + caller.detail).hint().fixedSize(horizontal:false,vertical:true)
            }
            VStack(alignment:.leading,spacing:6) {
                Text(s.signatureLabel).fontWeight(.medium)
                Text(s.id).font(.system(size:12,design:.monospaced)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading).panel()
            Text(change.granting ? (s.byPath ? "只按上方完整路径放行，不验证发布者。此路径上的替换程序及其他应用调用它时也能访问所有目标。不会自动过期。" : "持续允许具有该签名身份的程序访问所有目标，包括其他应用调用的同一组件。不会自动过期。") :
                 "将移除此组件的独立放行规则。已有连接或从已授权终端继承的权限可能继续生效。")
                .foregroundStyle(amber).fixedSize(horizontal:false,vertical:true)
            Text(m.autoApply ? (change.recheck ? "同步成功后将复测 30 秒，请重新执行刚才的操作。" : "等待同步完成后，请重试原操作。") : "仅修改本地草稿，请在应用管理中提交。").hint()
            HStack {
                Button("取消") { m.serviceChange = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(change.granting ? (s.byPath ? "仅按此路径放行" : "确认放行") : "确认撤销") { m.applyService(change) }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width:500).background(surface)
    }
}

struct ServiceButton:View {
    @ObservedObject var m:Model
    let s:KnownService
    var record:BlockEntry? = nil
    var body:some View {
        let on = m.serviceOn(s)
        if s.builtin { Text(on ? "系统例外" : "待核对").hint(on ? teal : amber) }
        else if m.locked.contains(s.id) { Text("已锁定").hint(teal) }
        else if on && m.ledger.pinnedIdentities?[s.id] != s.key { Text("共享放行").hint(teal) }
        else {
            let again = m.tab == .blocks && m.autoApply && !on && s.kind != .web
            Button(on ? "撤销放行…" : (again ? "放行并复测…" : "放行…")) { m.requestService(s,recheck:again,row:record) }
                .disabled(m.serviceIssue != nil)
                .help(m.serviceIssue ?? s.id)
                .accessibilityLabel((on ? "撤销放行" : "放行") + s.title)
        }
    }
}

struct ServicePage:View {
    @ObservedObject var m:Model
    @State private var selected:ActivityKind? = .git
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Text("按功能选择联网组件").font(.headline)
                Spacer()
                if m.scanningServices { ProgressView().controlSize(.small) }
                Button("重新检测") { m.scanServices(); m.inspect() }.disabled(m.scanningServices)
            }
            Text("来自本机安装目录。请按实际需要选择，其他应用也可能调用同一组件。").hint()
            let missing = m.missingBasics.count
            let verified = m.services.filter { SystemServices.basics.contains($0.program) }.count
            Group {
                if verified < 3 || !m.firewall.systemVerified {
                    Label("基础检查尚未完成，或系统服务未通过核验。",systemImage:"exclamationmark.triangle").hint(amber)
                } else {
                    Label(missing == 0 ? "10 项系统例外和 3 项基础服务均已选中。" : "有 \(missing) 项基础服务未选择，展开「网络与安全」逐项查看。",
                          systemImage:missing == 0 ? "checkmark.circle" : "info.circle").hint(missing == 0 ? teal : amber)
                }
            }
            if let issue = m.serviceIssue { Text(issue).hint(amber) }
            else if !m.autoApply { Text("更改会保存为草稿。请在「应用管理」应用更改或导出。").hint() }
            ForEach(ActivityKind.allCases,id:\.self) { kind in
                let items = m.services.filter { $0.kind == kind }
                if !items.isEmpty {
                    VStack(alignment:.leading,spacing:10) {
                        Button {
                            selected = selected == kind ? nil : kind
                        } label:{
                            HStack {
                                Image(systemName:selected == kind ? "chevron.down" : "chevron.right").frame(width:15).foregroundStyle(secondaryInk)
                                Text(kind.rawValue).fontWeight(.medium)
                                Spacer()
                                Text("\(items.filter(m.serviceOn).count) / \(items.count) 已选择").hint()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if selected == kind {
                            Text(kind.hint).hint().fixedSize(horizontal:false,vertical:true)
                            ForEach(items) { item in
                                Divider()
                                HStack {
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(item.title).lineLimit(1)
                                        Text(item.explanation).hint().fixedSize(horizontal:false,vertical:true)
                                        Text(item.signatureLabel).hint(item.byPath ? amber : secondaryInk).lineLimit(1)
                                        Text(item.id).hint().lineLimit(1).truncationMode(.middle).help(item.id)
                                    }
                                    Spacer()
                                    ServiceButton(m:m,s:item)
                                }
                            }
                        }
                    }.padding(13).panel()
                }
            }
            if !m.launchers.isEmpty {
                VStack(alignment:.leading,spacing:8) {
                    Label("已安装的命令与依赖",systemImage:"point.3.connected.trianglepath.dotted").fontWeight(.medium)
                    ForEach(m.launchers) { tool in
                        Text(tool.title + " · " + tool.explanation).hint().help(tool.id).fixedSize(horizontal:false,vertical:true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(13).panel()
            }
            Text("程序更换路径后需重新确认。尚未识别的服务可在「联网助手」中查看。").hint()
        }
    }
}

struct ReminderPage:View {
    @ObservedObject var m:Model
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("拦截提醒").font(.headline)
            Toggle("智能保护",isOn:Binding(get:{m.smartProtection},set:{ value in
                m.ledger.smartProtection = value; m.save()
                if !value { m.assistant.highlight = nil; m.assistantPopup?(nil) }
            })).toggleStyle(.switch)
            Text("关闭后使用严格白名单，仅查看拦截记录。两种模式均默认拒绝，切换不会更改已有放行项。").hint()
            Divider()
            Toggle("主动提醒已识别的联网组件",isOn:Binding(get:{m.alertsOn},set:{ value in
                m.ledger.assistantAlerts = value; m.save()
                if !value { m.assistant.highlight = nil; m.assistantPopup?(nil) }
            })).toggleStyle(.switch).disabled(!m.smartProtection)
            Text("同一组件 5 分钟内只提醒一次。屏保下载、系统更新和未识别服务只记入列表。浮窗会自动收起，不抢焦点。").hint()
            HStack {
                Button("恢复本次忽略的提醒") { m.assistant.dismissed.removeAll() }.disabled(m.assistant.dismissed.isEmpty)
                Button("清空拦截记录") {
                    let ignored = m.assistant.dismissed, recent = m.assistant.lastNotice
                    m.stopAssistant(); m.assistant.dismissed = ignored; m.assistant.lastNotice = recent
                    m.assistantTick()
                }.disabled(m.assistant.rows.isEmpty)
            }
            Text("仅在专用保护配置运行时读取 LuLu 拦截事件。保留最近 60 秒的进程线索和最多 160 组拦截摘要，退出或切出配置即清空。仅在本机推测来源，不保留命令参数或访问目标。").hint()
        }.padding(16).panel()
    }
}

enum AssistantFilter:String,CaseIterable {
    case pending = "待处理", blocked = "已拦截", allowed = "已放行", all = "全部"
}

@MainActor extension Model {
    func blockStatus(_ row:BlockEntry) -> AssistantFilter {
        if let item = services.first(where:{$0.recognizes(row.path)}) {
            if serviceOn(item) { return rulesConfirmed ? .allowed : .blocked }
            if item.kind.priority > 0 && !item.builtin && !assistant.dismissed.contains(item.id) {
                return .pending
            }
        } else if programs[row.path] != nil {
            if ledger.allowed[row.path] != nil && rulesConfirmed { return .allowed }
            if row.owner != nil && ledger.allowed[row.path] == nil { return .pending }
        }
        return .blocked
    }
    var pendingBlocks:Int {
        let enabled = Set(ledger.pinnedIdentities?.values.map{$0} ?? [])
        return assistant.rows.values.reduce(into:0) { total,row in
            if let item = services.first(where:{$0.recognizes(row.path)}) {
                if item.kind.priority > 0 && !item.builtin && !assistant.dismissed.contains(item.id) && !enabled.contains(item.key) { total += 1 }
            } else if programs[row.path] != nil && ledger.allowed[row.path] == nil && row.owner != nil { total += 1 }
        }
    }
}

struct BlockPage:View {
    @ObservedObject var m:Model
    @State private var query = ""
    @State private var filter:AssistantFilter = .all
    func match(_ row:BlockEntry) -> KnownService? { m.services.first(where:{$0.recognizes(row.path)}) }
    func includes(_ row:BlockEntry) -> Bool {
        if filter != .all && m.blockStatus(row) != filter { return false }
        if query.isEmpty { return true }
        let item = match(row)
        let type = item?.kind ?? KnownService.possibleKind(row.path)
        let fields:[String?] = [row.path,row.attribution?.caller?.detail,row.origin,row.candidates.joined(separator:" "),
                                item?.title,type?.rawValue,type?.hint,item?.explanation]
        return fields.contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }
    var visible:[BlockEntry] {
        m.assistant.groups.values.filter(includes).sorted { a,b in
            if a.id != b.id && (a.id == m.focusBlock || b.id == m.focusBlock) { return a.id == m.focusBlock }
            return a.time == b.time ? a.id < b.id : a.time > b.time
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Label(m.streamFailed ? "日志不可用" : m.monitoring ? (m.stream == nil && m.startServices ? "正在连接 LuLu" : "自动检测中") : "未开启专用保护",
                      systemImage:"waveform").foregroundStyle(m.monitoring && !m.streamFailed ? teal : amber)
                Spacer()
                Button("重新诊断") { m.startTrace(nil) }.disabled(!m.monitoring || m.stream == nil || m.streamFailed)
                    .help("重新检查网络与规则。拦截记录始终自动更新。")
                Button("功能与服务") { m.expandedPreference="services"; m.settings(.protection) }
                Button("拦截提醒") { m.expandedPreference="alerts"; m.settings(.protection) }
            }
            if let t = m.assistant.trace {
                DiagnosticStrip(m:m,trace:t)
                HStack {
                    Text(t.active ? "复查中 · 剩余 \(max(0,Int(ceil(t.end.timeIntervalSinceNow)))) 秒" : "复查已结束 · 自动检测仍在运行").hint()
                    Spacer()
                    Button("收起复查") { m.assistant.trace = nil }.buttonStyle(.link)
                }
            }
            if m.assistant.partial { Text("部分日志不可用或已达到记录上限。").hint(amber) }
            if m.streamFailed { Text("实时日志中断，将自动重连。").hint(amber) }
            if let issue = m.serviceIssue { Text(issue).hint(amber) }
            else if !m.autoApply { Text("放行与撤销会保存为草稿，请在应用管理中提交。").hint() }
            ViewThatFits(in:.horizontal) {
                HStack { filters; Spacer(); search }
                VStack(alignment:.leading) { filters; search }
            }
        }.padding(.horizontal,20).padding(.vertical,14)
        Divider()
        let rows = visible
        if rows.isEmpty {
            VStack(spacing:12) {
                Image(systemName:"shield").font(.system(size:31)).foregroundStyle(secondaryInk)
                Text(filter == .pending ? "没有待处理的组件" : "没有匹配的拦截记录").font(.headline)
                Text(m.monitoring ? "可直接使用应用。发生拦截时，联网助手会在这里显示相关组件。" : "开启专用保护后自动检测。").hint()
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(rows) { row in
                            BlockLine(m:m,row:row,service:match(row)).id(row.id)
                            Divider()
                        }
                    }.padding(.horizontal,18)
                }.onChange(of:m.focusBlock) { _,id in
                    if let id { proxy.scrollTo(id,anchor:.top) }
                }
            }
        }
        Divider()
        HStack {
            Text("仅本次运行 · 来源为推测，已放行不代表操作成功。").hint().lineLimit(2)
            Spacer()
            Button("近 1 分钟日志") { m.diagnostics = DiagnosticRequest() }.buttonStyle(.link).disabled(!m.canEdit)
            Button(m.syncText) { m.switchTo(.library) }.buttonStyle(.link).lineLimit(1)
        }.padding(.horizontal,18).padding(.vertical,10)
    }
    var filters:some View {
        Picker("筛选",selection:$filter) {
            ForEach(AssistantFilter.allCases,id:\.self) { selection in
                Text(selection.rawValue).tag(selection)
            }
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }
    var search:some View { TextField("搜索应用、组件或功能",text:$query).frame(width:185) }
}

struct BlockLine:View {
    @ObservedObject var m:Model
    let row:BlockEntry
    let service:KnownService?
    var open:Bool { m.focusBlock == row.id }
    var title:String {
        if let service { return service.title }
        if let kind = KnownService.possibleKind(row.path) { return "可能相关 · " + kind.rawValue }
        if let owner = row.owner { return owner + " · 应用内组件" }
        return row.name
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:12) {
                Button { m.focusBlock = open ? nil : row.id } label:{
                    HStack(spacing:12) {
                        Image(systemName:open ? "chevron.down" : "chevron.right").font(.caption).frame(width:12)
                        Image(systemName:service != nil ? "shield.lefthalf.filled" : "questionmark.circle").foregroundStyle(service == nil ? secondaryInk : amber)
                        VStack(alignment:.leading,spacing:4) {
                            Text(title).fontWeight(.semibold).lineLimit(1)
                            Text(row.name + (service.map { $0.origin == nil ? " · Apple" : ($0.byPath ? " · 仅按路径" : " · 第三方签名") } ?? " · 待核实")).hint().lineLimit(1)
                            if !open {
                                Text(row.origin).hint(row.attribution?.caller == nil ? secondaryInk : teal).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("\(row.count) 次").hint()
                        Text(row.time,style:.time).hint()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("查看" + title + "拦截详情")
                if let service {
                    ServiceButton(m:m,s:service,record:row)
                } else if let p = m.programs[row.path] {
                    Button("查看组件") { m.switchTo(.library); m.query = p.path }
                } else {
                    Button("查看路径") { m.focusBlock = open ? nil : row.id }
                }
            }
            if open {
                VStack(alignment:.leading,spacing:8) {
                    if let s = service {
                        Text(s.signatureLabel).hint(s.byPath ? amber : secondaryInk)
                        Text(s.explanation).fixedSize(horizontal:false,vertical:true)
                        if m.serviceOn(s) { Text("已选择放行。记录可能早于同步，请重试新连接。").hint(teal) }
                        else if s.kind.priority == 0 { Text("建议保持拦截。").hint(amber) }
                        else { Text("确实需要该功能时再放行。同步后请重新执行原操作。").hint(teal) }
                        if !m.assistant.dismissed.contains(s.id) {
                            Button("本次运行不再提醒此组件") { m.dismissReminder(s) }
                                .buttonStyle(.link).disabled(m.serviceOn(s))
                        }
                    } else {
                        Text("仅根据路径提供线索。请先核对来源，再从应用管理中选择。").hint(amber)
                        if let serviceName = Program.services[row.name] {
                            Text("同名服务可能用于" + serviceName + "，身份待核实。").hint()
                        }
                    }
                    Text(row.path).font(.system(size:11,design:.monospaced)).textSelection(.enabled).foregroundStyle(secondaryInk)
                    Divider()
                    CallerDetails(m:m,row:row)
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(cloud,in:RoundedRectangle(cornerRadius:9))
            }
        }.padding(.vertical,12)
    }
}

struct CallerDetails:View {
    @ObservedObject var m:Model
    let row:BlockEntry
    var body:some View {
        if let caller = row.attribution?.caller {
            Label(row.origin + (caller.foreground ? " · 采样时在前台" : ""),systemImage:"arrow.triangle.branch")
                .fontWeight(.medium)
            Text(caller.detail).hint().textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            if caller.terminal && m.ledger.includeTerminalCommands {
                Text("终端已包含子进程。请先核对是否还有其他应用调用同一工具。").hint(amber)
            }
            let related = m.assistant.peers(for:row,traceOnly:false)
            if !related.isEmpty {
                Text("同一应用在前后 12 秒内还有 \(related.count) 项拦截。请逐项核对，已放行的组件无需重复添加。").hint()
                ForEach(related.prefix(6)) { other in
                    HStack {
                        let item = m.services.first { $0.recognizes(other.path) }
                        Text(item?.title ?? other.name).lineLimit(1).help(other.path)
                        Spacer()
                        if let item {
                            if m.serviceOn(item) { Text("已选择").hint(teal) }
                            else {
                                Button("核对该组件…") { m.requestService(item,recheck:m.autoApply && item.kind != .web,row:other) }
                                    .disabled(item.builtin || m.locked.contains(item.id) || m.serviceIssue != nil)
                                    .accessibilityLabel("核对相关组件" + item.title)
                            }
                        } else { Text("身份待核实").hint() }
                    }
                }
            }
        } else if row.attribution == .ambiguous {
            Text("来源有冲突，暂时无法确认发起应用。可单独重试。").hint(amber)
            if !row.candidates.isEmpty { Text("候选应用 · " + row.candidates.joined(separator:"、")).hint() }
        } else if let app = row.owner {
            Text("所属应用包 · " + app + "。未确认具体调用方。").hint()
        } else {
            Text("来源未知。自动检测会持续运行，可在确认操作安全后重试。").hint()
        }
    }
}
