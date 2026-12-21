import SwiftUI

extension SavedProfile {
    var icon:String { dedicated ? "checkmark.shield.fill" : name == "Default" ? "desktopcomputer" : permitsUnknown ? "globe" : "folder.fill" }
    var color:Color { dedicated ? teal : name == "Default" ? secondaryInk : permitsUnknown ? .orange : blue }
    var permitsUnknown:Bool {
        let p = options
        return (p["passiveMode"] as? NSNumber)?.boolValue == true && (p["passiveModeAction"] as? NSNumber)?.intValue == 0 && rules["*"] == nil
    }
    var kind:String { dedicated ? "专用白名单" : name == "Default" ? "默认配置" : permitsUnknown ? "被动允许" : "LuLu 配置" }
}
@MainActor extension Model {
    var sortedProfiles:[SavedProfile] {
        profiles.items.sorted { a,b in
            if a.dedicated != b.dedicated { return a.dedicated }
            if (a.name == "Default") != (b.name == "Default") { return a.name == "Default" }
            return a.count == b.count ? a.name < b.name : a.count > b.count
        }
    }
    var readOnlyProfile:Bool { managing && offline && ledger.managedByThisInstallation == true }
    func refreshStatus() {
        if reviewing { notice = "正在核对当前配置…"; return }
        notice = "正在核对当前配置…"
        inspect()
    }
}
struct Tile:View {
    let icon:String
    let color:Color
    var size:CGFloat = 23
    var body:some View {
        Image(systemName:icon).font(.system(size:size*0.5,weight:.semibold)).foregroundStyle(.white)
            .frame(width:size,height:size).background(color.gradient,in:RoundedRectangle(cornerRadius:size*0.28,style:.continuous))
    }
}
struct PrefHeader<Accessory:View>:View {
    let icon:String
    let color:Color
    let heading:String
    let detail:String
    @ViewBuilder var accessory:()->Accessory
    var body:some View {
        HStack(spacing:15) {
            Tile(icon:icon,color:color,size:54)
            VStack(alignment:.leading,spacing:6) {
                Text(heading).font(.system(size:18,weight:.semibold)).lineLimit(2)
                Text(detail).hint().fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:3)
            accessory()
        }.padding(.horizontal,4)
    }
}

struct ProfilePicker:View {
    @ObservedObject var m:Model
    @State private var open = false
    var body:some View {
        let tone = m.rulesConfirmed ? teal : blue
        Button { open.toggle() } label:{
            HStack(spacing:6) {
                Image(systemName:m.rulesConfirmed ? "checkmark.shield.fill" : "square.3.layers.3d")
                Text(m.firewall.profile.isEmpty ? "配置管理" : m.profileTitle(m.firewall.profile))
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth:120)
                    .fixedSize(horizontal:false,vertical:true)
                Image(systemName:"chevron.down").font(.system(size:9,weight:.medium))
            }.font(.system(size:12,weight:.medium)).foregroundStyle(tone)
                .padding(.horizontal,10).frame(height:28).background(tone.opacity(0.09),in:RoundedRectangle(cornerRadius:7)).contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize(horizontal:true,vertical:true)
            .help("切换 LuLu 配置 · " + m.firewall.profile).accessibilityLabel("切换配置")
            .popover(isPresented:$open,arrowEdge:.bottom) {
                VStack(alignment:.leading,spacing:3) {
                    Text("切换配置").hint().padding(6)
                    ScrollView {
                        VStack(spacing:1) {
                            ForEach(m.sortedProfiles) { p in
                                let active = m.firewall.profile == p.name
                                MenuRow(icon:active ? "checkmark" : nil,title:m.profileTitle(p.name),value:active ? "查看规则" : "\(p.count) 条") {
                                    open = false
                                    if active { m.viewingRules = p } else { m.requestProfile(p) }
                                }.help(p.name)
                            }
                        }
                    }.frame(height:CGFloat(min(m.profiles.items.count,7))*33)
                    Divider()
                    MenuRow(icon:"square.3.layers.3d",title:"管理配置…") { open = false; m.settings(.profiles) }
                }.frame(width:254).padding(9).onAppear { m.inspect() }
            }
    }
}

struct ProfilePage:View {
    @ObservedObject var m:Model
    @State private var editing:SavedProfile?
    @State private var alias = ""
    @State private var more = false
    var body:some View {
        PrefHeader(icon:"square.3.layers.3d",color:blue,heading:"配置管理",detail:"仅「\(m.profileTitle(ManagedProfile.name))」支持在 FlowGuard 内编辑白名单。") {
            Button { m.refreshStatus() } label:{ Label(m.reviewing ? "正在刷新" : "刷新配置",systemImage:"arrow.clockwise") }.disabled(m.syncing || m.reviewing)
        }
        VStack(alignment:.leading,spacing:8) {
            Text("本机配置 · \(m.profiles.items.count)").font(.headline).padding(.leading,4)
            VStack(spacing:0) {
                if m.profiles.items.isEmpty {
                    Text(m.reviewing ? "正在读取配置…" : "没有可用配置，请先检查 LuLu。").hint().padding()
                }
                ForEach(m.sortedProfiles) { p in
                    if p.name != m.sortedProfiles.first?.name { Divider() }
                    row(p)
                }
            }.padding(.horizontal,16).panel()
            if !m.profiles.unreadable.isEmpty {
                Text("无法核实 " + m.profiles.unreadable.joined(separator:"、") + "，请在 LuLu 中检查。").hint(amber)
            }
        }
        HStack {
            Label("切换只改变当前配置，各配置的规则保持原样。",systemImage:"info.circle").hint(ink)
            Spacer()
            Button("了解更多") { more.toggle() }.buttonStyle(.link).popover(isPresented:$more) {
                Text("简称只保存在本机。切换会通过辅助功能操作 LuLu，确认前会核对锁定项。切到其他配置后暂停同步，切回专用配置后重新核对。").padding().frame(width:320)
            }
        }.padding(.horizontal,14)
        if !m.authorized {
            HStack { Text("切换需要辅助功能权限。").hint(amber); Spacer(); Button("去授权") { m.openPermissionSettings() } }
        }
    }
    func row(_ p:SavedProfile) -> some View {
        let label = m.profileTitle(p.name)
        return HStack(spacing:10) {
            Tile(icon:p.icon,color:p.color,size:36)
            VStack(alignment:.leading,spacing:3) {
                Text(label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(p.kind + (label == p.name ? "" : " · " + p.name)).hint().lineLimit(1).truncationMode(.middle)
            }.help(p.name)
            Button { editing = p; alias = label } label:{ Image(systemName:"pencil").frame(width:24,height:24).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(secondaryInk).help("编辑本机简称").accessibilityLabel("编辑" + p.name + "的简称")
            Spacer(minLength:4)
            Text("\(p.count) 条规则").hint().monospacedDigit()
            Button("查看规则") { m.viewingRules = p }.buttonStyle(.link).frame(width:92)
            Group {
                if p.name == m.firewall.profile { Text("使用中").chip(teal) }
                else { Button("切换") { m.requestProfile(p) }.disabled(m.syncing).accessibilityLabel("切换到" + p.name) }
            }.frame(width:64,alignment:.trailing)
        }.frame(height:62)
        .popover(isPresented:Binding(get:{editing?.id == p.id},set:{ if !$0 { editing = nil } })) {
            VStack(alignment:.leading,spacing:12) {
                Text("本机简称").font(.headline)
                TextField("留空恢复原名",text:$alias)
                Text("LuLu 中仍为「" + p.name + "」。").hint()
                HStack { Button("取消") { editing = nil }; Spacer(); Button("保存") { editing = nil; m.renameProfile(p.name,to:alias) }.keyboardShortcut(.defaultAction) }
            }.padding().frame(width:274)
        }
    }
}

struct ChangeSummary:View {
    let change:ProfileChange
    var body:some View {
        let target = change.target
        let missing = target.missing(change.selection)
        VStack(alignment:.leading,spacing:13) {
            Label("切换 LuLu 配置",systemImage:"square.3.layers.3d").font(.headline)
            Text(change.source.name + "   →   " + target.name).fontWeight(.medium).textSelection(.enabled)
            VStack(alignment:.leading,spacing:10) {
                LabeledContent("目标规则",value:"\(target.count) 条")
                LabeledContent("白名单编辑",value:target.dedicated ? "专用配置" : "仅查看")
                LabeledContent("终端放行",value:target.terminal)
                LabeledContent("锁定程序",value:"\(change.selection.locks.count - missing.count) / \(change.selection.locks.count) 项明确放行")
            }.padding(14).panel()
            if let issue = target.issue(change.selection) { Text(issue).hint(amber) }
            if !missing.isEmpty {
                Text("未单独放行 · " + missing.map { change.selection.apps[$0]?.name ?? URL(fileURLWithPath:$0).lastPathComponent }.joined(separator:"、"))
                    .hint(amber).lineLimit(3)
            }
            Text(target.permitsUnknown ? "未匹配规则的应用也可联网，可能增加流量。" :
                target.dedicated ? "按专用规则限制新连接。切换后重新核对，不导入规则。" :
                "新连接将遵循目标配置，可能被拦截或询问。专用白名单暂停同步。")
                .hint().fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct ChangeSheet:View {
    @ObservedObject var m:Model
    let change:ProfileChange
    var body:some View {
        VStack(spacing:20) {
            ChangeSummary(change:change)
            HStack {
                Button("取消") { m.profileChange = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if change.target.issue(change.selection) == nil {
                    Button("确认切换") { m.changeProfile(change) }.buttonStyle(.borderedProminent)
                } else {
                    Button("查看目标规则") { m.profileChange = nil; m.viewingRules = change.target }
                }
            }
        }.padding(24).frame(width:445).background(cloud)
    }
}

struct RulesSheet:View {
    let p:SavedProfile
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var body:some View {
        let entries = p.entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let rows = entries.filter { query.isEmpty || [$0.name,$0.path,$0.key].joined(separator:" ").localizedCaseInsensitiveContains(query) }
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(p.name).font(.title3.bold()).lineLimit(1)
                Text("\(rows.count) / \(entries.count) 条").hint()
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("搜索程序、路径或签名标识",text:$query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing:0) {
                    if rows.isEmpty { Text("没有匹配的规则").hint().padding() }
                    ForEach(rows.indices,id:\.self) { i in
                        let r = rows[i]
                        let p = Program(path:r.path,name:URL(fileURLWithPath:r.path).lastPathComponent)
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                                Text(r.path == "*" ? "其他应用" : p.isSystemTool && p.displayName != p.name ? p.displayName + " · " + p.name : r.name).fontWeight(.medium)
                                Text(r.path + "  ·  " + r.endpointAddr + "  " + r.endpointPort).hint().lineLimit(1).truncationMode(.middle)
                            }.help(r.path + "\n" + r.key).textSelection(.enabled)
                            Spacer()
                            if r.scope == 2 { Text("含子进程").chip(violet) }
                            Text(r.isDisabled == 1 ? "停用" : r.action == 1 ? "允许" : "拒绝").chip(r.isDisabled == 1 ? secondaryInk : r.action == 1 ? teal : danger)
                        }.padding(10)
                        Divider()
                    }
                }
            }.panel()
            Text("只读快照，显示 LuLu 已保存的规则。切换配置不会导入白名单。").hint()
        }.padding(22).frame(width:580,height:490).background(cloud)
    }
}
