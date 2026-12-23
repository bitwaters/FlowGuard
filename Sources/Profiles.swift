import Foundation

enum PreferencesPage:String, CaseIterable {
    case general = "通用", protection = "联网保护", profiles = "配置管理", help = "帮助"
    var symbol:String {
        switch self {
        case .general: return "gearshape"
        case .protection: return "checkmark.shield"
        case .profiles: return "square.3.layers.3d"
        case .help: return "questionmark.circle"
        }
    }
}

// A profile snapshot is for display and compare-before-switch only. It is
// deliberately not a RuleRevision and can never be used as a sync baseline.
struct SavedProfile:Identifiable,Equatable {
    let name:String
    let rules:Policy.SetOfRules
    let preferences:Data
    var id:String { name }
    var dedicated:Bool { name == ManagedProfile.name }
    var entries:[LuRule] { rules.values.flatMap { $0 } }
    var count:Int { rules.values.reduce(0) { $0 + $1.count } }
    var options:[String:Any] {
        (try? PropertyListSerialization.propertyList(from:preferences,format:nil)) as? [String:Any] ?? [:]
    }
    var terminal:String {
        guard let r = rules["com.apple.Terminal"]?.first(where:{ $0.path == TerminalScope.executable && $0.isDisabled == 0 && $0.action == 1 }) else { return "无单独放行" }
        return r.scope == 2 ? "主程序及子进程" : "仅主程序"
    }
    func missing(_ selection:RuleSelection) -> [String] {
        selection.locks.sorted().filter { path in
            guard let key = selection.pins[path], let list = rules[key], list.count == 1, let item = list.first else { return true }
            return !(item.key == key && LuLuPath.matches(item,executable:path) && item.action == 1 && item.isDisabled == 0 &&
                item.endpointAddr == "*" && item.endpointPort == "*" && item.isEndpointAddrRegex == 0 &&
                item.expiration == nil && item.endpointHost == nil && [0,2].contains(item.scope))
        }
    }
    func issue(_ selection:RuleSelection) -> String? {
        let dict = options
        func on(_ key:String) -> Bool { (dict[key] as? NSNumber)?.boolValue == true }
        if dict.isEmpty || on("disabled") || on("blockMode") || on("useAllowList") || on("useBlockList") {
            return "过滤已停用，或有优先级更高的拦截策略。请先在 LuLu 核对。"
        }
        if dedicated && selection.locks.count > 0 && missing(selection).count > 0 {
            return "专用配置缺少锁定项。请从「开启保护」核对后恢复。"
        }
        let denies = entries.filter { $0.isDisabled == 0 && $0.action != 1 }
        if denies.contains(where:{ r in selection.locks.contains(r.path) || selection.locks.contains { selection.pins[$0] == r.key || (r.path.hasSuffix("/*") && $0.hasPrefix(String(r.path.dropLast()))) } }) {
            return "目标配置含锁定程序的拒绝规则，已停止切换。"
        }
        let restricts = (on("passiveMode") && (dict["passiveModeAction"] as? NSNumber)?.intValue != 0) ||
            denies.contains { $0.key == "*" || $0.path == "*" }
        if restricts && !missing(selection).isEmpty { return "部分锁定程序没有完整放行，切换后可能断网。" }
        return nil
    }
    static func read(_ name:String) throws -> Self {
        guard try ProfileCheck.exists(name) else { throw FlowError.issue("配置已移除，请刷新。") }
        let folder = try ProfileCheck.folder(name)
        var prefs = try NSDictionary(contentsOf:folder.appendingPathComponent("preferences.plist"),error:()) as? [String:Any] ?? [:]
        if name == "Default" { prefs.removeValue(forKey:"currentProfile") }
        let url = folder.appendingPathComponent("rules.plist")
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size < 8_000_000 else { throw FlowError.issue("配置文件过大。") }
        let rules = try DiskRule.read(Data(contentsOf:url))
        guard rules.allSatisfy({ key,items in items.allSatisfy { $0.key == key } }) else { throw FlowError.issue("配置中的规则身份不一致。") }
        return Self(name:name,rules:rules,preferences:try PropertyListSerialization.data(fromPropertyList:prefs,format:.xml,options:0))
    }
}

struct ProfileList {
    var items:[SavedProfile] = []
    var unreadable:[String] = []
    static func read() -> Self {
        var result = Self()
        let names = (try? FileManager.default.contentsOfDirectory(atPath:ProfileCheck.profiles.path)) ?? []
        for name in ["Default"] + names.sorted().filter({ !$0.hasPrefix(".") && $0.caseInsensitiveCompare("Default") != .orderedSame }) {
            do { result.items.append(try SavedProfile.read(name)) }
            catch { result.unreadable.append(name) }
        }
        return result
    }
}

struct ProfileChange:Identifiable {
    let id = UUID()
    let source:SavedProfile
    let target:SavedProfile
    let selection:RuleSelection
    var repair:LockRefresh? = nil
    var folder:URL? = nil
    func validate(current:String,read:(String)throws->SavedProfile) throws {
        guard source.name != target.name, current == source.name, try read(current) == source,
              try read(target.name) == target else { throw FlowError.issue("配置或规则已变化，请刷新后重新确认。") }
        if target.dedicated && !target.strictOptions { throw FlowError.issue("严格白名单策略与预期不符。") }
        if let reason = target.issue(selection) { throw FlowError.issue(reason) }
    }
    func perform() throws {
        let before = Firewall.inspect(nil)
        guard before.version == LuLuRelease.version, before.enabled, !before.pendingRemoval, !before.extensionUnknown, before.profile == source.name else { throw FlowError.issue("请核对 LuLu 版本、扩展与当前配置。") }
        for path in selection.locks {
            guard let pin = selection.pins[path], (try VerifiedExecutables.shared.read(path)?.key ?? LuLuPath.fallback(path)) == pin else {
                throw FlowError.issue("锁定程序的身份发生变化，请先核对。")
            }
        }
        try validate(current:ProfileCheck.current(),read:SavedProfile.read)
        var issued=false
        do {
        try ProfileControls().switchExisting(from:source.name,to:target.name) {
            try validate(current:ProfileCheck.current(),read:SavedProfile.read)
        }
        issued=true
        guard try ProfileCheck.current() == target.name, try SavedProfile.read(target.name) == target,
              try SavedProfile.read(source.name) == source else {
            throw FlowError.issue("切换后配置内容发生变化。请在 LuLu 核对当前规则。")
        }
        let result = Firewall.inspect(target.rules)
        guard result.profile == target.name, result.enabled, !result.extensionUnknown, !result.pendingRemoval,
              !target.dedicated || (result.validationIssue == nil && result.matches),
              target.name != FreePolicy.name || (result.passiveAllow && result.warnings.isEmpty && result.installed.map { Policy.compare($0,target.rules) } == true)
        else { throw FlowError.issue("目标配置的实际策略核验失败。") }
        if let repair {
            try repair.validate()
            guard let folder, target.name==FreePolicy.name, FreePolicy.options(target),
                  Policy.compare(repair.before,target.rules),
                  repair.protectedKeys==Set(selection.locks.compactMap{selection.pins[$0]}) else { throw FreePolicy.changed }
            let transfer=FreeTransfer(before:repair.before,after:repair.after,repair:repair)
            let receipt=try transfer.commit(base:folder)
            try transfer.check(receipt,expected:repair.after)
        }
        } catch {
            let reason = error.localizedDescription
            guard issued || error is SwitchSubmitted, (try? ProfileCheck.current()) == target.name else { throw error }
            do {
                try ProfileControls().switchExisting(from:target.name,to:source.name) {
                    guard try SavedProfile.read(source.name) == source else { throw FreePolicy.changed }
                }
                guard try ProfileCheck.current()==source.name,try SavedProfile.read(source.name)==source else { throw FreePolicy.changed }
            } catch { throw FlowError.issue(reason + " 未确认回退，请在 LuLu 核对当前配置。") }
            throw FlowError.issue(reason + " 已切回原配置。")
        }
    }
}

@MainActor extension Model {
    var activeProfile:SavedProfile? { profiles.items.first { $0.name == firewall.profile } }
    func profileTitle(_ name:String) -> String {
        aliases[name] ?? (name == FreePolicy.name ? "自由联网" : name == ManagedProfile.name ? "严格白名单" : name)
    }
    func renameProfile(_ name:String,to label:String) {
        var copy = aliases
        let value = label.trimmingCharacters(in:.whitespacesAndNewlines)
        if value.isEmpty || value == name { copy.removeValue(forKey:name) }
        else {
            guard value.count <= 24, ProfileCheck.valid(value),
                  !profiles.items.contains(where:{ $0.name != name && [$0.name,profileTitle($0.name)].contains(where: { $0.localizedCaseInsensitiveCompare(value) == .orderedSame }) })
            else { error = "请用不重复的简称，最多 24 个字。"; return }
            copy[name] = value
        }
        aliases = copy
        UserDefaults.standard.set(copy,forKey:"FlowGuardProfileAliases")
    }
    func settings(_ page:PreferencesPage) {
        preferencesPage = page
        switchTo(.setup)
    }
    var switchIssue:String? {
        if !managing { return "请先切换到联网管理模式。" }
        if ledger.switchJournal != nil { return "请刷新核对上次切换结果。" }
        if blocksQuit || pausedForFocus || !canEdit || stopRequest != nil || diagnostics != nil || viewingRules != nil || activeOperation != nil { return "有操作尚未完成，请先完成或取消。" }
        if ledger.freeBook?.draft != nil { return "请先同步或撤销自由联网更改。" }
        if ledger.pendingImport != nil { return "上次导入尚未核对，请先重新核对规则。" }
        if dirty && !offline { return "请先应用或撤销白名单修改，再切换配置。" }
        if !client.trusted() { return "切换配置需要辅助功能权限，请前往「设置 → 联网保护」授权。" }
        if firewall.version != LuLuRelease.version || !firewall.enabled { return "请先启用 LuLu 4.6.0 的网络扩展。" }
        if activeProfile == nil { return "当前配置还未核实，请刷新配置。" }
        return nil
    }
    func requestProfile(_ target:SavedProfile) {
        if needsDecision(.profile(target)) { return }
        if let issue = switchIssue { error = issue; return }
        guard let source = activeProfile, source.name != target.name else { return }
        if target.name == FreePolicy.name, let pending = ledger.freeBook?.creationBaseline,
           ledger.freeBook?.origin == source.name, Policy.compare(target.rules,pending), FreePolicy.options(target),
           let expected = ledger.freeBook?.installed, !Policy.compare(expected,target.rules) {
            offerFree(); return
        }
        var repair:LockRefresh?
        if target.name == FreePolicy.name {
            do { repair=try LockRefresh.prepare(target,ledger:ledger) }
            catch { self.error=error.localizedDescription;return }
        }
        if target.dedicated {
            do { try target.verifyStrict(ledger) }
            catch { self.error=error.localizedDescription; return }
        }
        profileChange = ProfileChange(source:source,target:target,selection:ledger.selection,repair:repair,folder:base)
    }
    func changeProfile(_ change:ProfileChange) {
        guard profileChange?.id == change.id else { return }
        profileChange = nil
        if let issue = switchIssue ?? change.target.issue(change.selection) { error = issue; return }
        guard ledger.selection == change.selection, activeProfile == change.source, profiles.items.contains(change.target) else { error = "配置已变化，请重新确认。"; return }
        if change.target.dedicated {
            do { try change.target.verifyStrict(ledger) } catch { self.error=error.localizedDescription;return }
        }
        if change.target.name==FreePolicy.name {
            do { guard try LockRefresh.prepare(change.target,ledger:ledger)==change.repair else { throw FreePolicy.changed } }
            catch { self.error=error.localizedDescription;return }
        }
        ledger.switchJournal=PendingSwitch(source:change.source.name,target:change.target.name,creating:false,repair:change.repair)
        guard save() else { ledger.switchJournal=nil;return }
        cancelQueue()
        waitingForPermission = false
        syncing = true; setupPhase = "正在切换配置"
        let last = ledger.lastRules, service = client, operation = switchProfile, includeCatalog = startServices
        inspectionToken = UUID()
        reviewing = false
        Task {
            let (problem,snapshot,catalog) = await Task.detached(priority:.userInitiated) {
                var message:String?
                do { try operation(change) } catch { message = error.localizedDescription }
                return (message,service.inspect(last),includeCatalog ? ProfileList.read() : nil)
            }.value
            if let catalog { profiles = catalog }
            syncing = false; setupPhase = ""
            lastVerified = nil; verifiedSelection = nil
            freeTask?.cancel(); freeNeedsFocus = false; freeDraftStrict = false; freeError = ""
            stopAssistant(); firewall = snapshot; filter = 0; expanded.removeAll()
            diagnosticPane=0
            finishJournal()
            if let problem { error = problem }
            else if snapshot.profile != change.target.name || (change.repair == nil ? activeProfile != change.target : ledger.freeBook?.installed != change.repair?.after) {
                error = "未确认目标配置，未提交白名单。请在 LuLu 核对。"
            } else {
                syncError = ""
                ledger.preferFree = freeActive
                save()
                notice = freeActive ? "已切换到自由联网。未禁止的应用可以联网。" : "已切换到「" + profileTitle(change.target.name) + "」。" + (offline ? "专用白名单同步已暂停。" : "已保留专用白名单。")
            }
            inspect()
        }
    }
}
