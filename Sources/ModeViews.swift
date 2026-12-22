import SwiftUI

@MainActor extension Model {
    var applicationHint:String {
        if !managing { return "轻量监控只显示活跃进程。展开可查看进程详情，现有联网规则保持不变。" }
        if freeDraftStrict { return "正在编辑严格白名单草稿。确认启用前，仍按自由联网规则执行。" }
        if freeView { return freeSafe ? "新应用默认允许联网。关闭开关后，已禁止的程序无法新建连接。" : "当前自由联网规则待核对。请在配置管理中查看实际规则。" }
        if strictActive { return strictReady ? "新应用默认不放行。开启开关可加入白名单，锁定项会保留。" : "请先核对严格白名单的规则与策略。" }
        if readOnlyProfile { return "当前配置仅供查看。新应用的联网权限由 LuLu 决定。" }
        return "准备中的更改只保存在本机，启用后才会生效。"
    }

    // A monitor-only preview has no policy metadata, so it cannot be selected or imported.
    var monitorCopies:[SavedProfile] {
        guard !managing, validState else { return [] }
        var copies=[SavedProfile]()
        if let book=ledger.freeBook {
            copies.append(SavedProfile(name:"自由联网 · 上次核对",rules:book.installed,preferences:Data()))
        }
        if let rules=ledger.lastRules {
            copies.append(SavedProfile(name:"严格白名单 · 上次核对",rules:rules,preferences:Data()))
        }
        return copies
    }
    var attentionCount:Int { incidents.filter(\.active).count + (strictActive ? pendingBlocks : 0) }
    var briefStatus:String {
        if !managing { return "仅监控" }
        if freeActive { return freeStatus }
        if strictActive { return rulesConfirmed ? (authorized ? "已同步" : "需要授权") : syncText }
        return "同步暂停"
    }
    func showMonitorChoice(){ offeringMonitor=true; wizard=true }
}
struct ModeItems:View {
    @ObservedObject var m:Model
    let dismiss:()->Void
    var body:some View {
        Group {
            MenuRow(icon:"eye",title:"轻量监控",value:m.managing ? "" : "当前") {
                dismiss();m.showMonitorChoice()
            }.disabled(!m.managing)
            MenuRow(icon:"network",title:"自由联网",value:m.freeActive ? "当前":"推荐") {
                dismiss();m.chooseStrategy(free:true)
            }.disabled(m.freeView)
            MenuRow(icon:"lock.shield",title:"严格白名单",value:m.strictActive ? "当前":"进阶") {
                dismiss();m.chooseStrategy(free:false)
            }.disabled(m.strictActive)
        }.disabled(m.blocksQuit || !m.validState)
    }
}
struct DiagnosisPage:View {
    @ObservedObject var m:Model
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Picker("诊断项目",selection:$m.diagnosticPane) {
                    Text("异常记录").tag(0)
                    Text("联网助手").tag(1)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                if m.diagnosticPane==0 {
                    TextField("搜索应用或服务",text:$m.query).textFieldStyle(.roundedBorder).frame(width:180)
                    Text("保留 10 分钟").hint()
                    Button { m.nextVitals = .distantPast; m.sample() } label:{ Image(systemName:"arrow.clockwise") }
                        .buttonStyle(.plain).accessibilityLabel("重新检测")
                }
            }.padding(.horizontal,20).frame(height:52)
            Divider()
            if m.diagnosticPane == 1 && m.strictActive { BlockPage(m:m) }
            else {
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        if m.diagnosticPane == 0 {
                            if !m.healthIssue.isEmpty { Text(m.healthIssue).hint(amber) }
                            if m.healthRows.isEmpty {
                                PrefHeader(icon:"checkmark.circle",color:teal,heading:m.query.isEmpty ? "近期没有异常记录":"没有匹配项",
                                           detail:"监测 CPU 持续高负载和反复重启。进程退出后，记录保留 10 分钟。") {
                                    if !m.query.isEmpty { Button("清空搜索"){m.query=""} }
                                }
                            }
                            ForEach(m.healthRows) { item in HealthDetails(m:m,record:item).panel() }
                            HealthPreferences(m:m)
                        } else {
                            PrefHeader(icon:m.modeIcon,color:m.modeColor,heading:m.activeLabel,detail:m.freeView ? "仅汇总已观察到的拦截频率。次数不能证明调用来源，也不计入流量。" : "仅展示实际用量和进程活动，不推断拦截原因。") {
                                Button("查看监控"){m.switchTo(.live)}
                            }
                            SettingBlock(name:"应用与组件") {
                                HStack {
                                    Text("展开应用查看子进程和共享服务。")
                                    Spacer()
                                    Button("查看应用"){m.switchTo(.library)}
                                }
                                if m.freeView {
                                    Divider()
                                    HStack {
                                        Text("已禁止 \(m.freeCount) 项")
                                        Spacer()
                                        Button("核对禁止名单"){m.switchTo(.library); m.filter=5}
                                    }
                                }
                            }
                        }
                    }.frame(maxWidth:692).padding(20).frame(maxWidth:.infinity)
                }.background(cloud)
            }
            Divider()
            if m.freeView { FreeBar(m:m) }
            else if m.strictActive { ActionBar(count:m.healthRows.count,m:m) }
            else {
                HStack {
                    Label(m.activeLabel,systemImage:m.modeIcon).hint()
                    Text("保持原防火墙规则").hint()
                    Spacer()
                    Button("切换模式…"){m.wizard=true}.buttonStyle(.link)
                }.frame(height:44).padding(.horizontal,18).background(cloud)
            }
        }
    }
}
struct FreeBackupPanel:View {
    @ObservedObject var m:Model
    @State private var ready = false
    var file:URL { m.base.appendingPathComponent("FreeBackup.json") }
    var body:some View {
        SettingBlock(name:"自由联网备份") {
            HStack {
                Text("只备份本机已核对的规则。恢复后先核对差异。").hint()
                Spacer()
                Button(ready ? "更新备份":"创建备份"){
                    do {
                        guard let book=m.ledger.freeBook, book.draft==nil,m.freeSafe else {throw FreePolicy.changed}
                        try book.validate()
                        try JSONEncoder().encode(book).write(to:file,options:.atomic)
                        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
                        ready=true; m.notice="已备份自由联网规则。"
                    } catch { m.error=error.localizedDescription }
                }
                if ready {
                    Button("恢复为草稿…"){
                        do {
                            let backup=try JSONDecoder().decode(FreeBook.self,from:Data(contentsOf:file))
                            try backup.validate()
                            try m.restoreFree(backup)
                        } catch { m.error=error.localizedDescription }
                    }
                }
            }.disabled(!m.freeSafe || m.blocksQuit || m.ledger.freeBook?.draft != nil)
        }.onAppear{ready=FileManager.default.fileExists(atPath:file.path)}
    }
}
@MainActor extension Model {
    func restoreFree(_ backup:FreeBook) throws {
        guard var book=ledger.freeBook,freeSafe,freeView,book.draft==nil,book.origin==backup.origin,
              backup.draft==nil,backup.creationBaseline==nil else { throw FreePolicy.changed }
        try backup.validate()
        try FreePolicy.transition(book.installed,backup.installed)
        if Policy.compare(book.installed,backup.installed,sameRevision:false) { notice="备份与当前规则一致。"; return }
        let old=book
        book.draft=backup.installed
        ledger.freeBook=book
        guard save() else { ledger.freeBook=old;throw FreePolicy.changed }
        freeReviewRequired=true
        for p in book.retainedPrograms where programs[p.id]==nil { programs[p.id]=p }
        _ = needsDecision(.stay)
    }
}

enum BuildInfo {
    static var metadata:[String:Any] {
        if let dict=Bundle.main.infoDictionary, dict["CFBundleVersion"] != nil { return dict }
        guard let data=try? Data(contentsOf:URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Info.plist")),
              let dict=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else {return [:]}
        return dict
    }
    static var version:String { metadata["CFBundleShortVersionString"] as? String ?? "开发版" }
    static var build:String { metadata["CFBundleVersion"] as? String ?? "本地" }
}
enum HistoryTicks {
    static func indices(count:Int,width:CGFloat)->[Int] {
        guard count>1 else { return count==1 ? [0] : [] }
        let n=min(count,max(3,min(6,Int(width/62))))
        return (0..<n).map{ Int((Double($0)*Double(count-1)/Double(n-1)).rounded()) }
    }
}
