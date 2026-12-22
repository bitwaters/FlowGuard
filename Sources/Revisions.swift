import Foundation

// Snapshots exclude statistics, preferences and catalog entries. Cancelling a
// review must never reset data collected while the review was open.
struct RuleSelection:Codable,Equatable {
    var apps:[String:Program]
    var pins:[String:String]
    var locks:Set<String>
    var commands:Bool

    func matches(_ rules:Policy.SetOfRules) -> Bool {
        guard pins.count == apps.count, pins.keys.allSatisfy({ apps[$0] != nil }),
              commands == TerminalScope.includesCommands(rules) else { return false }
        let keys = Set(pins.values)
        guard keys.isDisjoint(with:Policy.identifiers), !keys.contains("*"),
              Set(rules.keys) == keys.union(Policy.identifiers).union(["*"]) else { return false }
        return keys.allSatisfy { key in
            guard let item = rules[key]?.first else { return false }
            let path = item.csInfo == nil ? LuLuPath.executable(item.path) : item.path
            return pins[path] == key && (item.csInfo?.key ?? item.path) == key
        }
    }

    func identityProblem(_ read:(String)throws->Identity?) -> String? {
        for (path,program) in apps {
            do {
                let actual = try read(path)?.key ?? LuLuPath.fallback(path)
                if pins[path] == actual { continue }
            } catch { /* A missing or unreadable program is not a match. */ }
            return "「\(program.name)」的身份已变化或无法核实。请检查应用并重新选择。"
        }
        return nil
    }

    func apply(to ledger:inout Ledger) {
        ledger.allowed = apps
        ledger.pinnedIdentities = pins
        ledger.protectedPaths = locks
        ledger.terminalTree = commands
    }
}

struct RuleRevision:Codable,Equatable {
    let rules:Policy.SetOfRules
    let selection:RuleSelection
    func validate() throws {
        var temp = Ledger()
        selection.apply(to:&temp)
        try temp.validateSelection(rules)
        guard selection.matches(rules) else { throw FlowError.issue("保存的应用身份不完整。") }
    }
}

extension Ledger {
    var selection:RuleSelection {
        RuleSelection(apps:allowed,pins:(pinnedIdentities ?? [:]).filter { allowed[$0.key] != nil },
                      locks:protectedPaths ?? [],commands:includeTerminalCommands)
    }
    static func readValidated(_ url:URL) throws -> Ledger {
        var state = try JSONDecoder().decode(Ledger.self,from:Data(contentsOf:url))
        try state.ensurePinned()
        try state.switchJournal?.validate()
        try state.freeBook?.validate()
        if let plan = state.lastRules {
            try ManagedProfile.validate(plan)
            if let saved = state.confirmedSelection {
                try RuleRevision(rules:plan,selection:saved).validate()
            }
        } else if state.confirmedSelection != nil { throw FlowError.issue("缺少已确认的规则。") }
        if let prior = state.previousRules { try ManagedProfile.validate(prior) }
        try state.pendingImport?.validate()
        try state.manualExport?.validate()
        state.prune()
        return state
    }
    // 2.1.0 wrote exported and pending revisions to lastRules. Only use an
    // older selection when it exactly corresponds to the observed revision.
    func selection(for rules:Policy.SetOfRules) -> RuleSelection {
        if let old = lastRules, Policy.compare(rules,old), let saved = confirmedSelection { return saved }
        for revision in [pendingImport,manualExport].compactMap({ $0 }) where Policy.compare(rules,revision.rules) {
            return revision.selection
        }
        if selection.matches(rules) { return selection }
        var result = RuleSelection(apps:[:],pins:[:],locks:[],commands:TerminalScope.includesCommands(rules))
        for r in rules.values.compactMap(\.first) where r.type == 3 && r.action == 1 {
            result.apps[r.path] = Program(path:r.path,name:r.name)
            result.pins[r.path] = r.key
        }
        result.locks = (protectedPaths ?? []).intersection(result.apps.keys)
        return result
    }
    mutating func restore(_ installed:Policy.SetOfRules) throws {
        if installed["*"] == nil {
            guard installed.count == Policy.system.count, Policy.hasSystemRules(installed) else {
                throw FlowError.issue("当前系统规则无法核实。")
            }
            RuleSelection(apps:[:],pins:[:],locks:[],commands:false).apply(to:&self)
            lastRules = nil; lastSelected = nil; confirmedSelection = nil
        } else {
            let saved = selection(for:installed)
            try RuleRevision(rules:installed,selection:saved).validate()
            saved.apply(to:&self)
            lastRules = installed; confirmedSelection = saved; lastSelected = allowed.keys.sorted()
        }
        previousRules = nil
    }
}

@MainActor extension Model {
    func clearManualLink() {
        manualLinkExpiry?.cancel()
        manualLinkExpiry = nil
        guard let shortcut = manualLink else { return }
        shortcut.remove()
        manualLink = nil
    }
    func makeManualLink(on desktop:URL, duration:UInt64 = 300_000_000_000) throws {
        guard showReview, manualLink == nil, manualIssue == nil else {
            throw FlowError.issue("请先核对专用配置和草稿。")
        }
        let shortcut = try ImportLink(manualDraft:rulesURL,directory:desktop)
        try shortcut.add()
        do { try shortcut.verify() }
        catch { shortcut.remove(); throw error }
        manualLink = shortcut
        manualLinkExpiry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:duration) } catch { return }
            guard self?.manualLink?.link == shortcut.link else { return }
            self?.clearManualLink()
        }
    }
    var exportToCheck:Policy.SetOfRules? {
        if !dirty, let current = ledger.lastRules { return current }
        if let exported = ledger.manualExport, ledger.selection.matches(exported.rules) { return exported.rules }
        return nil
    }
    var manualIssue:String? {
        guard managing, !automatic, !reviewing, !inspectionExpired, inspectedAt != nil else {
            return "请重新核对 LuLu 当前配置。"
        }
        // Only manual, nonempty first imports into an untouched, verified
        // profile may start in allow mode. Automatic preflight stays strict.
        let staging = firewall.canStageFirstImport && ledger.lastRules == nil && ledger.pendingImport == nil
        if staging && selected.isEmpty { return "请先选择必需的联网应用，再生成规则。" }
        if !staging, let issue = firewall.validationIssue { return issue }
        if let issue = identityIssue { return issue }
        guard let exported = ledger.manualExport, ledger.selection.matches(exported.rules),
              verifiedSelection == ledger.selection else { return "请重新生成并核对规则。" }
        guard staging || SyncGuard.known(firewall,ledger) else { return "检测到未知规则，请先备份并核实目标配置。" }
        guard let data = try? Data(contentsOf:rulesURL), (try? Policy.matchesExport(data,plan:exported.rules)) == true else {
            return "文件已变化，请重新生成。"
        }
        return nil
    }

    // All paths, including external manual imports and late readback, promote
    // only an exact, known revision of the dedicated profile.
    func reconcile(_ observed:Firewall) {
        var state = observed
        state.matches = false
        defer {
            firewall = state
            if manualLink != nil {
                let exported = ledger.manualExport?.rules
                let arrived = state.installed.map { Policy.compare($0,exported ?? [:]) } == true
                if arrived || manualIssue != nil { clearManualLink() }
            }
        }
        guard state.validationIssue == nil, let installed = state.installed,
              SyncGuard.known(state,ledger), !state.stockOnly else { return }
        let previous = ledger
        let saved = ledger.selection(for:installed)
        guard saved.matches(installed) else { return }
        state.matches = true
        let isCurrent = ledger.selection.matches(installed)
        let actual = isCurrent ? ledger.selection : saved
        if ledger.lastRules.map({ Policy.compare(installed,$0) }) != true || ledger.confirmedSelection != actual {
            ledger.lastRules = installed; ledger.lastSelected = actual.apps.keys.sorted()
            ledger.confirmedSelection = actual; ledger.previousRules = nil
        }
        if let pending = ledger.pendingImport, Policy.compare(installed,pending.rules) { ledger.pendingImport = nil }
        if isCurrent && ledger.requiresApproval == true { ledger.requiresApproval = false }
        if previous.lastRules != ledger.lastRules || previous.confirmedSelection != ledger.confirmedSelection ||
            previous.pendingImport != ledger.pendingImport || previous.requiresApproval != ledger.requiresApproval {
            guard save() else {
                ledger = previous; state.matches = false; syncError = "未能保存核对记录，请检查本机数据。"
                return
            }
        }
        if let timeout = timedOutRules, isCurrent, Policy.compare(installed,timeout),
           verifiedSelection == ledger.selection, identityIssue == nil {
            timedOutRules = nil; syncError = ""
        }
    }
}
