import SwiftUI
import AppKit

private func adaptive(_ light:Int,_ dark:Int) -> Color {
    func rgb(_ hex:Int) -> NSColor {
        NSColor(srgbRed:CGFloat((hex >> 16) & 255)/255,green:CGFloat((hex >> 8) & 255)/255,
                blue:CGFloat(hex & 255)/255,alpha:1)
    }
    let a = rgb(light), b = rgb(dark)
    return Color(nsColor:NSColor(name:nil) { $0.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? b : a })
}
let teal = adaptive(0x007C67,0x51D8BD)
let mint = adaptive(0x10B981,0x39D8AC)
let blue = adaptive(0x076AE2,0x65ADFF)
let violet = adaptive(0x7452C4,0xBF9DFF)
let ink = adaptive(0x202024,0xF1F1F3)
let secondaryInk = adaptive(0x686870,0xB1B1BB)
let cloud = adaptive(0xF6F6F8,0x2C2C30)
let surface = adaptive(0xFFFFFF,0x242427)
let amber = adaptive(0x985805,0xFFBD58)
let danger = adaptive(0xBB3B42,0xFF878B)
let edgeColor = ink.opacity(0.115)

extension View {
    func panel() -> some View {
        background(surface,in:RoundedRectangle(cornerRadius:10,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:10,style:.continuous).strokeBorder(edgeColor))
            .shadow(color:Color.black.opacity(0.022),radius:3,y:1)
    }
    func hint(_ color:Color = secondaryInk) -> some View {
        font(.system(size:12,weight:.regular)).foregroundStyle(color)
    }
    func chip(_ color:Color) -> some View {
        font(.system(size:11.5,weight:.medium)).lineLimit(1).foregroundStyle(color)
            .padding(.horizontal,9).padding(.vertical,5).background(color.opacity(0.09),in:Capsule())
    }
}
struct PrimaryButtonStyle:ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:13,weight:.semibold)).padding(.horizontal,14).frame(height:32)
            .foregroundStyle(.white).background(Color.accentColor,in:RoundedRectangle(cornerRadius:8))
            .opacity(enabled ? configuration.isPressed ? 0.7 : 1 : 0.47).contentShape(Rectangle())
    }
}
// Keep enabled and disabled positions distinct even in a non-key window.
struct FlowSwitch:ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration:Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule().fill(configuration.isOn ? Color.accentColor : secondaryInk.opacity(0.29))
                .overlay(alignment:configuration.isOn ? .trailing : .leading) {
                    Circle().fill(Color.white).padding(2.2)
                        .shadow(color:.black.opacity(0.18),radius:1,y:1)
                }.frame(width:30,height:18)
                .animation(reduceMotion ? nil : .easeOut(duration:0.14),value:configuration.isOn)
                .opacity(enabled ? 1 : 0.62).frame(width:32,height:27).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityRepresentation { Toggle(isOn:configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

struct Dashboard: View {
    @ObservedObject var m:Model
    @State private var sidebarHidden = false
    @State private var overlayOpen = false
    @FocusState private var searching:Bool
    private var listing:Bool { m.tab == .live || m.tab == .library }
    var body:some View {
        GeometryReader { geo in
            let compact = geo.size.width < 955
            let pinned = !compact && !sidebarHidden
            HStack(spacing:0) {
                if pinned { Sidebar(m:m); Divider() }
                VStack(spacing:0) {
                    toolbar(compact:compact,pinned:pinned)
                    Divider()
                    messages
                    switch m.tab {
                    case .live:
                        Overview(m:m)
                        if !m.fault.isEmpty {
                            Label(m.fault,systemImage:"exclamationmark.triangle").hint(amber).padding(.horizontal,18)
                        } else if let item = m.featuredIncident {
                            HealthBanner(m:m,record:item).padding(.horizontal,18)
                        } else if let first = m.alerts.first, m.ledger.healthAlerts != false, (m.health.muted[first.id] ?? 0) <= Date().timeIntervalSince1970 {
                            AlertLine(m:m,first:first).padding(.horizontal,18)
                        }
                        Programs(m:m)
                    case .library: Programs(m:m)
                    case .blocks: DiagnosisPage(m:m)
                    case .history: History(m:m)
                    case .setup: Setup(m:m)
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(surface)
            }
            .overlay(alignment:.leading) {
                if compact && overlayOpen {
                    ZStack(alignment:.leading) {
                        Color.black.opacity(0.12).onTapGesture { overlayOpen = false }
                        Sidebar(m:m,close:{ overlayOpen = false }).background(cloud).shadow(radius:8)
                    }
                }
            }.onChange(of:compact) { _,_ in overlayOpen = false }
        }
        .frame(minWidth:810,minHeight:610)
        .ignoresSafeArea(.container,edges:.top)
        .foregroundStyle(ink)
        // A non-dismissible window sheet can defer a system Quit event before
        // it reaches the app delegate. Keep onboarding inside the main window.
        .disabled(m.wizard)
        .accessibilityHidden(m.wizard)
        .overlay {
            if m.wizard {
                ZStack {
                    Color.black.opacity(0.28).ignoresSafeArea()
                    Welcome(m:m)
                        .clipShape(RoundedRectangle(cornerRadius:18,style:.continuous))
                        .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(edgeColor))
                        .shadow(color:.black.opacity(0.18),radius:26,y:10)
                }
            }
        }
        .sheet(item:$m.transitionPrompt) { item in DecisionSheet(m:m,item:item).interactiveDismissDisabled() }
        .sheet(item:$m.freeSetup) { setup in FreeSetupSheet(m:m,setup:setup) }
        .sheet(item:$m.freeReview) { change in FreeReviewSheet(m:m,change:change) }
        .sheet(item:$m.serviceChange) { change in ServiceDialog(m:m,change:change) }
        .sheet(item:$m.profileChange) { change in ChangeSheet(m:m,change:change) }
        .sheet(item:$m.viewingRules) { profile in RulesSheet(p:profile) }
        .sheet(item:$m.stopRequest) { request in StopSheet(m:m,request:request) }
        .sheet(item:$m.diagnostics) { request in DiagnosticSheet(m:m,request:request) }
        .sheet(item:$m.sharingOffer) { offer in SharingSheet(m:m,offer:offer) }
        .sheet(isPresented:$m.setupDialog) { ProtectionSheet(m:m) }
        .sheet(isPresented:$m.showReview) { Review(m:m) }
        .sheet(item:$m.pendingReview) { item in Approval(m:m,review:item).interactiveDismissDisabled() }
        .alert("此程序没有可核验的签名身份",isPresented:Binding(
            get:{m.pathConsent != nil},set:{ _ in })) {
            Button("取消（推荐）",role:.cancel) { m.finishConsent(false) }
            Button("仅按此路径放行") { m.finishConsent(true) }
        } message: { Text("按路径放行时，替换该位置的程序也可能联网。\n" + (m.pathConsent?.path ?? "")) }
        .alert("FlowGuard 2.8.1",isPresented:Binding(get:{m.error != nil},set:{ if !$0 { m.error = nil } })) {
            Button("知道了") { m.error = nil }
        } message:{ Text(m.error ?? "") }
    }
    func tool(_ title:String,_ icon:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:15)).frame(width:27,height:27).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(secondaryInk).help(title).accessibilityLabel(title)
    }
    @State private var help = false
    func toolbar(compact:Bool,pinned:Bool) -> some View {
        HStack(spacing:9) {
            tool("显示或隐藏侧边栏","sidebar.left") {
                if compact { overlayOpen.toggle() } else { sidebarHidden.toggle() }
            }.keyboardShortcut("s",modifiers:[.control,.command])
            Text(m.tab.rawValue).font(.system(size:16,weight:.semibold)).fixedSize()
            if m.validState { ProfilePicker(m:m).padding(.leading,5) }
            Spacer(minLength:2)
            if listing {
                if m.managing {
                    if m.freeView || m.strictActive { tool("联网诊断","stethoscope") { m.diagnostics = DiagnosticRequest() }.disabled(!m.canEdit || m.waiting) }
                    if !m.readOnlyProfile && !m.freePreparing { tool("添加应用","plus") { m.addProgram() }.disabled(!m.canEdit || m.waiting) }
                    Divider().frame(height:18).padding(.horizontal,2)
                }
                HStack(spacing:6) {
                    Image(systemName:"magnifyingglass").font(.system(size:12)).foregroundStyle(secondaryInk)
                    TextField("搜索应用、服务或 PID",text:$m.query).textFieldStyle(.plain).font(.system(size:12))
                        .focused($searching).onExitCommand { m.query = ""; searching = false }
                    if !m.query.isEmpty {
                        Button { m.query = "" } label:{ Image(systemName:"xmark.circle.fill").foregroundStyle(secondaryInk) }
                            .buttonStyle(.plain).accessibilityLabel("清除搜索")
                    }
                }.padding(.horizontal,9).frame(width:211,height:28).background(cloud,in:RoundedRectangle(cornerRadius:7))
                    .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(searching ? Color.accentColor : edgeColor))
                    .background(Button("搜索"){ searching = true }.keyboardShortcut("f").hidden())
            } else if m.tab == .setup {
                tool("使用帮助","questionmark.circle") { help.toggle() }.popover(isPresented:$help) { HelpContent().frame(width:355).padding(6) }
            }
        }.frame(height:55).padding(.leading,pinned ? 19 : 84).padding(.trailing,18)
    }

    @ViewBuilder var messages:some View {
        if m.tab != .blocks, let item = m.featuredService {
            HStack(spacing:10) {
                Label(item.title + "被拦截",systemImage:"exclamationmark.triangle.fill").fontWeight(.medium)
                Text(m.originSummary(item) ?? item.impact).lineLimit(1)
                Spacer()
                Button("查看并放行…") { m.viewBlock(item) }.buttonStyle(.link)
                Button { m.dismissReminder(item) } label:{ Image(systemName:"xmark") }.buttonStyle(.plain).help("本次运行不再提醒此服务")
            }.font(.system(size:12)).foregroundStyle(amber).padding(10).background(amber.opacity(0.09))
        }
        if !m.validState {
            HStack {
                Label("本地数据只读，统计和同步已暂停。",systemImage:"exclamationmark.triangle.fill").hint(amber)
                Spacer()
                Button("恢复设置") { m.switchTo(.setup) }
            }.padding(10)
        }
        if !m.cleanupWarning.isEmpty { Text(m.cleanupWarning).hint(amber).padding(8) }
        if !m.notice.isEmpty && !m.showReview {
            HStack { Text(m.notice).hint(ink); Spacer()
                Button { m.notice = "" } label:{ Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("关闭提示")
            }.padding(9).background(blue.opacity(0.07))
        }
    }
}

struct SidebarGlass:NSViewRepresentable {
    func makeNSView(context:Context) -> NSVisualEffectView {
        let glass = NSVisualEffectView()
        glass.material = .sidebar
        glass.blendingMode = .behindWindow
        glass.state = .active
        return glass
    }
    func updateNSView(_ nsView:NSVisualEffectView,context:Context) {}
}
struct Sidebar:View {
    @ObservedObject var m:Model
    var close:(()->Void)? = nil
    func destination(_ item:SectionTab) -> some View {
        let active = m.tab == item
        return Button { close?(); m.switchTo(item) } label:{
            HStack(spacing:10) {
                Image(systemName:item.icon).font(.system(size:15)).foregroundStyle(Color.accentColor).frame(width:18)
                Text(item.rawValue)
                Spacer(minLength:0)
                if item == .blocks && m.attentionCount > 0 { Text(String(m.attentionCount)).chip(amber) }
            }.font(.system(size:13,weight:active ? .semibold : .regular))
            .foregroundStyle(active ? blue : ink).padding(.horizontal,10).frame(height:34)
            .background(active ? Color.accentColor.opacity(0.13) : .clear,in:RoundedRectangle(cornerRadius:7)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
    var body:some View {
        VStack(alignment:.leading,spacing:2) {
            HStack {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:32,height:32)
                Text("FlowGuard").font(.system(size:15,weight:.semibold))
                Spacer()
                if let close { Button("收起",action:close).buttonStyle(.link).font(.caption) }
            }.padding(.horizontal,10).padding(.top,60).padding(.bottom,18)
            destination(.live)
            destination(.library); destination(.blocks)
            destination(.history)
            Spacer()
            HStack(spacing:10) {
                Image(systemName:m.costly ? "personalhotspot" : "wifi").foregroundStyle(secondaryInk).frame(width:18)
                VStack(alignment:.leading,spacing:3) {
                    Text(m.net).font(.system(size:12.5,weight:.semibold)).lineLimit(1)
                    Text(m.constrained ? "低数据模式已开启" : "低数据模式已关闭").font(.system(size:11)).foregroundStyle(secondaryInk)
                }
            }.padding(10).help("网络类型由 macOS 识别。更换网络不会切换防火墙配置。")
            Divider().padding(.horizontal,8).padding(.vertical,7)
            destination(.setup)
        }.padding(.horizontal,11).padding(.bottom,12).frame(width:193).frame(maxHeight:.infinity)
            .background(SidebarGlass())
    }
}

struct Trace: View {
    let values:[Int64]
    let color:Color
    var body:some View {
        Canvas { ctx,size in
            let peak = Double(max(1,values.max() ?? 0))
            var path = Path()
            for i in 0..<45 {
                let j = i - 45 + values.count
                let v = j >= 0 ? Double(values[j]) / peak : 0
                let pt = CGPoint(x:size.width * CGFloat(i) / 44, y:(size.height-4)*CGFloat(1-v)+2)
                if i == 0 { path.move(to:pt) } else { path.addLine(to:pt) }
            }
            ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:1.65,lineJoin:.round))
            path.addLine(to:CGPoint(x:size.width,y:size.height))
            path.addLine(to:CGPoint(x:0,y:size.height)); path.closeSubpath()
            ctx.fill(path,with:.linearGradient(Gradient(colors:[color.opacity(0.2),color.opacity(0.015)]),startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
        }.frame(height:23).accessibilityHidden(true)
    }
}
struct Overview: View {
    @ObservedObject var m:Model
    func metric(_ title:String,_ icon:String,_ color:Color,_ value:Int64,_ points:[Int64]? = nil) -> some View {
        let missing = points != nil && (m.lastRead == nil || !m.fault.isEmpty)
        let parts = Traffic.show(value).split(separator:" ")
        return VStack(alignment:.leading,spacing:4) {
            HStack(spacing:5) {
                if !icon.isEmpty { Image(systemName:icon).foregroundStyle(color) }
                Text(title)
            }.hint()
            HStack(alignment:.lastTextBaseline,spacing:4) {
                Text(missing ? "—" : String(parts.first ?? "0")).font(.system(size:23,weight:.semibold)).monospacedDigit()
                if !missing {
                    Text(parts.dropFirst().joined() + (points == nil ? "" : "/s")).hint()
                }
                if let points {
                    Trace(values:points,color:color).frame(maxWidth:82).padding(.leading,7)
                        .alignmentGuide(.lastTextBaseline) { $0[.bottom] }
                }
            }.lineLimit(1).minimumScaleFactor(0.76)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,18)
    }
    var body:some View {
        HStack(spacing:0) {
            metric("下载","arrow.down",teal,m.rate.down,m.graph.map(\.down))
            Divider().frame(height:47)
            metric("上传","arrow.up",blue,m.rate.up,m.graph.map(\.up))
            Divider().frame(height:47)
            metric("今日用量","",ink,m.daily.values.reduce(Traffic(),+).total)
            Divider().frame(height:47)
            metric("本月用量","",ink,m.month.values.reduce(Traffic(),+).total)
        }.frame(height:85)
    }
}

struct AlertLine:View {
    @ObservedObject var m:Model
    let first:Program
    @State private var details = false
    var body:some View {
        HStack(spacing:8) {
            Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(amber)
            Text(m.freeActive ? "已禁止新连接，仍在传输" : m.strictActive ? "未放行，仍在传输" : "高流量提醒").font(.system(size:12,weight:.semibold))
            Text(first.displayName + "  " + Traffic.show(m.speed[first.id]?.total ?? 0) + "/s")
                .hint(amber).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:0)
            Button("查看原因  ›") { details = true }.buttonStyle(.plain).foregroundStyle(amber).font(.system(size:12,weight:.medium)).popover(isPresented:$details,arrowEdge:.bottom) {
                VStack(alignment:.leading,spacing:11) {
                    Text(m.freeActive || m.strictActive ? "仍有流量的进程" : "传输较多的进程").font(.headline)
                    Text(m.freeActive || m.strictActive ? "关闭开关只限制新连接。已有连接或共享服务可能继续传输，可退出相关应用后再检查。" : "进程下载与上传合计达到 1 MB/s 时提醒。仅提示，不限制联网。")
                        .hint().fixedSize(horizontal:false,vertical:true)
                    ScrollView {
                        ForEach(m.alerts,id:\.id) { p in
                            HStack { Text(p.displayName).lineLimit(1); Spacer(); Text(Traffic.show(m.speed[p.id]?.total ?? 0) + "/s").monospacedDigit() }.help(p.path)
                        }
                    }.frame(height:min(145,CGFloat(m.alerts.count)*25))
                    HStack {
                        Button("查看进程") { m.filter = 6; m.query = ""; details = false }
                        if m.strictActive || m.freeActive { Button("联网诊断") { details = false; m.diagnostics = DiagnosticRequest(program:first) } }
                    }
                }.padding(18).frame(width:345)
            }
            Button { m.ignoredTraffic.formUnion(m.alerts.map(\.id)) } label:{ Image(systemName:"xmark") }
                .buttonStyle(.plain).help("忽略本次连续传输，停止后再次传输会重新提醒")
        }.padding(.horizontal,12).padding(.vertical,8)
            .background(amber.opacity(0.09),in:RoundedRectangle(cornerRadius:10))
    }
}
@MainActor final class Icons {
    static let shared = Icons()
    let cache = NSCache<NSString,NSImage>()
    func get(_ p:Program) -> NSImage {
        let path = p.bundle ?? p.path, key = path as NSString
        if let image = cache.object(forKey:key) { return image }
        let img = NSWorkspace.shared.icon(forFile:path)
        img.size = NSSize(width:30,height:30)
        cache.setObject(img,forKey:key)
        return img
    }
}

enum Columns {
    static let cpu:CGFloat = 61
    static let rate:CGFloat = 91, usage:CGFloat = 92, permission:CGFloat = 112
    static let scope:CGFloat = 163, menu:CGFloat = 24, gap:CGFloat = 10, pad:CGFloat = 18
}

struct Programs:View {
    @ObservedObject var m:Model
    @State private var order = [String:Int]()
    var live:Bool { m.tab == .live }

    func header(_ key:ProgramSort.Column,width:CGFloat? = nil) -> some View {
        let chosen = m.listSort.column == key
        return Button {
            order.removeAll()
            m.sortBy(key)
        } label:{
            HStack(spacing:4) {
                Text(key.rawValue)
                if chosen {
                    Image(systemName:m.listSort.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size:9,weight:.semibold))
                }
            }.frame(width:width,alignment:.trailing).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(chosen ? (m.listSort.ascending ? "升序" : "降序") : "未排序")
    }

    func filters(count:Int) -> some View {
        HStack(spacing:8) {
            Picker("筛选",selection:$m.filter) {
                Text("全部").tag(0)
                if live {
                    Text("正在传输").tag(4)
                    Text("后台服务").tag(2)
                    Text("高流量").tag(10)
                    if m.filter == 7 { Text("异常记录").tag(7) }
                    if m.filter == 6 { Text("仍有流量").tag(6) }
                } else {
                    Text("后台服务").tag(2)
                    Text("含组件").tag(8)
                    Text("运行中").tag(9)
                    if m.managing { Text("最近添加").tag(3) }
                }
                if m.freeView || m.strictActive {
                    Text(m.freeView ? "已禁止" : "未放行").tag(5)
                    if !live { Text("已允许").tag(1) }
                }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            Spacer(minLength:0)
            if !live && m.managing {
                if m.indexing { ProgressView().controlSize(.small) }
                else {
                    Button { m.refreshCatalog(); m.notice = "正在重新扫描应用…" } label:{
                        Image(systemName:"arrow.clockwise").frame(width:20,height:20).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("刷新应用列表").accessibilityLabel("刷新应用列表")
                }
            }
            Text(live ? (m.filter == 7 ? "保留最近 10 分钟" : m.query.isEmpty ? "每 2 秒更新" : "含未联网应用") : m.filter == 3 ? "本次新发现及手动添加" : m.managing ? "自动发现新应用" : "仅显示活跃进程")
                .hint().lineLimit(1).help(live ? "点击列标题排序，指针在列表内时暂停自动排序。" : m.applicationHint)
        }.padding(.horizontal,Columns.pad).frame(height:51)
    }
    var headings:some View {
        HStack(spacing:Columns.gap) {
            header(.name).padding(.leading,22).frame(maxWidth:.infinity,alignment:.leading)
            if live {
                if m.displaysCPU { header(.cpu,width:Columns.cpu) }
                header(.download,width:Columns.rate)
                header(.upload,width:Columns.rate)
            } else {
                Text("联网组件").frame(width:Columns.scope,alignment:.leading)
            }
            header(.today,width:Columns.usage)
            if m.managing { Text(m.freePreparing || m.readOnlyProfile ? "当前策略" : m.freeDraftStrict ? "白名单草稿" : "联网权限").frame(width:Columns.permission,alignment:.trailing) }
            Color.clear.frame(width:Columns.menu)
        }.font(.system(size:11.5)).foregroundStyle(secondaryInk)
            .padding(.horizontal,Columns.pad).frame(height:29).background(cloud)
            .overlay(alignment:.top){ Divider() }.overlay(alignment:.bottom){ Divider() }
    }
    var empty:some View {
        VStack(spacing:10) {
            Image(systemName:m.indexing ? "clock" : "magnifyingglass").font(.system(size:23)).foregroundStyle(secondaryInk)
            Text(m.indexing ? "正在识别应用…" : m.filter == 6 && m.query.isEmpty ?
                 (m.managing && !m.freeView && !m.rulesConfirmed ? "核对规则后可查看异常传输" : "当前没有需要关注的传输") : "没有符合条件的应用").font(.headline)
            if m.filter != 0 || !m.query.isEmpty { Button("查看全部") { m.query = ""; m.filter = 0 } }
            else if m.managing && live { Button("管理应用") { m.switchTo(.library) } }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    var body:some View {
        let history = live && m.filter == 7
        let records = live ? m.healthRows : []
        let sorted = history ? [] : m.visible()
        let ready = m.freeView && m.freeSafe
        let items = order.isEmpty ? sorted : sorted.sorted { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
        let today = m.daily
        VStack(spacing:0) {
            filters(count:records.count)
            if history {
                if !m.healthIssue.isEmpty { Text(m.healthIssue).hint(amber) }
                if records.isEmpty {
                    VStack(spacing:10) {
                        Text(m.query.isEmpty ? "近期未检测到异常" : "没有匹配的异常记录").font(.headline)
                        if !m.query.isEmpty { Button("清除搜索") { m.query = "" } }
                        else { Button("查看全部") { m.filter = 0 } }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(records) { item in HealthDetails(m:m,record:item) }
                        }
                    }.frame(maxHeight:.infinity).id([m.query,m.healthDetail ?? ""])
                }
            } else {
                headings
                if items.isEmpty { empty }
                else {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(items) { group in
                                VStack(spacing:0) {
                                if m.freeView || m.freePreparing || m.readOnlyProfile { FamilyRow(m:m,group:group,today:today).freeRows(ready:ready) }
                                else { FamilyRow(m:m,group:group,today:today) }
                                if live && m.expanded.contains(group.id) {
                                    ForEach(m.incidents.filter { group.ids.contains($0.id) }) { item in
                                        HealthDetails(m:m,record:item)
                                    }
                                }
                                Divider().padding(.leading,82).padding(.trailing,18)
                                }.id(group.id)
                            }
                        }
                    }.frame(maxHeight:.infinity)
                    .onHover { inside in
                        if inside && live {
                            order = Dictionary(uniqueKeysWithValues:items.enumerated().map { ($1.id,$0) })
                        } else { order = [:] }
                    }
                    .id(String(m.filter) + m.tab.rawValue + m.query)
                }
            }
            Divider()
            if m.freeDraftStrict {
                HStack {
                    Label("严格白名单草稿 · 自由联网仍在生效",systemImage:"doc.text").hint(amber)
                    Spacer()
                    Button("返回自由联网") { m.freeDraftStrict=false; m.switchTo(.live) }
                    Button("核对并开启…") { m.presentSetup() }.buttonStyle(PrimaryButtonStyle()).disabled(!m.canEdit || m.blocksQuit)
                }.padding(.horizontal,18).frame(height:44).background(cloud)
            }
            else if m.freeView { FreeBar(m:m) }
            else if m.needsLuLuGuide {
                HStack {
                    Text(m.firewall.version.isEmpty ? "正在监控流量。安装 LuLu 后可限制联网。" : "正在监控流量。请完成联网保护设置。").hint()
                    Spacer()
                    Button("继续设置") { m.settings(.protection) }.buttonStyle(PrimaryButtonStyle())
                }.padding(.horizontal,18).frame(height:50).background(cloud)
            }
            else if m.freePreparing {
                HStack { Text("尚未启用自由联网，当前防火墙保持原状。").hint(); Spacer()
                    Button("开启自由联网") { m.offerFree() }.buttonStyle(PrimaryButtonStyle())
                }.padding(.horizontal,18).frame(height:50).background(cloud)
            }
            else if m.readOnlyProfile {
                HStack {
                    Label("其他配置只读 · 已暂停同步",systemImage:"eye").hint()
                    Spacer()
                    if let p = m.activeProfile { Button("查看规则") { m.viewingRules = p }.buttonStyle(.link) }
                    if let p = m.profiles.items.first(where:{$0.dedicated}) { Button("切回专用配置") { m.requestProfile(p) }.disabled(m.syncing) }
                }.padding(.horizontal,18).frame(height:42).background(cloud)
            }
            else if m.managing { ActionBar(count:items.count,m:m) }
            else {
                HStack {
                    Label("仅监控 · 保持原防火墙规则",systemImage:"info.circle").hint()
                    Spacer()
                    Text("\(items.count) 项").hint()
                    Button("切换模式…") { m.wizard = true }.buttonStyle(.link)
                }.font(.system(size:12)).padding(.horizontal,18).frame(height:34).background(cloud)
            }
        }
        .onChange(of:m.tab) { _,_ in order = [:] }
        .onChange(of:m.filter) { _,_ in order = [:]; m.expanded.removeAll() }
        .onChange(of:m.query) { _,_ in order = [:] }
    }
}

struct ActionBar:View {
    let count:Int
    @ObservedObject var m:Model
    @State private var clear = false
    var body:some View {
        HStack(spacing:10) {
            if m.syncing { ProgressView().controlSize(.small) }
            else if m.pausedForFocus { Image(systemName:"pause.circle.fill").foregroundStyle(amber) }
            else if m.waiting || (m.automatic && m.dirty && m.syncError.isEmpty) {
                Image(systemName:"clock.fill").foregroundStyle(amber)
            } else {
                Image(systemName:m.canShowOK ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(m.canShowOK ? teal : amber)
            }
            VStack(alignment:.leading,spacing:3) {
                HStack(spacing:9) {
                    Text(m.syncText).lineLimit(1).foregroundStyle(m.canShowOK ? secondaryInk : ink)
                    if m.automatic && !m.offline {
                        Text("·   " + m.syncMode.title).lineLimit(1).foregroundStyle(secondaryInk)
                    }
                }
                if !m.canShowOK {
                    Text(m.syncDetail).hint(m.waiting || m.syncing ? secondaryInk : amber)
                        .lineLimit(2).fixedSize(horizontal:false,vertical:true)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).help(m.syncDetail)
            Text("\(count) 项").foregroundStyle(secondaryInk).monospacedDigit()
            if !m.syncing && !m.waiting {
                if m.offline {
                    Button("开启保护") { m.presentSetup() }.buttonStyle(.borderedProminent).disabled(!m.canEdit || m.blocksQuit)
                } else if m.canReturn && !m.automatic && m.firewall.validationIssue != nil {
                    Button("继续配置") { m.presentSetup() }.disabled(!m.canEdit)
                } else if !m.automatic {
                    Button(m.preparing ? "检查中…" : "生成规则") { m.generate() }.disabled(!m.canEdit)
                } else if !m.authorized {
                    Button("去授权") { m.openPermissionSettings() }.buttonStyle(.borderedProminent)
                } else if !m.canShowOK && !m.pausedForFocus {
                    Button(m.applyTitle) { m.queueSync(immediate:true) }
                        .buttonStyle(.borderedProminent).disabled(!m.canEdit)
                }
            }
            Button { m.settings(.protection) } label:{
                HStack(spacing:4) { Text("保护详情"); Image(systemName:"chevron.right").font(.caption2) }
            }.buttonStyle(.plain).foregroundStyle(secondaryInk)
            Menu {
                if m.canReturn {
                    Button("恢复原配置…") { m.presentSetup(restore:true) }.disabled(!m.canEdit || m.blocksQuit)
                }
                if !m.automatic { Button("手动生成规则…") { m.generate() }.disabled(!m.canEdit) }
                if m.automatic {
                    Picker("同步模式",selection:Binding(get:{ m.syncMode },set:{ m.selectSyncMode($0) })) {
                        ForEach(SyncMode.allCases,id:\.self) { mode in Text(mode.title).tag(mode) }
                    }.disabled(!m.canEdit || m.syncing)
                }
                Button("同步设置") { m.settings(.protection) }
                Button("重新核对规则") { m.refreshStatus() }.disabled(m.syncing || m.waiting)
                Divider()
                Button("关闭所有可选应用的联网权限…",role:.destructive) { clear = true }
                    .disabled(!m.canEdit || m.ledger.allowed.count <= m.locked.count)
            } label:{ Image(systemName:"ellipsis.circle").font(.system(size:14)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作，包括恢复原配置")
        }.font(.system(size:11.5)).padding(.vertical,m.canShowOK ? 7 : 10)
            .padding(.horizontal,Columns.pad).frame(minHeight:33).background(cloud)
        .confirmationDialog("关闭所有可选应用的联网权限？",isPresented:$clear) {
            Button("关闭可选应用",role:.destructive) { m.resetDraft() }
            Button("取消",role:.cancel) {}
        } message:{
            Text("保留已锁定的应用和系统例外。" + (m.offline ? "仅更新本地选择。" : m.autoApply ? "将自动同步到「FlowGuard RC1」。" : m.automatic ? "点击「应用更改」后生效。" : "手动导入后生效。"))
        }
    }
}
