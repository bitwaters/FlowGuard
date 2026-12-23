import SwiftUI
import ApplicationServices

enum SetupSafety {
    typealias Rules = Policy.SetOfRules

    static func identities(_ plan:Rules, read:(String)throws->Identity? = VerifiedExecutables.shared.read) throws {
        for (key,list) in plan where key != "*" && !Policy.identifiers.contains(key) {
            guard let rule = list.first, try (read(rule.path)?.key ?? rule.path) == key else {
                throw FlowError.issue("应用身份已变化，已停止操作。")
            }
        }
    }
    static func bootstrap(_ state:Firewall, plan:Rules, previous:Firewall? = nil) throws {
        try ManagedProfile.validate(plan)
        guard plan.count > Policy.system.count + 1 else { throw FlowError.issue("请至少选择一个需要联网的应用。") }
        if let issue = state.setupIssue { throw FlowError.issue(issue) }
        guard state.passiveAllow else { throw FlowError.issue("首次配置需要被动允许、不创建规则。") }
        guard state.canStageFirstImport, let actual = state.installed else {
            throw FlowError.issue("专用配置含有其他规则，未覆盖。")
        }
        if let previous {
            guard previous.canStageFirstImport, let saved = previous.installed, Policy.compare(actual,saved) else {
                throw FlowError.issue("导入前规则已变化，请重新核对。")
            }
        }
    }
    static func beforeDeny(_ state:Firewall,_ plan:Rules) throws {
        guard state.setupIssue == nil, state.passiveAllow, state.matches,
              let saved = state.installed, Policy.compare(saved,plan) else {
            throw FlowError.issue("尚未确认完整白名单，未更改模式。")
        }
    }
    static func reusable(_ state:Firewall, ledger:Ledger, plan:Rules) throws {
        guard ledger.managedByThisInstallation == true, let current = state.installed else {
            throw FlowError.issue("其他安装已使用同名配置，未接管或覆盖。")
        }
        if state.mayNormalizeLoopback && ledger.lastRules == nil && ledger.pendingImport == nil { return }
        if let issue = state.setupIssue { throw FlowError.issue(issue) }
        if state.canStageFirstImport && ledger.lastRules == nil { return }
        guard [ledger.lastRules,ledger.pendingImport?.rules].compactMap({$0}).contains(where:{Policy.compare(current,$0)}) else {
            throw FlowError.issue("专用配置已被其他程序修改，未切换。")
        }
        if state.passiveAllow { try beforeDeny(state,plan) }
        else { try SyncGuard.preflight(state,ledger) }
        for path in ledger.protectedPaths ?? [] {
            guard let key = ledger.pinnedIdentities?[path], let item = current[key]?.first, item.action == 1,
                  LuLuPath.matches(item,executable:path) else {
                throw FlowError.issue("旧配置缺少已锁定的程序，已阻止切换。")
            }
        }
    }
}

struct SetupClient {
    var sourceSnapshot:(String)throws->SavedProfile? = { try SavedProfile.read($0) }
    typealias Rules = Policy.SetOfRules
    var current:() throws -> String = ProfileCheck.current
    var exists:(String) throws -> Bool = ProfileCheck.exists
    var inspect:(Rules?,Bool) -> Firewall = { Firewall.inspectRules($0,inactive:$1) }
    var create:(String) throws -> Void = { try ProfileControls().create(from:$0) }
    var activate:(String,@escaping ()throws->Void) throws -> Void = { origin,check in
        try ProfileControls().select(from:origin,to:ManagedProfile.name,origin:origin,check:check)
    }
    var restore:(String) throws -> Void = { origin in
        try ProfileControls().select(from:ManagedProfile.name,to:origin,origin:origin)
    }
    var commit:(Rules,Firewall,Bool,URL) throws -> Firewall = { plan,before,initial,base in
        let bytes = try Policy.encode(plan)
        return try Staging.withFile(bytes,under:base) { file in
            try LuLuImport.submit(file,bytes:bytes,before:before,plan:plan,initial:initial)
        }
    }
    var normalize:(Firewall) throws -> Void = { try ProfileControls().normalizeLoopback($0) }
    var tighten:(Rules) throws -> Void = { try ProfileControls().tighten(plan:$0) }
    var identities:(Rules) throws -> Void = { try SetupSafety.identities($0) }
    var pause:() -> Void = { Thread.sleep(forTimeInterval:0.08) }

    func restoreChecked(_ origin:String) throws {
        let name = ManagedProfile.name
        guard ProfileCheck.allowedTransition(from:name,to:origin,origin:origin),
              try current() == name, try exists(origin) else { throw FlowError.issue("无法确认返回目标，未切换。") }
        try restore(origin)
        guard try current() == origin, inspect(nil,false).profile == origin else { throw FlowError.issue("无法确认已返回原配置。") }
    }

    // A journal checkpoint is persisted before the first side effect, after
    // creation and before import. Old revisions never prove a new installation owns a profile.
    func start(source:String, origin:String, ledger:Ledger, plan:Rules, base:URL,
               checkpoint:(_ phase:String,_ created:Bool,_ pending:Bool)throws->Void) throws -> Firewall {
        let name = ManagedProfile.name
        try ledger.validateSelection(plan)
        guard !ledger.allowed.isEmpty, ProfileCheck.allowedTransition(from:origin,to:name,origin:origin),
              source == origin || (source == name && ledger.returnProfile == origin),
              try current() == source, try exists(origin) else { throw FlowError.issue("原配置已变化，请重新检查。") }
        let before = inspect(nil,false)
        guard before.profile == source, before.enabled, !before.extensionUnknown, !before.pendingRemoval,
              before.version == LuLuRelease.version else { throw FlowError.issue("请先启用 LuLu 4.6.0 和网络扩展。") }
        try identities(plan)
        let reuse = try exists(name)
        if reuse {
            try SetupSafety.reusable(inspect(plan,source != name),ledger:ledger,plan:plan)
        } else if source == name || ledger.managedByThisInstallation == true {
            throw FlowError.issue("原专用配置已移除，无法确认历史状态。")
        }
        try checkpoint(reuse ? "核对专用配置" : "创建专用配置",false,false)
        let original = try sourceSnapshot(origin)
        var switched = false
        do {
            if !reuse {
                try create(origin)
                switched = true
                try checkpoint("检查新配置",true,false)
            } else if source != name {
                try activate(origin) {
                    try self.identities(plan)
                    try SetupSafety.reusable(self.inspect(plan,true),ledger:ledger,plan:plan)
                }
                switched = true
            }
            guard try current() == name else { throw FlowError.issue("未切换到专用配置。") }
            var state = inspect(plan,false)
            if !reuse {
                for _ in 0..<10 where state.installed == nil && state.profile == name {
                    pause()
                    state = inspect(plan,false)
                }
            }
            if reuse { try SetupSafety.reusable(state,ledger:ledger,plan:plan) }
            if state.mayNormalizeLoopback && ledger.lastRules == nil && ledger.pendingImport == nil {
                try checkpoint("检查本机回环设置",false,false)
                let previous = state
                try normalize(previous)
                state = inspect(plan,false)
                guard let old = previous.installed, let saved = state.installed, Policy.compare(old,saved) else {
                    throw FlowError.issue("调整回环设置时系统规则发生变化，已停止。")
                }
                try SetupSafety.bootstrap(state,plan:plan)
            }
            if !reuse { try SetupSafety.bootstrap(state,plan:plan) }
            if !state.matches {
                let first = state.canStageFirstImport
                if first { try SetupSafety.bootstrap(state,plan:plan) }
                else { try SyncGuard.preflight(state,ledger) }
                try identities(plan)
                try checkpoint("正在导入白名单",false,true)
                state = try commit(plan,state,first,base)
            }
            if state.passiveAllow {
                try SetupSafety.beforeDeny(state,plan)
                try checkpoint("核对放行项并设置默认拒绝",false,false)
                try identities(plan)
                try tighten(plan)
            }
            for _ in 0..<12 {
                guard try current() == name else { throw FlowError.issue("活动配置已变化，已停止。") }
                let result = inspect(plan,false)
                if result.validationIssue == nil {
                    try SyncGuard.verify(result,plan)
                    return result
                }
                pause()
            }
            throw FlowError.issue("未能确认被动拒绝与完整规则。")
        } catch {
            if switched || error is SwitchSubmitted, (try? current()) == name {
                let cause = error.localizedDescription
                do {
                    if let original, try sourceSnapshot(origin) != original { throw FreePolicy.changed }
                    try restoreChecked(origin)
                }
                catch { throw FlowError.issue(cause + " 请在 LuLu「配置文件」切回「" + origin + "」。") }
                throw FlowError.issue(cause + " 已切回「" + origin + "」。")
            }
            throw error
        }
    }
}

@MainActor extension Model {
    var canReturn:Bool {
        !offline && ledger.managedByThisInstallation == true && ledger.returnProfile != nil
    }
    func presentSetup(restore:Bool = false) {
        guard canEdit, !blocksQuit, !restore || canReturn else { return }
        restoring = restore
        setupAccess = client.trusted()
        setupDialog = true
    }
    func runSetup(driver:SetupClient = SetupClient(), proposal:ProtectionDraft? = nil) async {
        guard setupDialog, !blocksQuit, managing, validState, pendingReview == nil, !wizard else { return }
        setupAccess = client.trusted()
        guard setupAccess else { return }
        let back = restoring
        guard !back || canReturn else { return }
        if !back, let proposal {
            do {
                try proposal.apply(to:&ledger)
                programs.merge(ledger.allowed) { _,new in new }
                if dirty { ledger.requiresApproval = true }
            } catch {
                setupDialog = false
                self.error = error.localizedDescription
                return
            }
        }
        setupDialog = false
        let source = firewall.profile
        let origin = offline ? source : ledger.returnProfile ?? ""
        let taskID = UUID()
        cancelQueue()
        activeOperation = taskID
        syncing = true; preparing = true
        waitingForPermission = false
        syncError = ""; notice = ""; timedOutRules = nil
        setupPhase = back ? "正在恢复原配置" : "核实已选应用"
        defer {
            syncing = false; preparing = false; setupPhase = ""; activeOperation = nil
            finishJournal()
            authorized = client.trusted()
            nextInspection = .distantPast
        }
        let service = client
        do {
            let destination=back ? origin : ManagedProfile.name
            if source != destination {
                ledger.switchJournal=PendingSwitch(source:source,target:destination,creating:!back && ledger.managedByThisInstallation != true)
            }
            ledger.autoSync = false
            try ledger.save(url)
            if back {
                try await Task.detached { try driver.restoreChecked(origin) }.value
                reconcile(await Task.detached { service.inspect(nil) }.value)
                notice = "已切回「" + origin + "」，自动同步已关闭。专用白名单已保留。"
                return
            }
            try ledger.ensurePinned()
            let draft = ledger, folder = base
            let plan = try await Task.detached(priority:.userInitiated) {
                if let issue = draft.selection.identityProblem(service.identity) { throw FlowError.issue(issue) }
                let fresh = try service.makeRules(Array(draft.allowed.values),draft.pinnedIdentities ?? [:])
                let scoped = try TerminalScope.apply(draft.includeTerminalCommands,to:fresh)
                let previous = [draft.pendingImport?.rules,draft.lastRules].compactMap({$0}).first {
                    Policy.compare($0,scoped,sameRevision:false)
                } ?? draft.lastRules
                return Policy.retainingUnchanged(scoped,previous:previous)
            }.value
            try draft.validateSelection(plan)
            let revision = RuleRevision(rules:plan,selection:draft.selection)
            try revision.validate()
            verifiedSelection = draft.selection; identityIssue = nil
            let result = try await Task.detached(priority:.userInitiated) { [self] in
                try driver.start(source:source,origin:origin,ledger:draft,plan:plan,base:folder) { phase,created,pending in
                    try DispatchQueue.main.sync {
                        guard activeOperation == taskID, ledger.selection == draft.selection, client.trusted() else {
                            throw FlowError.issue("授权或选择发生变化，已停止。")
                        }
                        setupPhase = phase
                        ledger.returnProfile = origin
                        if created { ledger.managedByThisInstallation = true }
                        if pending { ledger.pendingImport = revision }
                        try ledger.save(url)
                    }
                }
            }.value
            freeDraftStrict = false; ledger.preferFree = false
            reconcile(result)
            guard ledger.lastRules.map({Policy.compare($0,plan)}) == true, ledger.selection == draft.selection,
                  firewall.matches else { throw FlowError.issue("回读记录未能保存，请重新检查。") }
            ledger.autoSync = true
            do { try ledger.save(url) } catch { ledger.autoSync = false; throw error }
            lastVerified = Date()
            notice = "保护已开启，白名单已核对。当前模式为「" + syncMode.title + "」。"
        } catch {
            syncError = error.localizedDescription
            ledger.autoSync = false
            _ = save()
            let last = ledger.lastRules
            reconcile(await Task.detached { service.inspect(last) }.value)
            self.error = syncError
        }
    }
}
