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
                    Text(m.syncText + (m.firewall.profile.isEmpty ? "" : " · " + m.profileTitle(m.firewall.profile))).hint().lineLimit(2)
                }
                Spacer()
                Button { navigate(.live) } label:{ Image(systemName:"macwindow") }.buttonStyle(.plain).help("显示主窗口").accessibilityLabel("显示主窗口")
            }.padding(.horizontal,5)
            Divider()
            if m.managing && !m.wizard {
                Text("切换配置").hint().padding(.leading,6)
                ScrollView {
                    VStack(spacing:1) {
                        ForEach(m.sortedProfiles) { p in
                            let selected = p.name == m.firewall.profile
                            MenuRow(icon:selected ? "checkmark" : nil,title:m.profileTitle(p.name),value:"\(p.count) 条") {
                                select(p)
                            }.disabled(selected || m.syncing).help(p.name)
                        }
                    }
                }.frame(height:CGFloat(min(6,m.profiles.items.count))*33)
                if let message = m.error { Text(message).hint(amber).fixedSize(horizontal:false,vertical:true) }
                MenuRow(icon:"square.3.layers.3d",title:"管理配置…") { m.preferencesPage = .profiles; navigate(.setup) }
                Divider()
            }
            MenuRow(icon:"waveform.path.ecg",title:"联网监控",value:Traffic.show(m.rate.down) + "/s") { navigate(.live) }
            if m.managing {
                MenuRow(icon:"checkmark.shield",title:"联网保护") { m.preferencesPage = .protection; navigate(.setup) }
            } else {
                MenuRow(icon:"gearshape",title:"设置") { m.preferencesPage = .general; navigate(.setup) }
            }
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
