import AppKit
import ApplicationServices

// A sync is always initiated by an explicit change, enabling sync, or Retry.
// No background import at login, on a network change or when switching profiles.
enum SyncMode:String, Codable, CaseIterable {
    case smart, instant, manual
    var title:String {
        switch self {
        case .smart: return "智能同步"
        case .instant: return "即时同步"
        case .manual: return "手动应用"
        }
    }
    var detail:String {
        switch self {
        case .smart: return "合并 0.8 秒内的操作。切到其他应用后，等空闲再自动同步。"
        case .instant: return "尽快提交。正在使用其他应用时，等空闲再自动同步。"
        case .manual: return "开关只保存草稿。点击「应用更改」后统一提交，原规则在此之前继续生效。"
        }
    }
}

// Raised only when no file has been submitted. Never retry an ambiguous
// Open action, a failed verification or a delayed readback automatically.
enum EditorInterruption:LocalizedError {
    case left, input, menu, panel
    var errorDescription:String? { "已离开 FlowGuard，未提交更改。原规则仍然生效。" }
}

struct SyncClient {
    var trusted: () -> Bool = { AXIsProcessTrusted() }
    var inspect: (Policy.SetOfRules?) -> Firewall = Firewall.inspect
    var makeRules: ([Program],[String:String]) throws -> Policy.SetOfRules = Policy.generate
    var apply: (URL,Data,Firewall,Policy.SetOfRules) throws -> Firewall = LuLuImport.run
    private var customReader:((String)throws->Identity?)?
    var identity:(String)throws->Identity? {
        get { customReader ?? VerifiedExecutables.shared.read }
        set { customReader = newValue }
    }
    func verifySelection(_ selection:RuleSelection, renew:Bool = false) -> String? {
        if let read = customReader { return selection.identityProblem(read) }
        return VerifiedExecutables.shared.inspect(selection,renewing:renew)
    }
    var delay: UInt64 = 150_000_000
    var mergeDelay: UInt64 = 800_000_000

}

enum ReadbackIssue:LocalizedError {
    case notYetMatched
    var errorDescription:String? { "尚未读到匹配的规则。将继续核对当前版本，请勿重复导入。" }
}

enum SyncGuard {
    static func validate(_ state:Firewall) throws {
        if let problem = state.validationIssue { throw FlowError.issue(problem) }
    }
    static func known(_ state:Firewall, _ ledger:Ledger) -> Bool {
        guard state.profile == ManagedProfile.name, let saved = state.installed else { return false }
        return state.stockOnly || [ledger.lastRules,ledger.previousRules,ledger.manualExport?.rules,ledger.pendingImport?.rules].compactMap { $0 }
            .contains { Policy.compare(saved,$0) }
    }
    static func preflight(_ state:Firewall, _ ledger:Ledger) throws {
        try validate(state)
        guard known(state,ledger) else { throw FlowError.issue("LuLu 有其他规则，已暂停以免覆盖。请先核对。") }
    }
    static func unchanged(_ state:Firewall, since original:Firewall) throws {
        try validate(state)
        guard let saved = state.installed, let old = original.installed, Policy.compare(saved,old) else {
            throw FlowError.issue("同步期间 LuLu 规则有变，已停止。")
        }
    }
    static func verify(_ state:Firewall, _ plan:Policy.SetOfRules) throws {
        try validate(state)
        guard let installed = state.installed, Policy.compare(installed,plan) else {
            throw ReadbackIssue.notYetMatched
        }
    }
}

@MainActor extension Model {
    // autoSync is the legacy on-disk flag for using LuLu's UI integration.
    // Manual apply still uses it, but never schedules imports on edit.
    var automatic:Bool { managing && ledger.autoSync == true }
    var syncMode:SyncMode { ledger.syncMode ?? .smart }
    var autoApply:Bool { automatic && syncMode != .manual }
    var changedGroups:Int {
        let saved = ledger.confirmedSelection
        let current = ledger.selection
        let old = saved?.apps ?? [:]
        let keys = Set(old.keys).union(current.apps.keys)
        var owners = Set<String>()
        for path in keys where current.pins[path] != saved?.pins[path] ||
            (path == TerminalScope.executable && current.commands != (saved?.commands ?? false)) {
            if let program = current.apps[path] ?? old[path] { owners.insert(program.ownerID) }
        }
        return owners.count
    }
    var pendingLabel:String {
        let count = changedGroups
        return count == 0 ? "更改待同步" : "\(count) 组更改待同步"
    }
    var applyTitle:String {
        if ledger.requiresApproval == true && dirty { return "核对更改" }
        if !syncError.isEmpty { return "重试同步" }
        return syncMode == .manual ? "应用更改" : "立即同步"
    }
    func selectSyncMode(_ next:SyncMode) {
        guard canEdit, !syncing, syncMode != next else { return }
        let prior = ledger
        ledger.syncMode = next == .smart ? nil : next
        // Moving back from manual never submits an outstanding draft silently.
        if dirty && next != .manual { ledger.requiresApproval = true }
        guard save() else { ledger = prior; return }
        cancelQueue()
        waitingForPermission = false
        notice = dirty ? "已切换到「" + next.title + "」。未提交的修改仍为草稿。" : ""
    }
    func editorLeft() {
        guard waiting, !syncing else { return }
        pauseBatch(queuedApproval)
    }
    func pauseBatch(_ approval:SyncReview?) {
        cancelQueue()
        guard autoApply, !offline, dirty else { return }
        queuedApproval = approval
        pausedForFocus = true
    }
    func resumeWhenReady() {
        guard pausedForFocus, autoApply, !offline, canEdit, !syncing, !waiting,
              (editorInFront() || mayResumeInBackground), !handlingStop else { return }
        queueSync(immediate:true,approved:queuedApproval)
    }
    var aligned:Bool {
        guard validState, !inspectionExpired, !offline, firewall.protected, firewall.profile == ManagedProfile.name else { return false }
        guard identityIssue == nil, selected.isEmpty || verificationMatches else { return false }
        return (firewall.stockOnly && selected.isEmpty) || (firewall.matches && !dirty)
    }
    var syncText:String {
        if !validState { return "只读模式" }
        if !managing { return "轻量监控" }
        if freeView { return freeStatus }
        if !setupPhase.isEmpty { return setupPhase }
        if syncing { return "正在更新联网权限" }
        if offline { return firewall.profile.isEmpty ? "本地草稿" : readOnlyProfile ? "仅查看 · 同步已暂停" : "保护未开启 · " + firewall.profile }
        if pausedForFocus { return quietPolicy.waitingText }
        if waiting { return syncMode == .smart && dirty ? pendingLabel : "即将同步" }
        if inspectionExpired { return "核对已过期" }
        if firewall.canStageFirstImport && !automatic { return "准备首次导入" }
        if firewall.validationIssue != nil { return "请检查 LuLu 设置" }
        if identityIssue != nil { return "应用身份待核对" }
        if automatic && !syncError.isEmpty { return "同步未确认" }
        if automatic && ledger.requiresApproval == true && dirty { return "草稿待确认" }
        if automatic && syncMode == .manual && dirty { return pendingLabel }
        if !automatic { return aligned ? "手动模式 · 规则一致" : "手动模式 · 待导入" }
        if !authorized { return "需要辅助功能权限" }
        return aligned ? "已同步" : dirty ? pendingLabel : "规则待核对"
    }
    var syncDetail:String {
        if !validState { return "无法读取本机数据。统计无法保存，已暂停同步。" }
        if !managing { return "仅在本机记录用量，不更改联网权限。" }
        if syncing { return "请暂时不要操作 LuLu 窗口或切换配置。" }
        if !syncError.isEmpty { return syncError }
        if offline { return firewall.setupIssue ?? "仅保存本机选择。" }
        if pausedForFocus { return "原规则仍生效。忙碌时暂缓，返回窗口可继续。LuLu 可能短暂显示。" }
        if waiting { return syncMode == .smart ? "连续修改会合并提交。同步完成前，原规则仍生效。" : "正在准备规则。原规则暂时保持不变。" }
        if inspectionExpired { return "上次核对已过期，请重新检查防火墙。" }
        if let issue = firewall.validationIssue { return issue }
        if let issue = identityIssue { return issue }
        if !automatic { return "更改需手动导入，仅限「FlowGuard RC1」。" }
        if !authorized { return aligned ? "当前规则一致。后续自动同步需要授权。" : "更改尚未同步。请允许 FlowGuard 使用辅助功能。" }
        if ledger.requiresApproval == true && dirty { return "有尚未确认的修改。请核对完整差异后再同步。" }
        if dirty { return "原规则仍生效。点击「" + applyTitle + "」后提交本地修改。" }
        if !aligned { return firewall.warnings.first ?? "请核对 LuLu 规则与当前选择。" }
        return "关闭后阻止新连接，已有连接可能继续传输。"
    }
    func enableSync() {
        guard canEdit, enableIssue == nil else { return }
        authorized = client.trusted()
        ledger.autoSync = true
        notice = ""; syncError = ""
        guard save() else { ledger.autoSync = false; return }
        if startServices { cleanAbandonedImports() }
        if !authorized { grantAccess() }
        else if autoApply { queueSync(immediate:true) }
    }
    func grantAccess() {
        guard automatic, !syncing, !offline else { return }
        if client.trusted() { authorized = true; if autoApply && !aligned { queueSync(immediate:true) }; return }
        waitingForPermission = true
        let option = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([option:true] as CFDictionary)
    }
    func openPermissionSettings() {
        if let link = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(link)
        }
    }
    func checkPermission() {
        if freeView || freeSetup != nil { let granted = client.trusted(); if granted != authorized { authorized = granted }; return }
        if setupDialog { setupAccess = client.trusted(); return }
        guard automatic, !offline, !wizard, !syncing else { return }
        let granted = client.trusted()
        if authorized != granted {
            authorized = granted
        }
        if granted && waitingForPermission && !preparing && pathConsent == nil && pendingReview == nil {
            waitingForPermission = false
            if autoApply && !aligned { queueSync(immediate:true) }
        }
    }
    func disableSync() {
        guard !syncing else { return }
        cancelQueue(); pendingReview = nil
        waitingForPermission = false
        ledger.autoSync = false; syncError = ""
        notice = "自动同步已关闭，LuLu 保留当前规则。"
        save()
    }
    func selectionChanged() {
        quietPolicy = QuietPolicy()
        if automatic { notice = "" }
        pendingFiles = pendingFiles.filter { ledger.pinnedIdentities?[$0.key] == $0.key }
        cancelQueue(); pendingReview = nil
        timedOutRules = nil; identityIssue = nil
        if !automatic || offline || inspectionExpired || !client.trusted() {
            ledger.requiresApproval = dirty
        }
        guard save() else { syncError = "无法保存，未同步。"; ledger.requiresApproval = true; return }
        if autoApply { queueSync() }
    }
    func cancelQueue() {
        scheduled?.cancel(); scheduled = nil; waiting = false
        queuedApproval = nil; pausedForFocus = false
    }
    func queueSync(immediate:Bool = false, approved:SyncReview? = nil) {
        guard automatic, (autoApply || immediate), !preparing, validState, pendingReview == nil, !wizard, !showReview else { return }
        cancelQueue()
        syncError = ""
        guard !offline else { return }
        authorized = client.trusted()
        guard authorized else {
            if dirty { ledger.requiresApproval = true; save() }
            waitingForPermission = true; return
        }
        waitingForPermission = false
        guard editorInFront() || (autoApply && mayResumeInBackground) else { pauseBatch(approved); return }
        if !dirty && aligned { return }
        waiting = true
        queuedApproval = approved
        let delay = immediate ? 0 : syncMode == .smart ? client.mergeDelay : client.delay
        let requested = SyncTiming.now
        scheduled = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds:delay)
                while self?.pending.isEmpty == false || self?.pathConsent != nil {
                    try await Task.sleep(nanoseconds:120_000_000)
                }
                try Task.checkCancellation()
                await self?.syncNow(approved:approved,requested:requested)
            } catch { /* a newer selection superseded this batch */ }
        }
    }
    func syncNow(approved:SyncReview? = nil, revocation:SyncReview? = nil, requested:TimeInterval = SyncTiming.now) async {
        waiting = false; scheduled = nil; queuedApproval = nil
        guard automatic, canEdit || (handlingStop && revocation != nil && !syncing && !preparing) else { return }
        guard !offline else { return }
        guard editorInFront() || (revocation == nil && autoApply && mayResumeInBackground) else {
            if revocation == nil { pauseBatch(approved) } else { syncError = EditorInterruption.left.localizedDescription }
            return
        }
        syncing = true; preparing = true; syncError = ""; notice = ""
        defer {
            syncing = false; preparing = false
            finishTransition()
            if startServices { nextInspection = .distantPast }
        }
        let service = client
        timedOutRules = nil
        var attempted:Policy.SetOfRules?
        var previousPending:RuleRevision?
        var measurement = SyncTiming(requested:requested)
        do {
            guard service.trusted() else {
                authorized = false; ledger.requiresApproval = true; save(); return
            }
            let last = ledger.lastRules
            let selection = ledger.selection
            let verification = Task.detached(priority:.userInitiated) {
                service.verifySelection(selection)
            }
            let before = await Task.detached(priority:.userInitiated) { service.inspect(last) }.value
            reconcile(before)
            guard ledger.switchJournal == nil, strictActive else { throw FlowError.issue("请核对严格白名单的归属和上次切换结果。") }
            try SyncGuard.preflight(before,ledger)
            try ledger.ensurePinned()
            let snapshot = ledger, paths = selected
            guard snapshot.selection == selection else { throw FlowError.issue("选择发生变化，请重新核对。") }
            let issue = await verification.value
            identityIssue = issue
            if let issue { verifiedSelection = nil; throw FlowError.issue(issue) }
            verifiedSelection = snapshot.selection
            let plan = try await Task.detached(priority:.userInitiated) {
                let fresh = try service.makeRules(Array(snapshot.allowed.values),snapshot.pinnedIdentities ?? [:])
                let scoped = try TerminalScope.apply(snapshot.includeTerminalCommands,to:fresh)
                if let previous = snapshot.lastRules, snapshot.lastSelected == paths,
                   snapshot.includeTerminalCommands != TerminalScope.includesCommands(previous) {
                    return try TerminalScope.isolateChange(scoped,previous:previous)
                }
                return Policy.retainingUnchanged(scoped,previous:before.installed)
            }.value
            guard paths == selected, snapshot.includeTerminalCommands == ledger.includeTerminalCommands, automatic else { throw FlowError.issue("选择有变化，请重试。") }
            try snapshot.validateSelection(plan)
            if let saved = before.installed, let last = snapshot.lastRules,
               Policy.compare(saved,last), Policy.compare(saved,plan,sameRevision:false) {
                reconcile(before)
                return
            }
            let background = !editorInFront()
            if background && !(revocation == nil && autoApply && mayResumeInBackground) { throw EditorInterruption.left }
            let previous = before.installed ?? [:]
            let review = SyncReview(installed:previous, proposed:plan)
            if let expected = revocation {
                guard handlingStop, expected.accepts(review), Policy.compare(expected.proposed,plan) else {
                    throw FlowError.issue("撤销范围已变化，未导入，也未结束进程。")
                }
            } else if (review.needsApproval || snapshot.requiresApproval == true || approved != nil) && approved?.accepts(review) != true {
                ledger.requiresApproval = true
                try ledger.save(url)
                pendingReview = review
                syncError = "请确认要替换的整份规则，当前尚未导入。"
                return
            }
            let bytes = try Policy.encode(plan)
            previousPending = ledger.pendingImport
            ledger.pendingImport = RuleRevision(rules:plan,selection:snapshot.selection)
            firewall.matches = false
            // Persist both revisions before invoking the panel, including for crash recovery.
            try ledger.save(url)
            attempted = plan
            let reviewed = Array(pendingFiles.values)
            let folder = base
            measurement.ready = SyncTiming.now
            let result = try await Task.detached(priority:.userInitiated) {
                try Staging.withFile(bytes,under:folder) { file in
                    guard reviewed.allSatisfy({$0.verify()}) else {
                        throw FlowError.issue("确认后的工具文件已变化。未导入，请撤销草稿并重新检测。")
                    }
                    return try QuietFocus.$permitted.withValue(background) {
                        try service.apply(file,bytes,before,plan)
                    }
                }
            }.value
            try SyncGuard.verify(result,plan)
            quietPolicy = QuietPolicy()
            measurement.confirmed = SyncTiming.now
            measurement.stages = result.importTiming
            timing = measurement
            reconcile(result)
            for item in reviewed where pendingFiles[item.id] == item { pendingFiles.removeValue(forKey:item.id) }
            lastVerified = aligned ? Date() : nil
        } catch let interruption as EditorInterruption {
            // The panel never submitted this revision. Restore only the journal,
            // not the latest selection. A later attempt must pass all guards again.
            if attempted != nil {
                ledger.pendingImport = previousPending
                guard save() else { syncError = "未能保存待同步状态，请重新核对。"; return }
            }
            if revocation == nil && autoApply {
                if !editorInFront() { quietPolicy.interrupted(at:SyncTiming.now,reason:interruption) }
                pauseBatch(approved)
            } else {
                syncError = EditorInterruption.left.localizedDescription
            }
        } catch {
            syncError = error.localizedDescription
            if error is ReadbackIssue { timedOutRules = attempted }
            if attempted == nil && dirty { ledger.requiresApproval = true; save() }
            let expected = ledger.lastRules
            reconcile(await Task.detached { service.inspect(expected) }.value)
            authorized = service.trusted()
        }
    }
}

enum Staging {
    static func withFile<T>(_ bytes:Data, under base:URL, _ body:(URL)throws->T) throws -> T {
        let manager = FileManager.default
        let token = UUID().uuidString
        let directory = base.resolvingSymlinksInPath().appendingPathComponent("Sync-" + token,isDirectory:true)
        try manager.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        guard let fd = lock(directory) else { throw FlowError.issue("无法锁定临时目录。") }
        defer { close(fd) }
        let file = directory.appendingPathComponent("FlowGuard-" + token + ".json")
        defer { try? manager.removeItem(at:file); try? manager.removeItem(at:directory) }
        try bytes.write(to:file,options:.withoutOverwriting)
        try manager.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        return try body(file)
    }
}
