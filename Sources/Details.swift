import SwiftUI
import AppKit

struct GuideLine:View {
    let number:String
    let title:String
    let text:String
    init(_ number:String,_ title:String,_ text:String) { self.number = number; self.title = title; self.text = text }
    var body:some View {
        HStack(alignment:.top,spacing:12) {
            Text(number).font(.system(size:12,weight:.bold,design:.rounded)).foregroundStyle(teal)
                .frame(width:24,height:24).background(teal.opacity(0.09),in:Circle())
            VStack(alignment:.leading,spacing:5) {
                Text(title).font(.system(size:14,weight:.semibold)).padding(.top,2)
                Text(text).font(.system(size:13)).foregroundStyle(secondaryInk).lineSpacing(3)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct Review: View {
    @State private var shortcutError = ""
    @State private var confirmShortcut = false
    func reviewTitle(_ rule:LuRule) -> String {
        let p = Program(path:rule.path,name:rule.name)
        if rule.scope == TerminalScope.tree { return "终端 Terminal（包括子进程）" }
        if p.bundle != nil && !p.isMain { return p.ownerName + " › " + rule.name }
        return p.name
    }
    @ObservedObject var m:Model
    var body:some View {
        let allowed = (m.ledger.manualExport?.rules ?? [:]).values.compactMap(\.first)
            .filter{$0.action == 1 && $0.type == 3}.sorted{$0.name < $1.name}
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Text("手动导入规则").font(.system(size:18,weight:.semibold))
                Spacer()
                Button("关闭") { m.showReview = false; m.notice = ""; m.inspect() }.keyboardShortcut(.cancelAction)
            }
            Text("已选 \(m.activeDraftCount) 组 · \(allowed.count) 条放行规则 · 10 项系统例外")
                .font(.system(size:14,weight:.semibold)).foregroundStyle(teal)
            if !allowed.isEmpty {
                ScrollView {
                    VStack(alignment:.leading,spacing:9) {
                        ForEach(allowed,id:\.key) { rule in
                            HStack {
                                Image(systemName:"checkmark.circle.fill").foregroundStyle(teal)
                                Text(reviewTitle(rule)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(rule.csInfo == nil ? "按路径 · 注意同路径替换" : "按签名身份").hint(rule.csInfo == nil ? amber : secondaryInk)
                            }.help(rule.path + "\n" + rule.key)
                        }
                    }
                }.frame(height:min(130,CGFloat(allowed.count)*29)).padding(12).background(cloud,in:RoundedRectangle(cornerRadius:9))
            }
            VStack(alignment:.leading,spacing:6) {
                Label("导入会替换当前配置的全部规则",systemImage:"exclamationmark.triangle.fill").font(.headline)
                Text(allowed.isEmpty ? "当前没有选择应用。导入后仅保留 10 项系统例外，浏览器和通讯软件都将受限。" : "仅在 LuLu 的「FlowGuard RC1」中导入。请勿向 Default 导入。").font(.system(size:13))
                Text("如需恢复，在 LuLu 的「配置文件 → 管理」中选择原配置。").font(.system(size:13))
            }.foregroundStyle(amber).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
                .padding(13).frame(maxWidth:.infinity,alignment:.leading).background(Color.orange.opacity(0.10),in:RoundedRectangle(cornerRadius:9))
            let issue = m.manualIssue
            Text("当前配置　" + (m.firewall.profile.isEmpty ? "未核实" : m.firewall.profile))
                .font(.headline).foregroundStyle(issue == nil ? teal : amber)
            if let issue {
                Text(issue)
                    .fixedSize(horizontal:false,vertical:true)
            } else {
                Text("点屏幕右上角 LuLu 图标 → 规则 → 导入…。在文件窗口选「桌面」或按 ⇧⌘D。" + (m.firewall.canStageFirstImport ? "导入即限制新连接。验证后改为被动拒绝、不创建规则。" : "导入后测试新连接。"))
                    .fixedSize(horizontal:false,vertical:true)
                if let shortcut = m.manualLink {
                    HStack {
                        Text("请选 " + shortcut.link.lastPathComponent).font(.headline).textSelection(.enabled)
                        Spacer()
                        Button("移除链接") { m.clearManualLink() }
                    }
                } else {
                    HStack {
                        Button("在桌面临时显示") { confirmShortcut = true }.buttonStyle(PrimaryButtonStyle())
                        Text("无需粘贴路径。也可将访达中的草稿拖进文件窗口。").hint()
                    }
                    .alert("在桌面创建 5 分钟的临时链接？",isPresented:$confirmShortcut) {
                        Button("取消",role:.cancel) {}
                        Button("创建链接") {
                            do {
                                guard let desk = FileManager.default.urls(for:.desktopDirectory,in:.userDomainMask).first else {
                                    throw FlowError.issue("找不到桌面。")
                                }
                                try m.makeManualLink(on:desk)
                                shortcutError = ""
                            } catch { shortcutError = error.localizedDescription }
                        }
                    } message: {
                        Text("需要桌面访问权限。云同步可能记录链接名称或目标路径。关闭此窗口或回读到规则后会移除链接，保留本机草稿。")
                    }
                }
                if !shortcutError.isEmpty { Text(shortcutError).hint(amber) }
                if m.notice == "已复制规则路径" { Text(m.notice).hint(teal) }
            }
            HStack {
                Button(m.firewall.version.isEmpty ? "LuLu 官网" : "打开 LuLu") { m.openLuLu() }
                Button("访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([m.rulesURL]) }
                Spacer()
                Button("重新检查") { m.inspect() }.disabled(m.reviewing)
                Button("复制导入路径") { m.copyPath() }.disabled(issue != nil)
            }.controlSize(.large)
        }.padding(25).frame(width:568).background(surface).foregroundStyle(ink)
    }
}
