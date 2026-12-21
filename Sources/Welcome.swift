import AppKit
import SwiftUI

struct SetupSteps:View {
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            GuideLine("1","准备 LuLu","安装 LuLu 4.6.0，按系统提示启用网络扩展并允许过滤。已有配置无需手动修改。")
            GuideLine("2","选好必需应用","点「开启保护」，按本机建议勾选浏览器、通讯和远程工具。在应用管理可调整助手、锁定重要项。")
            GuideLine("3","确认开启","核对清单并授权辅助功能。FlowGuard 2.4 自动配置 LuLu、导入规则并核对。可随时点「恢复原配置」。")
        }
    }
}

struct Welcome: View {
    @ObservedObject var m:Model
    @State private var selection:UsageMode = .monitor
    @State private var steps = false
    var first:Bool { m.ledger.mode == nil }
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:11) {
                Image(systemName:"shield.lefthalf.filled").font(.system(size:24))
                    .foregroundStyle(.white).frame(width:46,height:46).background(teal,in:RoundedRectangle(cornerRadius:13))
                VStack(alignment:.leading,spacing:4) {
                    Text(steps ? "开启保护只需三步" : first ? "欢迎使用 FlowGuard" : "选择使用模式").font(.system(size:20,weight:.semibold))
                    Text(steps ? "进入应用管理后，你可以先挑选应用，再开启保护。" : "统计保存在本机，随时可以在设置中切换模式。").hint()
                }
            }
            if steps {
                SetupSteps().padding(16).panel()
                Label("若网络受限，在 LuLu 中切回原配置。请勿向 Default 导入。",systemImage:"exclamationmark.triangle.fill").hint(amber)
            } else {
                option(.monitor,"waveform.path.ecg","查看实时网速和用量排行，发现后台下载。无需 LuLu 或辅助功能权限。")
                option(.manage,"switch.2","指定哪些应用和组件可以联网。需要 LuLu 4.6.0，可选择自动同步或手动导入。")
                if m.managing && selection == .monitor {
                    Label("将停止自动同步。已有 LuLu 规则仍会生效，白名单草稿保留。",systemImage:"exclamationmark.triangle.fill").hint(amber)
                } else {
                    Label("确认开启保护前，现有防火墙规则保持不变。",systemImage:"lock.shield").hint(teal)
                }
            }
            Divider()
            HStack {
                if first {
                    Button("退出 FlowGuard") { NSApp.terminate(nil) }
                        .keyboardShortcut(.cancelAction)
                        .help("退出后不会保存模式，下次打开将再次显示向导。")
                } else {
                    Button("取消") { m.wizard = false }.keyboardShortcut(.cancelAction)
                }
                if steps { Button("上一步") { steps = false } }
                Spacer()
                Button(steps ? "进入应用管理" : selection == .manage ? "查看配置步骤" : "开始监控") {
                    if selection == .manage && !steps { steps = true }
                    else { m.chooseMode(selection) }
                }.keyboardShortcut(.defaultAction).buttonStyle(PrimaryButtonStyle())
            }
        }.padding(26).frame(width:552).background(cloud).foregroundStyle(ink).tint(.accentColor)
            .onAppear { selection = m.ledger.mode ?? .monitor }
    }
    func option(_ mode:UsageMode,_ icon:String,_ detail:String) -> some View {
        let active = selection == mode
        return Button { selection = mode } label:{
            HStack(alignment:.top,spacing:14) {
                Image(systemName:icon).font(.system(size:19)).foregroundStyle(active ? Color.accentColor : secondaryInk)
                    .frame(width:30,height:26)
                VStack(alignment:.leading,spacing:7) {
                    HStack {
                        Text(mode.title).font(.system(size:15,weight:.semibold))
                        if mode == .monitor { Text("推荐").chip(teal) }
                        Spacer()
                        Image(systemName:active ? "checkmark.circle.fill" : "circle").foregroundStyle(active ? Color.accentColor : secondaryInk)
                    }.frame(height:25)
                    Text(detail).font(.system(size:13)).foregroundStyle(secondaryInk).lineSpacing(3)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }.padding(16).panel().overlay(RoundedRectangle(cornerRadius:10).strokeBorder(active ? Color.accentColor : .clear,lineWidth:1.6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct Approval:View {
    @ObservedObject var m:Model
    let review:SyncReview
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Label("确认替换 FlowGuard RC1 的全部规则",systemImage:"exclamationmark.triangle.fill")
                .font(.title2.bold()).foregroundStyle(amber)
            Text("将保留 10 项系统例外，允许下列应用及组件。其余程序的新连接会被拒绝。请先确认远程工具、浏览器和通讯软件都已选中。")
                .fixedSize(horizontal:false,vertical:true)
            ScrollView {
                VStack(alignment:.leading,spacing:7) {
                    if let scope = review.scopeChange { Text(scope).foregroundStyle(amber) }
                    ForEach(Array(review.removed.enumerated()),id:\.offset) { _,name in
                        Text("撤销　" + name).foregroundStyle(danger)
                    }
                    if review.apps.isEmpty { Text("没有选中任何应用。").foregroundStyle(danger) }
                    ForEach(review.apps,id:\.key) { r in
                        let new = review.installed[r.key] == nil
                        Text((new ? "新增　" : "保留　") + r.name + (r.scope == TerminalScope.tree ? "（含所有命令）" : ""))
                            .fontWeight(.medium).foregroundStyle(new ? teal : ink)
                        Text(r.path).hint().textSelection(.enabled)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:210)
            HStack {
                Button("撤销本次修改，保留现有规则") { m.discardReview() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("确认同步",role:.destructive) { m.confirmReview(review) }
            }
        }.padding(24).frame(width:530).background(surface).foregroundStyle(ink)
    }
}
