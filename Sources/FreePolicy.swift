import Foundation

// The two rule languages are deliberately disjoint. A free plan has no
// wildcard. A strict revision can never pass the free importer or vice versa.
struct FreeBook:Codable,Equatable {
    typealias Rules = Policy.SetOfRules
    let origin:String
    var installed:Rules
    var draft:Rules?
    var mode:SyncMode = .smart
    // Only an exact UUID match permits resuming an interrupted first import.
    var creationBaseline:Rules?
    var effective:Rules { draft ?? installed }
    var programs:[Program] { Self.denied(in:effective) }
    var installedPrograms:[Program] { Self.denied(in:installed) }
    var retainedPrograms:[Program] { installedPrograms + programs }
    static func denied(in rules:Rules) -> [Program] {
        rules.values.compactMap { items in
            guard let r = items.first, r.action == 0 else { return nil }
            return Program(path:LuLuPath.executable(r.path),name:r.name)
        }
    }
    func validate() throws {
        guard ProfileCheck.valid(origin), origin != FreePolicy.name else { throw FreePolicy.changed }
        try FreePolicy.validate(installed)
        if let creationBaseline {
            try FreePolicy.validate(creationBaseline)
            guard creationBaseline.count == Policy.system.count else { throw FreePolicy.changed }
        }
        if let draft { try FreePolicy.transition(installed,draft) }
    }
    mutating func reconcile(_ actual:Rules) throws {
        try validate()
        if let draft, Policy.compare(actual,draft) { installed = draft; self.draft = nil }
        else if !Policy.compare(actual,installed) { throw FreePolicy.changed }
    }
}

enum FreePolicy {
    typealias Rules = Policy.SetOfRules
    static let name = "FlowGuard Free"
    static var changed:FlowError { .issue("自由联网配置、规则或权限已变化，未继续写入。请刷新核对。") }
    static func validate(_ rules:Rules) throws {
        try TerminalScope.check(rules)
        guard rules["*"] == nil, Policy.hasSystemRules(rules), Policy.compare(rules,rules) else { throw changed }
        for (key,list) in rules where !Policy.identifiers.contains(key) {
            guard let r = list.first, r.type == 3, [0,1].contains(r.action), !key.isEmpty,
                  UUID(uuidString:r.uuid) != nil, r.path.hasPrefix("/"), !r.path.contains("*"),
                  !key.contains("*"), r.endpointPort == "*", (r.csInfo?.key ?? r.path) == key,
                  r.csInfo == nil || r.csInfo?.signatureStatus == 0 else { throw changed }
        }
    }
    static func transition(_ old:Rules,_ plan:Rules) throws {
        try validate(old); try validate(plan)
        guard old.filter({ $0.value.first?.action == 1 }) == plan.filter({ $0.value.first?.action == 1 }) else { throw changed }
    }
    static func options(_ p:SavedProfile) -> Bool {
        let dict = p.options
        func n(_ key:String) -> Int? { (dict[key] as? NSNumber)?.intValue }
        return p.name == name && n("passiveMode") == 1 && n("passiveModeAction") == 0 &&
            n("passiveModeRules") == 0 && n("allowDNS") == 1 && n("allowLocalHost") == 0 &&
            ["blockMode","disabled","useAllowList","useBlockList","allowApple","allowInstalled","allowSimulatorApps"].allSatisfy { (n($0) ?? 0) == 0 }
    }
    static func baseline(_ profile:SavedProfile) throws -> [LuRule] {
        let options = profile.options
        func on(_ k:String) -> Bool { (options[k] as? NSNumber)?.boolValue == true }
        guard !options.isEmpty, !on("blockMode"), !on("disabled"), !on("useAllowList"), !on("useBlockList"),
              !on("passiveMode") || (options["passiveModeAction"] as? NSNumber)?.intValue == 0,
              profile.rules["*"] == nil else {
            throw FlowError.issue("原配置有全局限制或地址列表，无法安全转为默认允许。请先核对原配置。")
        }
        let denies = profile.entries.filter { $0.isDisabled == 0 && $0.action == 0 }
        for r in denies {
            guard profile.rules[r.key]?.count == 1, r.type == 3, r.scope == 0, !Policy.identifiers.contains(r.key),
                  r.endpointPort == "*", r.path.hasPrefix("/"), !r.path.contains("*"), !r.key.contains("*"),
                  Policy.compare([r.key:[r]],[r.key:[r]]) else {
                throw FlowError.issue("原配置有按地址、目录或范围限制的规则，无法自动继承。未切换配置。")
            }
        }
        return denies.sorted { $0.key < $1.key }
    }
    static func protectedRules(_ source:SavedProfile, selection:RuleSelection) throws -> Rules {
        let pins = selection.locks.compactMap { selection.pins[$0] }
        guard Set(pins).count == selection.locks.count, source.missing(selection).isEmpty || source.name != ManagedProfile.name else { throw changed }
        var allow = Rules()
        for path in selection.locks {
            guard let key = selection.pins[path], let p = selection.apps[path] else { throw changed }
            if let rule = source.rules[key]?.first, rule.action == 1, LuLuPath.matches(rule,executable:path), rule.type == 3 {
                allow[key] = [rule]
            } else {
                let generated = try Policy.generate([p],pins:selection.pins)
                guard let rule = generated[key] else { throw changed }
                allow[key] = rule
            }
        }
        if source.name == ManagedProfile.name, TerminalScope.includesCommands(source.rules) {
            allow[TerminalScope.identifier] = source.rules[TerminalScope.identifier]
        }
        return allow
    }
    static func plan(_ setup:FreeSetup) throws -> Rules {
        let inherited = try baseline(setup.base)
        guard setup.inherit.isSubset(of:Set(inherited.map(\.key))) else { throw changed }
        var rules = try Policy.generate([])
        rules["*"] = nil
        let locks = try protectedRules(setup.source,selection:setup.selection)
        for (key,list) in locks { rules[key] = list }
        for deny in inherited where setup.inherit.contains(deny.key) {
            guard rules[deny.key] == nil, let p = Program.resolve(URL(fileURLWithPath:deny.path)),
                  let rule = try blocking(p), deny.key == rule.key else {
                throw FlowError.issue("无法继承「" + deny.name + "」，可能与受保护程序冲突或程序已移动。请核对后再试。")
            }
            rules[rule.key] = [rule]
        }
        try validate(rules)
        try SetupSafety.identities(rules)
        return rules
    }
    static func blocking(_ p:Program) throws -> LuRule? {
        guard p.identifiable, !Policy.isDefault(p), !p.path.contains("*"), !p.path.contains("\n"),
              let resolved = Program.resolve(URL(fileURLWithPath:p.path)), resolved.id == p.id,
              p.ownerID != Bundle.main.bundlePath, p.ownerID != "/Applications/LuLu.app",
              !p.path.hasPrefix("/Library/SystemExtensions/") else { throw changed }
        let identity = try VerifiedExecutables.shared.read(p.path)
        let key = identity?.key ?? LuLuPath.fallback(p.path)
        guard !Policy.identifiers.contains(key), !key.contains("*") else { throw changed }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return LuRule(key:key,path:identity?.key == nil ? key : p.path,name:p.name,action:0,csInfo:identity?.key == nil ? nil : identity,creation:formatter.string(from:Date()))
    }
    static func edit(_ before:Rules, programs:[Program],allow:Bool, locks:RuleSelection) throws -> Rules {
        try validate(before)
        var next = before
        let protectedKeys = Set(locks.locks.compactMap { locks.pins[$0] })
        for p in programs {
            if allow {
                let recorded = before.values.compactMap(\.first).first {
                    $0.action == 0 && LuLuPath.matches($0,executable:p.path)
                }?.key
                let key:String
                if let recorded { key = recorded }
                else { key = try VerifiedExecutables.shared.read(p.path)?.key ?? LuLuPath.fallback(p.path) }
                if before[key]?.first?.action == 0 { next[key] = nil }
            } else {
                guard let r = try blocking(p), !locks.locks.contains(p.path),
                      !protectedKeys.contains(r.key), next[r.key]?.first?.action != 1 else { throw changed }
                if next[r.key] == nil { next[r.key] = [r] }
            }
        }
        try transition(before,next)
        return next
    }
}

struct FreeSetup:Identifiable {
    let id = UUID()
    let source:SavedProfile
    let base:SavedProfile
    let selection:RuleSelection
    var inherit:Set<String>
    var retry:SavedProfile? = nil
    var restrictions:[LuRule] { (try? FreePolicy.baseline(base)) ?? [] }
    func verifySource() throws {
        guard try ProfileCheck.current() == source.name, try SavedProfile.read(source.name) == source,
              try SavedProfile.read(base.name) == base else { throw FreePolicy.changed }
        if let retry {
            guard try SavedProfile.read(FreePolicy.name) == retry, FreePolicy.options(retry),
                  retry.count == Policy.system.count, Policy.hasSystemRules(retry.rules) else { throw FreePolicy.changed }
        } else if try ProfileCheck.exists(FreePolicy.name) { throw FreePolicy.changed }
    }
}

struct FreeReview:Identifiable {
    let id = UUID()
    let book:FreeBook
    let next:Policy.SetOfRules
    let title:String
    let allow:Bool
    let entries:[LuRule]
}

struct FreeTransfer {
    typealias Rules = Policy.SetOfRules
    let before:Rules
    let after:Rules
    var creating = false
    var repair:LockRefresh? = nil
    func check(_ state:Firewall,expected:Rules) throws {
        try FreePolicy.validate(after)
        if creating {
            guard before.count == Policy.system.count, Policy.hasSystemRules(before) else { throw FreePolicy.changed }
        } else if let repair {
            try repair.validate()
            guard repair.before==before,repair.after==after else { throw FreePolicy.changed }
        } else { try FreePolicy.transition(before,after) }
        guard state.profile == FreePolicy.name, state.version == LuLuRelease.version, state.enabled, !state.extensionUnknown,
              !state.pendingRemoval, state.warnings.isEmpty, state.passiveAllow, !state.passiveDeny, state.systemVerified,
              let actual = state.installed, Policy.compare(actual,expected) else { throw FreePolicy.changed }
    }
    func verifyIdentities() throws {
        // Only carry a missing executable forward when its original denial,
        // identity, scope and exact revision are unchanged. Never reuse an allow.
        let present = after.filter { k,v in
            guard !creating, let r = v.first, r.action == 0, before[k] == v else { return true }
            do { _ = try FileManager.default.attributesOfItem(atPath:r.path); return true }
            catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return false }
            catch { return true }
        }
        try SetupSafety.identities(present)
    }
    func commit(base:URL) throws -> Firewall {
        let source = Firewall.inspect(before)
        try check(source,expected:before)
        let target = try SavedProfile.read(FreePolicy.name)
        guard FreePolicy.options(target),Policy.compare(target.rules,before) else { throw FreePolicy.changed }
        try verifyIdentities()
        if Policy.compare(before,after) { return source }
        let bytes = try Policy.encode(after)
        return try Staging.withFile(bytes,under:base) { file in
            try LuLuImport.submit(file,bytes:bytes,before:source,plan:after,initial:false,free:self)
        }
    }
}
