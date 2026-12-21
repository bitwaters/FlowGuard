import AppKit

// These signals order the list. None of them grants network access.
enum ChoiceReason:Int {
    case system, remote, tunnel, browser, messaging, active, running, optional, background
    var suggested:Bool { rawValue <= Self.active.rawValue }
    var detail:String {
        switch self {
        case .system: return "基础系统服务 · 可以取消勾选"
        case .remote: return "远程连接工具 · 本次依赖它时请保留"
        case .tunnel: return "网络连接工具 · 请核对是否需要 VPN 或代理"
        case .browser: return "默认浏览器 · 需要打开网页时勾选"
        case .messaging: return "通讯应用正在运行 · 接收消息时需要"
        case .active: return "检测到网络连接 · 仍在使用时可勾选"
        case .running: return "正在运行 · 按需选择"
        case .optional: return "按需选择"
        case .background: return "同步、下载或更新可能消耗较多流量"
        }
    }
    static func classify(browser:Bool,running:Bool,connected:Bool,category:String,schemes:Set<String>,program:Program) -> Self {
        if browser { return .browser }
        if program.path == TerminalScope.executable { return .optional }
        guard program.bundle != nil else { return .optional }
        if !schemes.isDisjoint(with:["vnc","rdp","ssh","remotedesktop","screen-sharing"]) {
            return .remote
        }
        if !schemes.isDisjoint(with:["vpn","openvpn","wireguard","tailscale","wg"]) ||
            program.ownerName.lowercased().contains("vpn") { return .tunnel }
        if [.cloud,.updater,.report].contains(ComponentRole.guess(program)) { return .background }
        if running && (category == "public.app-category.social-networking" || !schemes.isDisjoint(with:["im","xmpp","sip","tel"])) {
            return .messaging
        }
        if connected { return .active }
        return running ? .running : .optional
    }
}

struct ProtectionChoice:Identifiable {
    let program:Program
    let reason:ChoiceReason
    var id:String { program.ownerID }
    var title:String { program.displayName }
    var explanation:String {
        if program.path == TerminalScope.executable { return "仅终端主程序 · 命令和脚本需在应用管理另行设置" }
        return program.bundle == nil ? program.purpose : reason.detail
    }
    func matches(_ text:String) -> Bool {
        text.isEmpty || [title,program.name,program.path,explanation].contains { $0.localizedCaseInsensitiveContains(text) }
    }
    // Resolve signatures only on explicit selection. Existing picks retain
    // their exact pins and component choices, including manual exclusions.
    func verifiedPlan(known:[Program]) throws -> FamilyPlan {
        let root = program
        guard root.identifiable, !Policy.isDefault(root),
              Program.resolve(URL(fileURLWithPath:root.bundle ?? root.path))?.id == root.id else {
            throw FlowError.issue("程序已移动或无法识别。请刷新应用列表。")
        }
        var members = [root]
        if root.bundle != nil {
            var seen = Set([root.path])
            for child in root.helpers() + known where child.ownerID == id && seen.insert(child.id).inserted {
                members.append(child)
            }
        }
        let plan = FamilyPlan.check(Family(id:id,main:root,members:members))
        guard plan.suggested.contains(where:{$0.main && $0.key != nil}) else {
            throw FlowError.issue("无法核实「" + title + "」的签名。请在「应用管理」中单独检查，未自动按路径放行。")
        }
        return plan
    }
}

struct ProtectionInventory {
    var running = Set<String>()
    var connected = Set<String>()
    var browser:String?
    var known = [Program]()
    var selected = [Program]()
    var added = [Program]()
    @MainActor static func snapshot(_ m:Model) -> Self {
        var input = Self()
        let workspace = NSWorkspace.shared
        // Ask Launch Services for a handler. This does not open or fetch the URL.
        if let address = URL(string:"https://example.invalid/"),
           let app = workspace.urlForApplication(toOpen:address) {
            input.browser = app.resolvingSymlinksInPath().path
        }
        input.running = Set(workspace.runningApplications.compactMap { app -> String? in
            guard !app.isTerminated, app.activationPolicy == .regular, let url = app.bundleURL else { return nil }
            return url.resolvingSymlinksInPath().path
        })
        input.connected = Set(m.live.keys.compactMap { m.programs[$0]?.ownerID })
        input.known = Array(m.programs.values)
        input.selected = Array(m.ledger.allowed.values)
        input.added = Array(m.ledger.added.values)
        return input
    }

    func scan() -> [ProtectionChoice] {
        var programs = Program.catalog()
        var extra = running
        if let browser { extra.insert(browser) }
        extra.formUnion((added + selected).compactMap(\.bundle))
        extra.formUnion(known.compactMap(\.bundle).filter { connected.contains($0) })
        let knownOwners = Set(programs.map(\.ownerID))
        for path in extra.subtracting(knownOwners) where path.hasSuffix(".app") {
            if let root = Program.resolve(URL(fileURLWithPath:path)) { programs.append(root) }
        }
        return choices(installed:programs + SystemServices.basics.filter { FileManager.default.isExecutableFile(atPath:$0.path) })
    }
    func choices(installed:[Program]) -> [ProtectionChoice] {
        var byOwner = [String:Program]()
        for p in selected + added + installed where p.identifiable && !Policy.isDefault(p) {
            if byOwner[p.ownerID] == nil || p.isMain { byOwner[p.ownerID] = p }
        }
        let previous = Set(selected.map(\.ownerID))
        let choices = byOwner.values.compactMap { p -> ProtectionChoice? in
            let info = p.bundle.flatMap { Bundle(path:$0)?.infoDictionary }
            let identifier = info?["CFBundleIdentifier"] as? String
            if !previous.contains(p.ownerID), let identifier,
               identifier == Bundle.main.bundleIdentifier || identifier == "com.objective-see.lulu.app" { return nil }
            let category = info?["LSApplicationCategoryType"] as? String ?? ""
            let types = info?["CFBundleURLTypes"] as? [[String:Any]] ?? []
            let schemes = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
            let reason = SystemServices.basics.contains(p) ? ChoiceReason.system : ChoiceReason.classify(browser:browser == p.ownerID,running:running.contains(p.ownerID),
                connected:connected.contains(p.ownerID),category:category,schemes:schemes,program:p)
            return ProtectionChoice(program:p,reason:reason)
        }
        return choices.sorted { a,b in
            let left = previous.contains(a.id), right = previous.contains(b.id)
            if left != right { return left }
            if a.reason != b.reason { return a.reason.rawValue < b.reason.rawValue }
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
}

// Sheet edits are independent of sampling, disk writes, and automatic synchronization.
struct ProtectionDraft {
    let original:RuleSelection
    private(set) var choices = Ledger()
    init(_ original:RuleSelection) {
        self.original = original
        original.apply(to:&choices)
    }
    func entries(_ id:String) -> [Program] {
        choices.allowed.values.filter { $0.ownerID == id }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func selected(_ id:String) -> Bool { choices.allowed.values.contains { $0.ownerID == id } }
    func locked(_ id:String) -> Bool { entries(id).contains { original.locks.contains($0.id) } }
    mutating func remove(_ id:String) {
        guard !locked(id) else { return }
        choices.clearOwner(id)
    }
    mutating func restore(_ id:String) -> Bool {
        let existing = original.apps.values.filter { $0.ownerID == id }
        guard !existing.isEmpty else { return false }
        for p in existing {
            choices.allowed[p.id] = p
            choices.pinnedIdentities?[p.id] = original.pins[p.id]
            if p.id == TerminalScope.executable { choices.terminalTree = original.commands }
        }
        return true
    }
    mutating func preselectServices(_ verified:[Program:String]) {
        SystemServices.apply(verified,to:&choices)
    }
    var hasNonSystemChoice:Bool { choices.allowed.values.contains { !SystemServices.basics.contains($0) } }
    mutating func include(_ plan:FamilyPlan, for choice:ProtectionChoice) throws {
        guard !selected(choice.id), !locked(choice.id), plan.suggested.contains(where:{$0.main && $0.program.id == choice.program.id}),
              plan.suggested.allSatisfy({ unit in
                  guard let key = unit.key else { return false }
                  return unit.program.ownerID == choice.id && !Policy.isDefault(unit.program) &&
                      (unit.main || (unit.samePublisher && unit.role.recommended)) &&
                      !Policy.identifiers.contains(key) && key != "*"
              }) else { throw FlowError.issue("不能确认这组应用的身份，请重新检查。") }
        choices.setSuggested(plan)
    }
    func apply(to ledger:inout Ledger) throws {
        let result = choices.selection
        guard original == ledger.selection, hasNonSystemChoice, result.locks == original.locks,
              original.locks.allSatisfy({ result.apps[$0] == original.apps[$0] && result.pins[$0] == original.pins[$0] }),
              !result.commands || original.commands else { throw FlowError.issue("选择或锁定状态已变化，请重新打开保护设置。") }
        try choices.ensurePinned()
        result.apply(to:&ledger)
    }
}
