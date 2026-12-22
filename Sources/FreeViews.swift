import SwiftUI

struct FreeSetupSheet:View {
    @ObservedObject var m:Model
    @State var setup:FreeSetup
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Label(setup.retry == nil ? "开启自由联网" : "继续配置自由联网",systemImage:"network").font(.title2.bold()).foregroundStyle(blue)
            Text(setup.source.name + "   →   " + FreePolicy.name).font(.headline)
            Text("未禁止的应用、新软件和后台服务都可以联网，可能增加热点用量。新配置独立保存，原有规则不变。")
                .fixedSize(horizontal:false,vertical:true)
            if !setup.restrictions.isEmpty {
                Text("沿用「" + setup.base.name + "」的限制").font(.headline)
                Text("勾选表示在新配置中继续禁止。取消勾选后，该程序可以联网。").hint(amber)
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        ForEach(setup.restrictions,id:\.key) { r in
                            Toggle(isOn:Binding(get:{setup.inherit.contains(r.key)},set:{ on in
                                if on { setup.inherit.insert(r.key) } else { setup.inherit.remove(r.key) }
                            })) {
                                VStack(alignment:.leading,spacing:2) {
                                    Text("继续禁止 " + r.name).fontWeight(.medium)
                                    Text(r.path).hint().lineLimit(1).truncationMode(.middle).help(r.path)
                                }
                            }.toggleStyle(.checkbox).frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                }.frame(height:min(134,CGFloat(setup.restrictions.count)*50)).padding(12).panel()
            }
            if !setup.selection.locks.isEmpty || TerminalScope.includesCommands(setup.source.rules) {
                Label("保留 \(setup.selection.locks.count) 项锁定" + (TerminalScope.includesCommands(setup.source.rules) ? "及终端子进程放行范围" : ""),systemImage:"lock.shield").hint(teal)
            }
            Text("LuLu 会短暂显示窗口。创建时先默认允许，再导入选中的限制。导入使用临时桌面链接，云同步可能记录链接名和路径。").hint().fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("取消") { m.freeSetup = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if m.authorized {
                    Button("确认开启") { let choice = setup; Task { await m.startFree(choice) } }.buttonStyle(PrimaryButtonStyle())
                } else {
                    Button("授权辅助功能") { m.openPermissionSettings() }.buttonStyle(PrimaryButtonStyle())
                }
            }
        }.padding(24).frame(width:520).background(surface).foregroundStyle(ink)
    }
}
struct FreeReviewSheet:View {
    @ObservedObject var m:Model
    let change:FreeReview
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Label(change.allow ? "恢复默认联网" : "禁止新连接",systemImage:change.allow ? "network" : "network.slash")
                .font(.title2.bold()).foregroundStyle(change.allow ? teal : amber)
            Text(change.title + " · \(change.entries.count) 条规则").font(.headline)
            ScrollView {
                VStack(alignment:.leading,spacing:11) {
                    ForEach(change.entries,id:\.key) { item in
                        Text(item.name + (item.csInfo == nil ? " · 仅按路径" : " · 按签名")).fontWeight(.medium)
                        Text(item.path).hint().textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:min(182,CGFloat(change.entries.count)*72)).padding(12).panel()
            Text(change.allow ? "将移除这些限制。其他应用调用同一组件时也可能恢复联网。" :
                "同一身份的其他程序或共用此组件的应用也可能受影响。已有连接可能继续传输。").hint(amber).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("取消") { m.freeReview = nil; if m.ledger.freeBook?.draft != nil && m.ledger.freeBook?.mode != .manual { m.scheduleFree() } }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(change.allow ? "确认允许" : "确认禁止") { m.acceptFree(change) }.buttonStyle(PrimaryButtonStyle())
            }
        }.padding(24).frame(width:490).background(surface).foregroundStyle(ink)
    }
}

struct FreeSettings:View {
    @ObservedObject var m:Model
    var body:some View {
        PrefHeader(icon:"network",color:blue,heading:m.freeActive ? "自由联网" : "准备开启自由联网",detail:m.freeActive ? m.activeSummary : m.activeLabel + " · 已有规则保持不变。") {
            Text(m.freeActive ? m.freeStatus : "待开启").chip(m.freeVerified ? teal : amber)
        }
        if m.freeActive {
            SettingBlock(name:"禁止名单") {
                HStack {
                    Text("已禁止 \(m.freeCount) 项").font(.headline)
                    Spacer()
                    Button("管理应用") { m.switchTo(.library); m.filter = 5 }
                }
                Text("开关打开表示允许。关闭后限制新连接，不会自动结束进程。共享服务可能同时影响多个应用。").hint()
                if m.ledger.freeBook?.draft != nil {
                    Button("核对待同步的更改…"){ _ = m.needsDecision(.stay) }
                }
            }
            SettingBlock(name:"同步设置") {
                if let book = m.ledger.freeBook {
                    Picker("同步方式",selection:Binding(get:{book.mode},set:{ mode in
                        m.ledger.freeBook?.mode = mode
                        if !m.save() { m.ledger.freeBook = book }
                    })) { ForEach(SyncMode.allCases,id:\.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).disabled(m.blocksQuit || book.draft != nil)
                    Text(book.mode.detail + " LuLu 导入时可能短暂显示窗口。").hint()
                }
                if m.authorized { Label("辅助功能已授权 · 仅用于操作 LuLu 和导入窗口",systemImage:"checkmark.circle").hint() }
                if !m.authorized { Button("授权辅助功能") { m.openPermissionSettings() } }
                if let p = m.activeProfile { Button("查看生效规则") { m.viewingRules = p } }
            }
        } else {
            SettingBlock(name:"开始使用") {
                Text("安装 LuLu 4.6.0 并启用网络扩展，再允许 FlowGuard 使用辅助功能操作 LuLu。确认前不会更改防火墙。").fixedSize(horizontal:false,vertical:true)
                HStack {
                    Link("获取 LuLu",destination:URL(string:"https://objective-see.org/products/lulu.html")!)
                    Button("刷新配置") { m.refreshStatus() }
                    Spacer()
                    Button("开启自由联网") { m.offerFree() }.buttonStyle(PrimaryButtonStyle()).disabled(m.blocksQuit)
                }
            }
        }
    }
}

struct FreeBar:View {
    @ObservedObject var m:Model
    var body:some View {
        HStack(spacing:10) {
            let book = m.ledger.freeBook
            let ready = m.freeVerified
            if m.freeBusy { ProgressView().controlSize(.small) }
            else { Image(systemName:ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(ready ? teal : amber) }
            Text(m.freeStatus).lineLimit(1).font(.system(size:12,weight:.medium))
            Text("已禁止 \(m.freeCount) 项").hint()
            Spacer()
            if !m.authorized { Button("去授权") { m.openPermissionSettings() } }
            else if !m.freeSafe { Button("刷新核对") { m.refreshStatus() } }
            else if book?.draft != nil {
                Button("撤销更改") { m.discardFree() }.disabled(m.blocksQuit)
                Button("核对更改…") { _ = m.needsDecision(.stay) }.disabled(m.blocksQuit)
            }
            Button(book?.mode.title ?? "联网保护") { m.settings(.protection) }.buttonStyle(.link)
        }.padding(.horizontal,18).frame(height:44).background(cloud)
    }
}

extension FamilyRow {
    func freeLine(_ p:Program, family:Family?,ready:Bool) -> some View {
        let entries = family?.members ?? [p]
        let name = family?.title ?? p.displayName
        let blocked = m.freeBlocked(p)
        let denied = entries.filter(m.freeBlocked).count
        let partial = denied > 0 && denied < entries.count
        let locked = entries.contains(where:m.freeLocked)
        let busy = m.freeBusy || !m.canEdit || m.syncing
        let size = family?.total(m.speed) ?? m.speed[p.id] ?? Traffic()
        let use = family?.total(today) ?? today[p.id] ?? Traffic()
        let expanded = m.expanded.contains(group.id)
        let child = family == nil && group.hasApp
        let changed = m.ledger.freeBook?.draft != nil && entries.contains { item in
            m.freeBlocked(item) != (m.freeRule(item,installed:true)?.action == 0)
        }
        let status = m.readOnlyProfile ? "仅查看" : m.freePreparing ? "待开启" : !ready ? "待核对" : changed ? "待同步" : locked ? "已锁定" : partial ? "部分限制" : blocked ? "已禁止" : "默认允许"
        let active = entries.reduce(0) { $0 + (m.live[$1.id]?.count ?? 0) }
        let removed = blocked && !FileManager.default.fileExists(atPath:p.path)
        let detail = removed ? "程序已移除 · 可撤销旧规则" : m.tab == .live && family != nil ? "\(active) 个进程有连接" : p.purpose
        return HStack(spacing:10) {
            if child {
                VStack(alignment:.leading,spacing:2) {
                    Text(p.name).lineLimit(1).truncationMode(.middle)
                    Text(p.path).hint().lineLimit(1).truncationMode(.middle)
                }.padding(.leading,43).frame(maxWidth:.infinity,alignment:.leading).help(p.path)
            } else {
                identity(p,name,detail.isEmpty ? p.name : detail,expanded:expanded) { m.showDetails(group.id) }
            }
            if m.displaysCPU { CPUCell(m:m,entries:entries) }
            TrafficValues(speed:size,usage:use,scope:scope(p))
            HStack(spacing:7) {
                Text(status).font(.system(size:11.5)).foregroundStyle(blocked || changed || partial ? amber : secondaryInk).lineLimit(1)
                if m.readOnlyProfile || m.freePreparing {
                    Image(systemName:"eye").frame(width:32).foregroundStyle(secondaryInk)
                } else if partial && !locked && ready {
                    Menu {
                        Button("全部恢复"){m.changeFree(p,group:family,allow:true)}
                        Button("禁止主程序与推荐助手…"){m.changeFree(p,group:family,allow:false)}
                        Button("管理组件"){m.expanded.insert(group.id)}
                    } label:{ Image(systemName:"minus.circle.fill").foregroundStyle(amber) }
                        .menuIndicator(.hidden).frame(width:32).disabled(busy).accessibilityLabel("管理部分限制")
                } else if locked || (!p.identifiable && !blocked) || !ready {
                    Image(systemName:locked ? "lock.fill" : "questionmark.circle").frame(width:32).foregroundStyle(secondaryInk)
                        .help(locked ? "系统例外、锁定项及终端继承规则受到保护。" : "未核实身份或规则，仅统计。")
                } else {
                    Toggle("允许" + name + "联网",isOn:Binding(get:{ !blocked },set:{ m.changeFree(p,group:family,allow:$0) }))
                        .labelsHidden().toggleStyle(FlowSwitch()).controlSize(.small).tint(mint)
                        .disabled(busy).accessibilityValue(status)
                }
            }.frame(width:Columns.permission,alignment:.trailing)
            Menu {
                if m.freeView {
                    Button("联网诊断…") { m.diagnostics=DiagnosticRequest(program:p) }
                }
                if !locked && (p.identifiable || blocked) && ready {
                    if partial { Button("全部恢复…"){m.changeFree(p,group:family,allow:true)} }
                    Button(blocked ? "恢复联网" : "禁止联网") { m.changeFree(p,group:family,allow:blocked) }.disabled(busy)
                }
                if m.freeView && !locked && !removed && !StopTarget.protected(p,locks:m.locked) {
                    Button("禁止联网并结束进程",role:.destructive) { m.presentStop(p,group:family,block:true) }
                        .disabled(busy || !ready || m.ledger.freeBook?.draft != nil)
                    Button("结束进程…") { m.presentStop(p,group:family,block:false) }.disabled(busy)
                }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:p.path)]) }.disabled(!p.identifiable)
            } label:{ Image(systemName:"ellipsis.circle").foregroundStyle(secondaryInk) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width:Columns.menu).accessibilityLabel(name + "更多操作")
        }.padding(.horizontal,Columns.pad).frame(height:child ? 44 : 52).background(child || expanded ? blue.opacity(0.045) : .clear)
    }
    @ViewBuilder func freeRows(ready:Bool) -> some View {
        if let main = group.main, group.hasApp {
            freeLine(main,family:group,ready:ready)
            if m.expanded.contains(group.id) {
                PathInfo(m:m,program:main)
                if main.path == TerminalScope.executable {
                    Label(m.activeProfile?.terminal == "主程序及子进程" ? "终端命令 · SSH、curl 和脚本继承放行" : "命令按各自规则判断",systemImage:"terminal").hint().padding(.vertical,8)
                }
                if group.id.hasSuffix("/Safari.app"),let web=m.webService,!group.ids.contains(web.id) {
                    freeLine(web,family:nil,ready:ready)
                }
                ForEach(group.members.filter{$0.id != main.id}) { p in freeLine(p,family:nil,ready:ready) }
            }
        } else {
            ForEach(group.members) { p in
                freeLine(p,family:nil,ready:ready)
                if m.expanded.contains(group.id) { PathInfo(m:m,program:p) }
            }
        }
    }
}
