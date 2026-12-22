import SwiftUI

struct MenuCard:View {
    @ObservedObject var m:Model
    let select:(SavedProfile)->Void
    let navigate:(SectionTab)->Void
    @State private var expanded = false
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:32,height:32)
                VStack(alignment:.leading,spacing:3) {
                    Text("FlowGuard").font(.headline)
                    Text(m.activeLabel + " · " + m.briefStatus).hint().lineLimit(2)
                }
                Spacer()
                Button { navigate(.live) } label:{ Image(systemName:"macwindow") }.buttonStyle(.plain).help("显示主窗口").accessibilityLabel("显示主窗口")
            }.padding(.horizontal,5)
            Divider()
            HStack {
                Label(Traffic.show(m.rate.down)+"/s",systemImage:"arrow.down").foregroundStyle(teal)
                Spacer()
                Label(Traffic.show(m.rate.up)+"/s",systemImage:"arrow.up").foregroundStyle(blue)
            }.monospacedDigit().padding(.horizontal,6)
            MenuRow(icon:"waveform.path.ecg",title:"联网监控",value:Traffic.show(m.daily.values.reduce(Traffic(),+).total)) { navigate(.live) }
            if m.freeView || m.strictActive {
                MenuRow(icon:"list.bullet.rectangle",title:m.freeView ? "禁止名单":"允许名单",value:"\(m.freeView ? m.freeCount : m.strictCount) 项") {
                    navigate(.library);m.filter=m.freeView ? 5:1
                }
            }
            MenuRow(icon:"stethoscope",title:"异常诊断",value:m.attentionCount==0 ? "" : "\(m.attentionCount) 项") {
                navigate(.blocks);m.diagnosticPane=m.strictActive && m.pendingBlocks>0 ? 1 : 0
            }
            Divider()
            Text("切换模式").hint().padding(.leading,6)
            ModeItems(m:m){navigate(.live)}
            Divider()
            MenuRow(icon:"square.3.layers.3d",title:"配置管理…"){m.preferencesPage = .profiles; navigate(.setup)}
            MenuRow(icon:"gearshape",title:"设置"){m.preferencesPage = .general; navigate(.setup)}
            DisclosureGroup("今日 " + Traffic.show(m.daily.values.reduce(Traffic(),+).total),isExpanded:$expanded) {
                VStack(spacing:6) {
                    HStack { Text("上传"); Spacer(); Text(Traffic.show(m.rate.up) + "/s") }
                    HStack { Text("本次用量"); Spacer(); Text(Traffic.show(m.session.values.reduce(Traffic(),+).total)) }
                    let rows = Array(m.topRates.prefix(3))
                    ForEach(rows.indices,id:\.self) { i in
                        HStack {
                            Text(m.historyName(rows[i].id)).lineLimit(1)
                            Spacer()
                            Text(Traffic.show(rows[i].amount.total) + "/s").foregroundStyle(teal)
                        }
                    }
                    HStack {
                        Button("应用排行") { navigate(.history) }; Spacer()
                        Button("退出") { NSApp.terminate(nil) }.disabled(m.blocksQuit)
                    }
                }.padding(.vertical,6)
            }.padding(.horizontal,6).font(.system(size:12)).foregroundStyle(secondaryInk)
        }.padding(13).frame(width:306).background(.regularMaterial).foregroundStyle(ink)
    }
}
struct MenuRow:View {
    let icon:String?
    let title:String
    var value = ""
    let action:()->Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    var body:some View {
        Button(action:action) {
            HStack(spacing:8) {
                Group { if let icon { Image(systemName:icon).foregroundStyle(icon == "checkmark" ? blue : secondaryInk) } else { Color.clear } }.frame(width:17,height:16)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(value).hint().monospacedDigit()
            }.padding(.horizontal,6).frame(height:32).background(hover && enabled ? blue.opacity(0.12) : .clear,in:RoundedRectangle(cornerRadius:6)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.accessibilityLabel(title)
    }
}
