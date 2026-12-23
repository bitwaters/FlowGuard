import SwiftUI

enum ModeDestination {
    case monitor, strategy(Bool), profile(SavedProfile), stay
}
struct TransitionPrompt:Identifiable {
    let id = UUID()
    let next:ModeDestination
    let book:FreeBook?
    let selection:RuleSelection
    let lines:[String]
    let canApply:Bool
    var staying:Bool { if case .stay = next { return true }; return false }
}

extension SavedProfile {
    var strictOptions:Bool {
        let d = options
        func n(_ k:String)->Int? { (d[k] as? NSNumber)?.intValue }
        return dedicated && n("passiveMode")==1 && n("passiveModeAction")==1 && n("passiveModeRules")==0 &&
          n("allowDNS")==1 && n("allowLocalHost")==0 &&
          ["allowApple","allowInstalled","allowSimulatorApps","disabled","blockMode","useAllowList","useBlockList"].allSatisfy { d[$0] == nil || n($0)==0 }
    }
    func verifyStrict(_ ledger:Ledger) throws {
        guard strictOptions,ledger.managedByThisInstallation == true,let last=ledger.lastRules,
              Policy.compare(last,rules),missing(ledger.selection).isEmpty,issue(ledger.selection)==nil,
              ledger.pendingImport == nil else { throw FlowError.issue("严格配置的归属、规则版本、锁定项或默认拒绝策略不一致。请在配置管理中核对。") }
        try ManagedProfile.validate(rules)
    }
}

@MainActor extension Model {
    var strictActive:Bool { managing && firewall.profile == ManagedProfile.name && ledger.managedByThisInstallation == true }
    var strictReady:Bool { strictActive && activeProfile?.strictOptions == true && firewall.validationIssue == nil }
    var activeLabel:String {
        if !managing { return "轻量监控" }
        if freeActive { return "自由联网" }
        if strictActive { return "严格白名单" }
        if firewall.profile.isEmpty && inspectedAt != nil {
            if firewall.version.isEmpty { return "待安装 LuLu" }
            if !firewall.enabled { return "待启用扩展" }
        }
        return firewall.profile.isEmpty ? "正在检查" : "仅查看 · " + firewall.profile
    }
    var modeIcon:String { !managing ? "eye" : freeActive ? "network" : strictActive ? "lock.shield.fill" : "folder" }
    var modeColor:Color { !managing ? secondaryInk : freeActive ? blue : strictActive ? teal : amber }
    var activeSummary:String {
        if !managing { return "仅查看流量与进程，保留原防火墙规则。" }
        if freeActive { return "默认允许，仅限制已禁止的程序。" }
        if strictActive { return strictReady ? "默认拒绝，仅允许已放行的程序。" : "请先核对专用配置和默认拒绝策略。" }
        return "当前由 LuLu 的其他配置管理。切换到专用配置后才能更改规则。"
    }
    var freeCount:Int { ledger.freeBook?.installedPrograms.count ?? 0 }
    var strictCount:Int { firewall.installed?.values.filter{$0.first?.type == 3 && $0.first?.action == 1}.count ?? 0 }
    var freeVerified:Bool { freeSafe && authorized && ledger.freeBook?.draft == nil && freeError.isEmpty && !freeBusy && !syncing && !freeNeedsFocus }
    var freeChanges:[String] {
        guard let book=ledger.freeBook, let draft=book.draft else { return [] }
        return Set(draft.keys).union(book.installed.keys).sorted().compactMap { k in
            if book.installed[k] == draft[k] { return nil }
            guard let r=(draft[k] ?? book.installed[k])?.first else { return nil }
            return (draft[k] == nil ? "解除禁止　" : "禁止联网　") + r.name + "\n" + r.path
        }
    }
    func needsDecision(_ next:ModeDestination) -> Bool {
        guard managing, !syncing else { return false }
        let book=ledger.freeBook
        let free=book?.draft != nil
        guard free || (strictActive && dirty) else { return false }
        if free {
            freeTask?.cancel(); freeReviewRequired=true; freeNeedsFocus=false
        } else { cancelQueue() }
        wizard=false
        let before=ledger.confirmedSelection
        let delta=Set(before?.apps.keys.map{$0} ?? []).symmetricDifference(ledger.allowed.keys)
        let lines=free ? freeChanges : delta.sorted().map { (ledger.allowed[$0] == nil ? "撤销放行　" : "允许联网　") + $0 } +
          (before?.commands != ledger.includeTerminalCommands ? ["更改终端命令范围"] : [])
        transitionPrompt=TransitionPrompt(next:next,book:free ? book : nil,selection:ledger.selection,lines:lines,
          canApply:authorized && (free ? freeView && freeSafe : automatic && strictReady))
        return true
    }
    func decide(_ item:TransitionPrompt, apply:Bool) {
        guard transitionPrompt?.id == item.id else { return }
        transitionPrompt=nil
        guard !blocksQuit,item.selection==ledger.selection else { error="状态已变化，请重新核对。"; return }
        if let book=item.book {
            guard book==ledger.freeBook else { error="草稿已变化，请重新核对。"; return }
            if apply {
                guard freeSafe,freeView,client.trusted(), item.canApply else { error="请先核对自由联网配置及权限。"; return }
                Task {
                    guard self.ledger.freeBook==book else { return }
                    self.freeReviewRequired=false
                    await self.submitFree()
                    if self.ledger.freeBook?.draft == nil && self.freeSafe { self.continueTo(item.next) }
                    else { self.freeReviewRequired=true }
                }
                return
            }
            discardFree()
            guard ledger.freeBook?.draft==nil else { return }
        } else if apply {
            guard automatic && strictReady && item.canApply else { return }
            deferredTransition=item.next
            Task { await syncNow(); finishTransition() }
            return
        } else {
            revertSelection()
            guard !dirty else { return }
        }
        continueTo(item.next)
    }
    func finishTransition() {
        guard let next=deferredTransition, pendingReview==nil else { return }
        deferredTransition=nil
        if !dirty && rulesConfirmed { continueTo(next) }
    }
    func continueTo(_ next:ModeDestination) {
        switch next {
        case .stay: break
        case .monitor: chooseMode(.monitor)
        case .strategy(let free): chooseStrategy(free:free)
        case .profile(let p): requestProfile(p)
        }
    }
}
struct DecisionSheet:View {
    @ObservedObject var m:Model
    let item:TransitionPrompt
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Label("核对待同步的更改",systemImage:"clock").font(.title2.bold())
            Text("当前仍按已核对的规则执行。请确认整份草稿。").hint()
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    ForEach(item.lines,id:\.self){ Text($0).textSelection(.enabled).fixedSize(horizontal:false,vertical:true) }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:244).padding(12).panel()
            if !item.canApply { Text("请先回到原专用配置并核对授权。撤销只丢弃本地草稿，不会导入规则。").hint(amber) }
            HStack {
                Button("取消"){m.transitionPrompt=nil}.keyboardShortcut(.cancelAction)
                Spacer()
                Button(item.staying ? "撤销更改":"撤销后切换"){m.decide(item,apply:false)}
                Button(item.staying ? "确认应用":"应用后切换"){m.decide(item,apply:true)}
                    .buttonStyle(.borderedProminent).disabled(!item.canApply)
            }
        }.padding(24).frame(width:510)
    }
}
