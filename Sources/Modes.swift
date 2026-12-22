import Foundation

enum UsageMode:String, Codable {
    case monitor, manage
    var title:String { self == .monitor ? "轻量监控" : "联网管理" }
}

enum ManagedProfile {
    static let name = "FlowGuard RC1"
    static func validate(_ plan:Policy.SetOfRules) throws {
        try TerminalScope.check(plan)
        guard Policy.hasSystemRules(plan), plan["*"]?.first?.path == "*",
              Policy.compare(plan,plan) else { throw FlowError.issue("请核对系统例外与默认拒绝规则。") }
        for (key, items) in plan where !Policy.identifiers.contains(key) {
            guard let r = items.first, r.type == 3, r.endpointPort == "*",
                  r.action == (key == "*" ? 0 : 1), UUID(uuidString:r.uuid) != nil,
                  (r.csInfo?.key ?? r.path) == key, r.csInfo == nil || r.csInfo?.signatureStatus == 0,
                  key == "*" ? r.csInfo == nil : (r.path.hasPrefix("/") && !r.path.contains("*") && !key.contains("*"))
            else { throw FlowError.issue("规则内容或应用身份异常，未提交。") }
        }
    }
}

extension Ledger {
    func ensurePinned() throws {
        guard (protectedPaths ?? []).isSubset(of:allowed.keys),
              allowed.allSatisfy({ path,program in
                  program.id == path && program.identifiable && !Policy.isDefault(program) &&
                  pinnedIdentities?[path]?.isEmpty == false
              }) else { throw FlowError.issue("无法核对全部应用身份，已暂停更改。") }
    }
    func validateSelection(_ rules:Policy.SetOfRules) throws {
        try ensurePinned()
        try ManagedProfile.validate(rules)
        let keys = Set(allowed.keys.compactMap { pinnedIdentities?[$0] })
        guard !keys.contains("*"), keys.isDisjoint(with:Policy.identifiers),
              Set(rules.keys) == keys.union(Policy.identifiers).union(["*"]),
              TerminalScope.includesCommands(rules) == includeTerminalCommands,
              keys.allSatisfy({ key in
                  guard let rule = rules[key]?.first else { return false }
                  let path = rule.csInfo == nil ? LuLuPath.executable(rule.path) : rule.path
                  return allowed[path] != nil && pinnedIdentities?[path] == key
              }) else { throw FlowError.issue("规则与选中的应用不一致，未提交。") }
    }
}

// Confirm the exact transition. A second edit or a different on-disk revision invalidates approval.
struct SyncReview:Identifiable {
    let id = UUID()
    let installed:Policy.SetOfRules
    let proposed:Policy.SetOfRules
    var apps:[LuRule] {
        proposed.values.compactMap(\.first).filter { $0.action == 1 && $0.type == 3 }.sorted { $0.name < $1.name }
    }
    var added:[String] { apps.filter { installed[$0.key] == nil }.map(\.name) }
    var scopeChange:String? {
        let tree = TerminalScope.includesCommands(proposed)
        guard tree != TerminalScope.includesCommands(installed) else { return nil }
        return tree ? "将允许系统终端启动的所有命令和脚本联网" : "将撤销终端命令和脚本的继承权限"
    }
    var removed:[String] {
        installed.values.compactMap(\.first).filter { $0.action == 1 && proposed[$0.key] == nil }.map(\.name).sorted()
    }
    var needsApproval:Bool {
        let prior = Dictionary(grouping:installed.values.compactMap(\.first).filter { $0.action == 1 },by:\.path)
        let changedIdentity = apps.contains { r in prior[r.path]?.contains(where:{ $0.key != r.key }) == true }
        return changedIdentity || installed["*"] == nil || apps.isEmpty || removed.count > 1 ||
            TerminalScope.includesCommands(installed) != TerminalScope.includesCommands(proposed)
    }
    func accepts(_ other:SyncReview) -> Bool {
        Policy.compare(installed,other.installed) && Policy.compare(proposed,other.proposed,sameRevision:false)
    }
}

@MainActor extension Model {
    var managing:Bool { validState && ledger.mode == .manage }
    var offline:Bool { !managing || firewall.profile != ManagedProfile.name }
    var locked:Set<String> { ledger.protectedPaths ?? [] }
    func protects(_ g:Family) -> Bool { !locked.isDisjoint(with:g.ids) }
    func protects(_ unit:AccessUnit) -> Bool { unit.items.contains { locked.contains($0.id) } }
    func toggleLock(_ candidates:Set<String>) {
        guard canEdit, !waiting else { return }
        let paths = candidates.intersection(selected)
        guard !paths.isEmpty else { return }
        let original = ledger.protectedPaths
        ledger.protectedPaths = locked.isDisjoint(with:paths) ? locked.union(paths) : locked.subtracting(paths)
        let old = ledger.confirmedSelection
        if var committed = old {
            committed.locks.subtract(paths)
            committed.locks.formUnion(paths.intersection(locked).intersection(committed.apps.keys))
            ledger.confirmedSelection = committed
        }
        if !save() { ledger.protectedPaths = original; ledger.confirmedSelection = old }
        else if var verified = verifiedSelection {
            verified.locks = locked
            verifiedSelection = verified
        }
    }
    var enableIssue:String? {
        if !managing { return "请先选择联网管理。" }
        if selected.isEmpty { return "请先在应用管理中选择需要联网的程序。" }
        if let issue = firewall.validationIssue { return issue }
        if inspectionExpired { return "请重新检查防火墙。" }
        if !SyncGuard.known(firewall,ledger) { return "检测到其他规则，请先导出备份。自动同步已暂停。" }
        return nil
    }
    func discardReview() {
        deferredTransition = nil
        guard let review = pendingReview else { return }
        cancelQueue()
        var restored = ledger
        do {
            try restored.restore(review.installed)
            restored.requiresApproval = false
            if restored.allowed.isEmpty { restored.autoSync = false }
            try restored.save(url)
            ledger = restored
            pendingReview = nil
            syncError = ""; identityIssue = nil
            notice = "已撤销本次修改，保留原规则。"
            verifiedSelection = nil
            inspect()
        } catch {
            self.error = "无法恢复原选择，请检查设置文件。未提交任何更改。"
        }
    }
    func confirmReview(_ review:SyncReview) {
        guard pendingReview?.id == review.id else { return }
        pendingReview = nil
        queueSync(immediate:true,approved:review)
    }
    func chooseMode(_ mode:UsageMode, smart:Bool? = nil) {
        guard validState, !blocksQuit, pathConsent == nil, pendingReview == nil, !showReview else { return }
        if mode == .monitor && needsDecision(.monitor) { return }
        let old = ledger
        // automatic already requires managing. Retain each profile's preference while paused.
        if old.mode == nil { ledger.autoSync = false }
        if dirty { ledger.requiresApproval = true }
        verifiedSelection = nil; identityIssue = nil
        ledger.mode = mode
        if let smart, mode == .manage { ledger.smartProtection = smart }
        guard save() else { ledger = old; wizard = old.mode == nil; return }
        wizard = false
        cancelQueue()
        diagnosticPane = 0; resumeChoice = nil; freeDraftStrict = false
        waitingForPermission = false
        syncError = ""; notice = ""; filter = 0; query = ""
        authorized = false
        firewall = Firewall(); lastVerified = nil; nextInspection = .distantPast
        expanded.removeAll(); ignoredTraffic.removeAll()
        if !managing { freeTask?.cancel(); freeNeedsFocus = false; catalogWatch.stop(); stopAssistant() }
        tab = managing ? .library : .live
        if !managing && old.mode == .manage { notice = "已停止同步。LuLu 仍独立运行，如需恢复联网请在 LuLu 切回原配置。" }
        if !started { start() }
        else if managing { cleanAbandonedImports(); refreshCatalog(); refreshFirewallIfDue(); scanServices() }
    }
    func needsAttention(_ p:Program) -> Bool {
        if freeActive { return freeSafe && deniedNow(p) && (speed[p.id]?.total ?? 0) > 0 }
        if strictActive { return hasUnexpectedTraffic(p) }
        return (speed[p.id]?.total ?? 0) >= 1_000_000
    }
}
