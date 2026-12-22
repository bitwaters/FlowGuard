import SwiftUI
import AppKit

struct TrafficValues:View {
    let speed:Traffic
    let usage:Traffic
    var scope:String? = nil
    func number(_ n:Int64,_ color:Color,width:CGFloat,rate:Bool) -> some View {
        Text(n > 0 ? Traffic.show(n)+(rate ? "/s" : "") : "—")
            .font(.system(size:12.5,weight:.medium,design:.default)).monospacedDigit()
            .foregroundStyle(n > 0 ? color : .secondary.opacity(0.55))
            .lineLimit(1).minimumScaleFactor(0.8).frame(width:width,alignment:.trailing)
    }
    var body:some View {
        HStack(spacing:10) {
            if let scope {
                Text(scope).hint().lineLimit(1).frame(width:Columns.scope,alignment:.leading)
            } else {
                number(speed.down,ink,width:Columns.rate,rate:true)
                number(speed.up,ink,width:Columns.rate,rate:true)
            }
            number(usage.total,ink,width:Columns.usage,rate:false)
        }
    }
}

struct ProgramTools:View {
    @ObservedObject var m:Model
    let p:Program
    var family:Family? = nil
    var body:some View {
        Menu {
            if m.managing {
                Button("联网诊断…") { m.diagnostics = DiagnosticRequest(program:p) }
                if (family?.members ?? [p]).contains(where:{ m.live[$0.id] != nil }) || p.isMain || m.cpuValues[p.id] != nil {
                    let protected = StopTarget.protected(p,locks:m.locked)
                    Button("结束进程…") { m.presentStop(p,group:family,block:false) }
                        .disabled(protected || !m.canEdit || m.blocksQuit)
                    Button("禁止联网并结束进程…",role:.destructive) { m.presentStop(p,group:family,block:true) }
                        .disabled(protected || !m.canEdit || m.blocksQuit || !m.rulesConfirmed)
                }
                Divider()
                let paths = family?.ids ?? Set([p.id])
                if !m.readOnlyProfile && !paths.isDisjoint(with:m.selected) {
                    Button(m.locked.isDisjoint(with:paths) ? "锁定已选项" : "解除锁定") { m.toggleLock(paths) }
                        .disabled(!m.canEdit || m.waiting)
                    Divider()
                }
            }
            if m.managing, !m.readOnlyProfile, let group = family {
                Button("允许推荐组件") { m.setFamily(group,on:true) }.disabled(!m.canEdit || m.plan(for:group)?.suggested.allSatisfy { $0.selected(in:m.ledger) } == true)
                Button("禁止整组联网") { m.setFamily(group,on:false) }.disabled(!m.canEdit || m.protects(group) || group.ids.isDisjoint(with:m.selected))
                Divider()
            }
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:family?.id ?? p.path)])
            }.disabled(!p.identifiable)
            Button("复制程序路径") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.path,forType:.string)
            }.disabled(!p.identifiable)
            if m.managing && !m.readOnlyProfile && m.ledger.added[p.id] != nil && m.ledger.allowed[p.id] == nil {
                Button("从添加列表移除") {
                    m.ledger.added[p.id] = nil
                    if m.live[p.id] == nil && family == nil && p.bundle == nil { m.programs[p.id] = nil }
                    m.save()
                }
            }
        } label: { Image(systemName:"ellipsis.circle").foregroundStyle(secondaryInk) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width:Columns.menu).accessibilityLabel(p.displayName + "更多操作")
    }
}

struct AccessControl: View {
    @ObservedObject var m:Model
    let name:String
    let on:Bool
    var locked = false
    var system = false
    var shared = false
    var inherited = false
    var mixed = false
    var partial = false
    var traffic = false
    var valid = true
    var pending = false
    @State private var explaining = false
    let action:(Bool) -> Void
    var status:(String,Color) {
        if locked { return ("已锁定",violet) }
        if system {
            if !m.offline && m.firewall.systemVerified && m.firewall.enabled { return ("默认放行",teal) }
            return (m.offline ? "预设例外" : "例外待核对",secondaryInk)
        }
        if !valid { return ("仅统计",secondaryInk) }
        if pending { return ("核对中",blue) }
        if shared { return ("共用规则",violet) }
        if mixed { return ("部分继承",violet) }
        if inherited { return ("终端启动",violet) }
        if m.offline { return ("仅本地",amber) }
        if m.syncing { return ("同步中",blue) }
        if !m.rulesConfirmed { return (m.dirty || m.waiting ? "待同步" : "待核对",amber) }
        if traffic { return ("仍有流量",amber) }
        if partial { return ("部分允许",teal) }
        return on ? ("已允许",secondaryInk) : ("未放行",secondaryInk)
    }
    var body:some View {
        if m.readOnlyProfile {
            Text(system ? "系统例外" : on ? "已选择" : "未选择").hint().frame(width:Columns.permission,alignment:.trailing)
        } else if m.managing { content }
    }
    var content:some View {
        let state = status
        return HStack(spacing:7) {
            Text(state.0).font(.system(size:11.5,weight:.medium)).foregroundStyle(state.1).lineLimit(1)
            if locked || system || shared {
                Button { explaining.toggle() } label:{
                    Image(systemName:shared ? "link" : "lock.fill").foregroundStyle(violet).frame(width:32,height:24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(state.0 + "的原因").popover(isPresented:$explaining) {
                    Text(system ? "这是专用白名单保留的系统例外。" : shared ? "此组件与其他程序共用签名规则。请展开应用，核对已放行的组件。" : "此程序已锁定。确认可以断开后，使用行尾菜单解除锁定。")
                        .padding().frame(width:248)
                }
            } else {
                Toggle("允许" + name + "联网",isOn:Binding(get:{on},set:{ if $0 != on { action($0) } }))
                    .labelsHidden().toggleStyle(FlowSwitch()).controlSize(.small).tint(mint)
                    .disabled(!m.canEdit || (!valid && !on) || pending).accessibilityValue(state.0)
            }
        }.frame(width:Columns.permission,alignment:.trailing)
            .help(mixed ? "同一程序有多个进程，只有部分由终端启动。展开查看 PID。" : inherited ? "当前进程由系统终端启动，可能继承终端权限。此开关仅控制独立放行。" : shared ? "此程序与已允许的组件共用签名，需通过原规则调整。" :
                locked || system ? "此项固定保留在白名单中。" :
                traffic ? "检测到未单独放行的进程仍在传输，已有连接可能继续使用流量。" :
                on ? "关闭后取消放行，已有连接可能继续传输。" : "打开后加入白名单。")
    }
}

struct ServiceIcon:View {
    let p:Program
    var size:CGFloat = 32
    var body:some View {
        if p.bundle != nil {
            Image(nsImage:Icons.shared.get(p)).resizable().frame(width:size,height:size)
        } else {
            let color = p.name.contains("WebKit") ? blue : Policy.isDefault(p) ? violet : secondaryInk
            Image(systemName:p.symbol).font(.system(size:size*0.51,weight:.medium))
                .foregroundStyle(color).frame(width:size,height:size).background(color.opacity(0.09),in:RoundedRectangle(cornerRadius:9))
        }
    }
}
struct PathInfo:View {
    @ObservedObject var m:Model
    let program:Program
    var body:some View {
        let ids = (m.live[program.id] ?? []).map { pid in
            let fromTerminal = m.rulesConfirmed && m.ledger.includeTerminalCommands && m.terminalPIDs[program.id]?.contains(pid) == true
            return String(pid) + (fromTerminal ? "（终端）" : "")
        }.joined(separator:", ")
        VStack(alignment:.leading,spacing:4) {
            Text(program.name + (ids.isEmpty ? "" : "   ·   PID " + ids)).font(.system(size:12,weight:.medium))
            Text(program.path).font(.system(size:11,design:.monospaced)).foregroundStyle(secondaryInk)
                .fixedSize(horizontal:false,vertical:true)
        }.textSelection(.enabled).padding(.vertical,6).padding(.leading,82).padding(.trailing,18).frame(maxWidth:.infinity,alignment:.leading)
    }
}
struct FamilyRow:View {
    @ObservedObject var m:Model
    let group:Family
    let today:[String:Traffic]
    @State private var hover = false
    @State private var pendingWebRemoval:Program?
    var body:some View {
        if group.hasApp, let main = group.main { appRow(main) }
        else {
            ForEach(group.members) { p in serviceRow(p) }
                .modifier(ConfirmSharedRemoval(m:m,removing:$pendingWebRemoval))
        }
    }
    func identity(_ p:Program,_ name:String,_ text:String,expanded:Bool,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:9) {
                Image(systemName:expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size:10,weight:.semibold)).foregroundStyle(expanded ? blue : secondaryInk)
                    .frame(width:12)
                ServiceIcon(p:p)
                VStack(alignment:.leading,spacing:2) {
                    Text(name).font(.system(size:13,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(expanded ? blue : ink)
                    if let alert = m.incidents.first(where:{ $0.active && $0.program.ownerID == group.id }), m.tab == .live {
                        Text(alert.current?.tags.first ?? "异常记录").font(.system(size:11)).foregroundStyle(amber).lineLimit(1)
                    } else {
                        Text(text).font(.system(size:11)).foregroundStyle(secondaryInk).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength:0)
            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain).help(p.name + "\n" + p.path)
            .accessibilityLabel((expanded ? "收起" : "展开") + name + "详情")
    }
    func scope(_ p:Program) -> String? {
        guard m.tab == .library else { return nil }
        if p.path == TerminalScope.executable { return (m.freeView ? m.activeProfile?.terminal == "主程序及子进程" : m.managing && m.ledger.includeTerminalCommands) ? "主程序及命令" : "仅主程序" }
        if p.name == NetworkComponents.web { return "共享服务" }
        if p.bundle == nil { return p.isSystemTool ? "系统服务" : "后台程序" }
        if m.ledger.pinnedIdentities?[p.id] == NetworkComponents.safari || group.id.hasSuffix("/Safari.app") {
            return "主程序及共享服务"
        }
        return group.members.count == 1 ? "主程序" : "主程序及 \(group.members.count-1) 个组件"
    }
    func appRow(_ main:Program) -> some View {
        let picked = group.members.contains { m.ledger.allowed[$0.id] != nil }
        let plan = m.plan(for:group)
        let expanded = m.expanded.contains(group.id)
        let count = group.members.reduce(0) { $0 + (m.live[$1.id]?.count ?? 0) }
        let needsWeb = m.managing && m.ledger.pinnedIdentities?[main.id] == NetworkComponents.safari && NetworkComponents.needsWeb(m.ledger)
        let process = URL(fileURLWithPath:main.path).lastPathComponent
        let subtitle = count > 0 ? "\(count) 个进程有连接" : (process == group.title ? "应用程序" : process)
        let text = needsWeb ? "缺少网页网络服务，展开检查" : m.managing && main.path == TerminalScope.executable && m.ledger.includeTerminalCommands
            ? "含 SSH、curl 和脚本" : subtitle
        let partial = needsWeb || picked && (m.ledger.allowed[main.id] == nil || plan?.suggested.contains { !$0.selected(in:m.ledger) } == true)
        let permissions = group.members.map(m.access)
        let unexpected = group.members.contains { m.hasUnexpectedTraffic($0) }
        return VStack(spacing:0) {
            HStack(spacing:10) {
                identity(main,group.title,text,expanded:expanded) { m.expand(group) }
                if m.displaysCPU { CPUCell(m:m,entries:group.members) }
                TrafficValues(speed:group.total(m.speed),usage:group.total(today),scope:scope(main))
                AccessControl(m:m,name:group.title,on:picked,locked:m.protects(group),
                              shared:!picked && permissions.contains(.shared),
                              inherited:!picked && !unexpected && permissions.contains(.terminal),
                              mixed:!picked && permissions.contains(.mixed),partial:partial,
                              traffic:unexpected,pending:m.pending.contains(group.id)) { m.setFamily(group,on:$0) }
                ProgramTools(m:m,p:main,family:group)
            }.padding(.horizontal,Columns.pad).frame(height:52)
                .background(expanded ? blue.opacity(0.065) : hover ? cloud : .clear)
                .onHover { hover = $0 }
            if expanded {
                if !m.managing {
                    ForEach(group.members) { p in
                        HStack {
                            PathInfo(m:m,program:p)
                            TrafficValues(speed:m.speed[p.id] ?? Traffic(),usage:today[p.id] ?? Traffic())
                        }.padding(.trailing,47)
                    }.background(cloud)
                } else if let plan {
                    AppDetail(m:m,group:group,plan:plan,today:today)
                } else {
                    HStack { ProgressView().controlSize(.small); Text("正在核对组件签名…").hint(); Spacer() }
                        .padding(.leading,60).frame(height:44)
                }
            }
        }.onAppear {
            if m.managing && picked && plan == nil && !m.protects(group) { m.prepare(group) }
        }
    }
    func serviceRow(_ p:Program) -> some View {
        let expanded = m.expanded.contains(p.id)
        let checked = m.ledger.allowed[p.id] != nil
        return VStack(spacing:0) {
            HStack(spacing:10) {
                identity(p,p.displayName,p.displayName == p.name ? p.detail : p.name + " · " + p.detail,expanded:expanded) {
                    m.showDetails(p.id)
                }
                if m.displaysCPU { CPUCell(m:m,entries:[p]) }
                TrafficValues(speed:m.speed[p.id] ?? Traffic(),usage:today[p.id] ?? Traffic(),scope:scope(p))
                AccessControl(m:m,name:p.displayName,on:checked,locked:m.locked.contains(p.id),
                              system:Policy.isDefault(p),shared:m.access(p) == .shared,inherited:m.access(p) == .terminal,
                              mixed:m.access(p) == .mixed,
                              traffic:m.hasUnexpectedTraffic(p),valid:p.identifiable) { value in
                    guard value != (m.ledger.allowed[p.id] != nil) else { return }
                    if !value && m.ledger.pinnedIdentities?[p.id] == NetworkComponents.web {
                        pendingWebRemoval = p
                    } else { m.toggle(p) }
                }
                ProgramTools(m:m,p:p)
            }.padding(.horizontal,Columns.pad).frame(height:52)
                .background(expanded ? blue.opacity(0.065) : hover ? cloud : .clear)
                .onHover { hover = $0 }
            if expanded {
                VStack(alignment:.leading,spacing:0) {
                    HStack {
                        if p.isSystemTool {
                            Text(SystemServices.basics.contains(p) ? "基础服务 · 建议放行" : Policy.isDefault(p) ? "LuLu 内置" : "按需放行").chip(Policy.isDefault(p) || SystemServices.basics.contains(p) ? teal : secondaryInk)
                        }
                        Text(p.detail).hint().lineLimit(3)
                        Spacer()
                        if m.managing && !m.readOnlyProfile {
                            Button("联网诊断") { m.diagnostics = DiagnosticRequest(program:p) }.buttonStyle(.link)
                        }
                    }.padding(.leading,80).padding(.trailing,53).padding(.top,9)
                    PathInfo(m:m,program:p)
                }.background(blue.opacity(0.03))
            }
        }
    }
}
struct AppDetail:View {
    @ObservedObject var m:Model
    let group: Family
    let plan: FamilyPlan
    let today: [String:Traffic]
    @State private var askCommands = false

    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            if let unit = plan.units.first, unit.main && plan.units.count == 1 && unit.items.count == 1 {
                SingleProcess(m:m,p:unit.program)
            } else {
                ForEach(plan.units) { unit in
                    ComponentChoice(m:m,unit:unit,today:today)
                }
            }
            if !m.readOnlyProfile && group.id == TerminalScope.bundle && group.main?.path == TerminalScope.executable {
                Divider().padding(.leading,80)
                HStack(spacing:10) {
                    Label("终端启动的命令",systemImage:"terminal").font(.system(size:12,weight:.medium))
                    Text("包括 SSH、curl 和脚本。其他应用启动的命令不受影响。").hint().fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    Toggle("允许终端启动的命令联网",isOn:Binding(
                        get:{m.ledger.includeTerminalCommands},set:{ if $0 { askCommands = true } else { m.setTerminalCommands(false) } }
                    )).labelsHidden().toggleStyle(FlowSwitch())
                        .disabled(m.readOnlyProfile || !m.canEdit || m.syncing || m.locked.contains(TerminalScope.executable) || m.ledger.allowed[TerminalScope.executable] == nil)
                        .confirmationDialog("允许终端启动的命令联网？",isPresented:$askCommands,titleVisibility:.visible) {
                            Button("允许命令和脚本") { m.setTerminalCommands(true) }
                            Button("取消",role:.cancel) {}
                        } message:{ Text("从系统终端启动的所有命令和脚本都将获得联网权限。") }
                }.padding(.leading,80).padding(.trailing,52).padding(.vertical,7)
            }
            if !m.readOnlyProfile && (m.ledger.pinnedIdentities?[group.main?.id ?? ""] == NetworkComponents.safari || group.id.hasSuffix("/Safari.app")) {
                Divider().padding(.leading,80)
                WebComponent(m:m)
            }
            if plan.units.count > 1 && !m.readOnlyProfile {
                Divider().padding(.leading,80)
                HStack {
                    Text("已选 \(plan.units.filter { $0.selected(in:m.ledger) }.count) / \(plan.units.count) 项").hint()
                    if plan.units.contains(where:{$0.items.count > 1}) { Text("同一签名共用规则").hint() }
                    Spacer()
                    Button("允许推荐组件") { m.setFamily(group,on:true) }
                        .disabled(!m.canEdit || plan.suggested.allSatisfy { $0.selected(in:m.ledger) })
                    Button("禁止整组联网") { m.setFamily(group,on:false) }
                        .disabled(!m.canEdit || !group.members.contains { m.ledger.allowed[$0.id] != nil } || m.protects(group))
                }.controlSize(.small).padding(.leading,80).padding(.trailing,18).padding(.vertical,8)
            }
        }.background(blue.opacity(0.032))
        .overlay(alignment:.leading) {
            Canvas { context, size in
                var line = Path()
                line.move(to:CGPoint(x:55,y:0))
                line.addLine(to:CGPoint(x:55,y:min(size.height-18,20)))
                line.addLine(to:CGPoint(x:66,y:min(size.height-18,20)))
                if size.height > 64 {
                    line.move(to:CGPoint(x:55,y:20))
                    line.addLine(to:CGPoint(x:55,y:size.height-20))
                    line.addLine(to:CGPoint(x:66,y:size.height-20))
                }
                context.stroke(line,with:.color(edgeColor),lineWidth:1)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct SingleProcess:View {
    @ObservedObject var m:Model
    let p:Program
    @State private var showPath = false
    var body:some View {
        let pids = (m.live[p.id] ?? []).map(String.init).joined(separator:", ")
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Button { showPath.toggle() } label:{
                    Label("主程序",systemImage:"square.grid.2x2").font(.system(size:12,weight:.medium))
                    Text(p.name + (pids.isEmpty ? "" : "   ·   PID " + pids)).hint().lineLimit(1).truncationMode(.middle)
                    Image(systemName:showPath ? "chevron.down" : "chevron.right").font(.caption2).foregroundStyle(secondaryInk)
                }.buttonStyle(.plain).help("查看程序路径\n" + p.path)
                Spacer()
                Button("联网诊断") { m.diagnostics = DiagnosticRequest(program:p) }.buttonStyle(.link).font(.system(size:12))
            }.frame(height:39)
            if showPath {
                Text(p.path).font(.system(size:11,design:.monospaced)).foregroundStyle(secondaryInk)
                    .textSelection(.enabled).fixedSize(horizontal:false,vertical:true).padding(.bottom,10)
            }
        }.padding(.leading,80).padding(.trailing,52)
    }
}

// A shared identity must never be implicitly added to, or removed with, the Safari group.
struct WebComponent:View {
    @ObservedObject var m:Model
    @State private var removing:Program?
    var selected:Program? {
        m.ledger.allowed.values.first { m.ledger.pinnedIdentities?[$0.id] == NetworkComponents.web }
    }
    var body:some View {
        let web = selected
        let needed = NetworkComponents.needsWeb(m.ledger)
        HStack(spacing:10) {
            Label("网页网络服务",systemImage:"globe").font(.system(size:12,weight:.medium))
            Text(needed ? "Safari 加载网页需要 WebKit，其他应用也会共享此权限。" : "Safari 通过 WebKit 加载网页，其他应用也可共享此服务。")
                .hint(needed ? amber : secondaryInk).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            if let web {
                AccessControl(m:m,name:"网页网络服务",on:true,locked:m.locked.contains(web.id)) { on in
                    if !on { removing = web }
                }
            } else if needed && m.webService != nil {
                Toggle("允许网页网络服务联网",isOn:Binding(get:{false},set:{if $0 { m.offerWeb() }}))
                    .labelsHidden().toggleStyle(FlowSwitch()).disabled(!m.canEdit)
            } else {
                Button("查看共享服务") { m.switchTo(.library); m.filter = 2; m.query = NetworkComponents.web }
                    .buttonStyle(.link)
            }
        }.padding(.leading,80).padding(.trailing,52).padding(.vertical,7)
        .modifier(ConfirmSharedRemoval(m:m,removing:$removing))
    }
}
private struct ConfirmSharedRemoval:ViewModifier {
    @ObservedObject var m:Model
    @Binding var removing:Program?
    func body(content:Content) -> some View {
        content.confirmationDialog("关闭网页网络服务？",isPresented:Binding(get:{removing != nil},set:{if !$0 {removing = nil}}),
                            titleVisibility:.visible,presenting:removing) { original in
            Button("关闭共享服务",role:.destructive) {
                guard m.ledger.pinnedIdentities?[original.id] == NetworkComponents.web, m.ledger.allowed[original.id] == original else { return }
                m.toggle(original)
            }
            Button("取消",role:.cancel) {}
        } message:{ _ in Text("Safari 可能无法加载网页，其他使用 WebKit 的应用也会受影响。") }
    }
}

struct ComponentChoice: View {
    @ObservedObject var m:Model
    let unit:AccessUnit
    let today:[String:Traffic]
    @State private var details = false
    var body:some View {
        let chosen = unit.selected(in:m.ledger)
        let usage = unit.items.reduce(Traffic()) { $0 + (today[$1.id] ?? Traffic()) }
        let speed = unit.items.reduce(Traffic()) { $0 + (m.speed[$1.id] ?? Traffic()) }
        let p = unit.program
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Button { details.toggle() } label:{
                    HStack(spacing:7) {
                        Image(systemName:details ? "chevron.down" : "chevron.right").font(.system(size:9)).foregroundStyle(secondaryInk)
                        VStack(alignment:.leading,spacing:2) {
                            Text(unit.main ? p.name : unit.label).font(.system(size:12,weight:.medium)).lineLimit(1).truncationMode(.middle)
                            let pid = (m.live[p.id] ?? []).map(String.init).joined(separator:", ")
                            Text((unit.main ? "主程序" : p.name) + (unit.items.count > 1 ? " 等 \(unit.items.count) 项" : "") + (pid.isEmpty ? "" : " · PID " + pid)).font(.system(size:11)).foregroundStyle(secondaryInk).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength:0)
                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(unit.hint).padding(.leading,48)
                TrafficValues(speed:speed,usage:usage,scope:m.tab == .library ? (unit.main ? "主程序" : unit.suggested ? "建议允许" : "按需选择") : nil)
                AccessControl(m:m,name:p.name,on:chosen,locked:m.protects(unit),system:Policy.isDefault(p),
                              shared:!chosen && unit.items.contains { m.access($0) == .shared },
                              inherited:!chosen && unit.items.contains { m.access($0) == .terminal },
                              mixed:!chosen && unit.items.contains { m.access($0) == .mixed },
                              traffic:unit.items.contains { m.hasUnexpectedTraffic($0) }) { m.choose(unit,on:$0) }
                ProgramTools(m:m,p:p)
            }.padding(.horizontal,Columns.pad).frame(height:44)
            if details {
                ForEach(unit.items) { item in
                    HStack {
                        PathInfo(m:m,program:item)
                        if unit.items.count > 1 { ProgramTools(m:m,p:item) }
                    }.padding(.trailing,16)
                }
            }
        }
    }
}
