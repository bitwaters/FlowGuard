import AppKit
import SwiftUI
import Network
import UniformTypeIdentifiers

enum SectionTab: String, CaseIterable {
    case live = "联网监控", library = "应用管理", blocks = "异常诊断", history = "流量统计", setup = "设置"
    var icon:String {
        switch self {
        case .live: return "waveform.path.ecg"
        case .library: return "square.grid.2x2"
        case .blocks: return "stethoscope"
        case .history: return "chart.bar.xaxis"
        case .setup: return "gearshape"
        }
    }
}

@MainActor final class Model: ObservableObject {
    @Published var freeSetup:FreeSetup?
    @Published var freeReview:FreeReview?
    @Published var freeBusy = false
    @Published var freeError = ""
    @Published var freeDraftStrict = false
    @Published var freeNeedsFocus = false
    var freeTask:Task<Void,Never>?
    var freeToken = UUID()
    var assistant = BlockTimeline() {
        willSet {
            // A retry storm changes the counts, not the badges on other pages.
            // Keep the full, current evidence even between traffic refreshes.
            if !coalescingRetries { objectWillChange.send() }
        }
    }
    private var coalescingRetries = false
    func receiveTimeline(_ updated:BlockTimeline) {
        coalescingRetries = tab != .blocks && assistant.trace == nil &&
            updated.partial == assistant.partial && updated.rows.keys == assistant.rows.keys &&
            updated.groups.keys == assistant.groups.keys &&
            updated.rows.allSatisfy { path, row in
                row.attribution == assistant.rows[path]?.attribution &&
                    row.candidates == assistant.rows[path]?.candidates
            }
        defer { coalescingRetries = false }
        assistant = updated
    }
    @Published var services = [KnownService]()
    @Published var launchers = [LauncherHint]()
    var nextToolScan = Date.distantPast
    var nextNewToolCheck = Date.distantPast
    var correlation:DependencySampler?
    var retest:Retest?
    var pendingFiles = [String:KnownService]()
    @Published var checks = NetworkChecks()
    var dnsRequest:UUID?
    @Published var serviceChange:ServiceChange?
    @Published var scanningServices = false
    var health = HealthMonitor()
    var healthProfile:String?
    var healthChecking = false
    var healthEpoch = UUID()
    var nextVitals = Date.distantPast
    var incompleteUntil = Date.distantPast
    @Published var cpuValues = [String:Double]()
    @Published var incidents = [HealthRecord]()
    @Published var healthDetail:String?
    @Published var healthIssue = ""
    @Published var streamFailed = false
    @Published var focusBlock:String?
    var stream:BlockStream?
    var restartStreamAt = Date.distantPast
    var streamTimer:Timer?
    var assistantPopup:((KnownService?)->Void)?
    @Published var preferencesPage = PreferencesPage.general
    @Published var expandedPreference = ""
    @Published var profiles = ProfileList()
    @Published var profileChange:ProfileChange?
    @Published var viewingRules:SavedProfile?
    @Published var aliases = UserDefaults.standard.dictionary(forKey:"FlowGuardProfileAliases") as? [String:String] ?? [:]
    var switchProfile:(ProfileChange)throws->Void = { try $0.perform() }
    var inspectionToken = UUID()
    @Published var tab = SectionTab.live
    @Published var query = ""
    @Published var filter = 0
    @Published var range = 0
    @Published var liveSort = ProgramSort(column:.download)
    @Published var librarySort = ProgramSort(column:.name)
    var listSort:ProgramSort { tab == .library ? librarySort : liveSort }
    func sortBy(_ column:ProgramSort.Column) {
        if tab == .library { librarySort.select(column) }
        else { liveSort.select(column) }
    }
    @Published var stopRequest:StopRequest?
    @Published var handlingStop = false
    @Published var diagnostics:DiagnosticRequest?
    @Published var sharingOffer:SharingOffer?
    @Published var webService:Program?
    var samples:[Int32:ProcessSample] = [:]
    @Published var error: String?
    @Published var showReview = false {
        didSet { if !showReview { clearManualLink() } }
    }
    @Published var manualLink:ImportLink?
    var manualLinkExpiry:Task<Void,Never>?
    @Published var preparing = false
    @Published var busy = false
    @Published var authorized = false
    @Published var waiting = false
    @Published var pausedForFocus = false
    var queuedApproval:SyncReview?
    var quietPolicy = QuietPolicy()
    var backgroundReady: @MainActor () -> Bool = { false }
    var editorInFront: @MainActor () -> Bool = { true }
    @Published var syncing = false
    @Published var syncError = ""
    var client = SyncClient()
    @Published var prerequisites:LuLuReadiness = .checking
    @Published var installPhase:InstallPhase?
    @Published var installIssue = ""
    @Published var offerPinnedVersion = false
    @Published var requestedSetupAccess = false
    var setupObserver = UUID()
    var installTask:Task<Void,Never>?
    @Published var wizard = false
    @Published var setupDialog = false
    @Published var restoring = false
    @Published var setupPhase = ""
    @Published var timing:SyncTiming?
    @Published var setupAccess = false
    var activeOperation:UUID?
    @Published var pendingReview: SyncReview?
    @Published var pathConsent:Program?
    var acceptPath:(()->Void)?
    var started = false
    var scheduled: Task<Void,Never>?
    var waitingForPermission = false
    @Published var notice = ""
    @Published var net = "正在识别网络"
    @Published var costly = false
    @Published var constrained = false
    @Published var firewall = Firewall() {
        didSet { inspectedAt = Date() }
    }
    var inspectedAt:Date?
    var inspectionExpired:Bool { inspectedAt.map { Date().timeIntervalSince($0) > 30 } ?? false }
    var blocksQuit:Bool { installTask != nil || freeBusy || handlingStop || syncing || waiting || preparing || !pending.isEmpty }
    @Published var fault = ""
    @Published var lastRead:Date?
    // One comparison per model revision, shared by all visible rows. Do not
    // cache firewall status, timeouts, or the signature checks used by sync.
    private var cachedPaths:[String]?
    private var cachedDirty:Bool?
    private var cachedVerificationMatch:Bool?
    @Published var ledger = Ledger() {
        didSet { cachedPaths = nil; cachedDirty = nil; cachedVerificationMatch = nil }
    }
    @Published var expanded = Set<String>()
    @Published var indexing = false
    let catalogWatch = CatalogWatch()
    var nextCatalogCheck = Date.distantPast
    var catalogLoaded = false
    var catalogAgain = false
    var installedOwners = Set<String>()
    var recentOwners = Set<String>()
    var catalogVersions = [String:Date]()
    @Published var catalogRevision = 0
    @Published var pending = Set<String>()
    @Published var plans = [String:FamilyPlan]()
    @Published var verifying = Set<String>()
    private var familyCache:[Family]?
    var roots = [String:Program]() { didSet { familyCache = nil } }
    var programs = [String:Program]() { didSet { familyCache = nil } }
    var groupCount: Int { Set(live.keys.map { programs[$0]?.ownerID ?? $0 }).count }
    var groups: [Family] {
        if managing {
            if let familyCache { return familyCache }
            let result = Family.collect(programs,roots:roots)
            familyCache = result
            return result
        }
        let tracked = Set(incidents.filter(\.active).map(\.id))
        let active = programs.filter { live[$0.key] != nil || tracked.contains($0.key) }
        var owners = [String:Program]()
        for p in active.values {
            if let owner = p.bundle, owners[owner] == nil || p.isMain { owners[owner] = p }
        }
        return Family.collect(active,roots:owners)
    }
    var activeDraftCount:Int { ledger.ownerCount }
    var historyByApp:[String:Traffic] { Family.rollup(history) }
    var canEdit:Bool { transitionPrompt == nil && !freeBusy && freeSetup == nil && freeReview == nil && serviceChange == nil && profileChange == nil && !handlingStop && sharingOffer == nil && managing && validState && !wizard && pendingReview == nil && pathConsent == nil &&
        !preparing && !showReview && pending.isEmpty && !setupDialog }
    var live = [String:[Int32]]()
    var terminalChildren = Set<String>()
    var terminalPIDs = [String:Set<Int32>]()
    var speed = [String:Traffic]()
    var session = [String:Traffic]()
    var graph = [Traffic]()
    var meter = DeltaMeter()
    var daily:[String:Traffic] { ledger.days[Ledger.day()] ?? [:] }
    var month:[String:Traffic] { ledger.totals(prefix:String(Ledger.day().prefix(7))) }
    var history:[String:Traffic] { range == 0 ? daily : range == 1 ? month : range == 2 ? session : ledger.week() }
    var rate:Traffic { graph.last ?? Traffic() }
    var selected:[String] {
        if let cachedPaths { return cachedPaths }
        let paths = ledger.allowed.keys.sorted()
        cachedPaths = paths
        return paths
    }
    var verificationMatches:Bool {
        if let cachedVerificationMatch { return cachedVerificationMatch }
        let matches = verifiedSelection == ledger.selection
        cachedVerificationMatch = matches
        return matches
    }
    var dirty:Bool {
        if let cachedDirty { return cachedDirty }
        guard let rules = ledger.lastRules else { return !selected.isEmpty }
        let changed = !ledger.selection.matches(rules) || ledger.lastSelected != selected
        cachedDirty = changed
        return changed
    }
    func setTerminalCommands(_ on:Bool) {
        guard canEdit, !syncing, !locked.contains(TerminalScope.executable), ledger.allowed[TerminalScope.executable] != nil,
              on != ledger.includeTerminalCommands else { return }
        ledger.terminalTree = on
        selectionChanged()
    }
    @Published var lastVerified:Date?
    @Published var ignoredTraffic = Set<String>()
    // Resolve signing identities only for active paths. Never create a rule from this cache.
    @Published var observedKeys = [String:String]()
    var resolving = Set<String>()
    var url:URL { base.appendingPathComponent("State.json") }
    var rulesURL:URL { base.appendingPathComponent(ManagedProfile.name + ".json") }
    let base:URL
    let watch = NWPathMonitor()
    var timer:Timer?
    var count = 0
    var nextInspection = Date.distantPast
    @Published var reviewing = false
    var statusUpdate: ((String)->Void)?
    @Published var validState = true
    @Published var identityIssue:String?
    @Published var verifiedSelection:RuleSelection? {
        didSet { cachedVerificationMatch = nil }
    }
    @Published var cleanupWarning = ""
    var timedOutRules:Policy.SetOfRules?
    var stateBackup:URL?
    init(base:URL? = nil) {
        self.base = base ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("org.flowguard.preview220",isDirectory:true)
        do {
            if FileManager.default.fileExists(atPath:url.path) {
                ledger = try Ledger.readValidated(url)
                freeReviewRequired = ledger.freeBook?.draft != nil
                if dirty { ledger.requiresApproval = true }
                programs = ledger.added.merging(ledger.allowed){ _,b in b }
                for p in ledger.freeBook?.retainedPrograms ?? [] where programs[p.id] == nil { programs[p.id] = p }
                for (path,name) in ledger.names where programs[path] == nil && path.hasPrefix("/") &&
                      FileManager.default.isExecutableFile(atPath:path) {
                    programs[path] = Program(path:path,name:name)
                }
            }
        } catch {
            validState = false
            ledger = Ledger()
            self.error = "无法核实本地数据，已暂停写入和同步。请备份 State.json 后检查文件。"
        }
        wizard = validState && ledger.mode == nil
    }
    @Published var freeReviewRequired = false
    @Published var transitionPrompt:TransitionPrompt?
    @Published var diagnosticPane = 0
    @Published var offeringMonitor=false
    var deferredTransition:ModeDestination?
    var resumeChoice:Bool?
    var startServices:Bool = true
    func start() {
        guard startServices else { return }
        guard !started, ledger.mode != nil || !validState else { return }
        started = true
        if validState { cleanAbandonedImports() }
        checkPermission()
        watch.pathUpdateHandler = { [weak self] path in
            let isCostly = path.isExpensive, low = path.isConstrained
            let type = path.usesInterfaceType(.wifi) ? "Wi-Fi" : (path.usesInterfaceType(.wiredEthernet) ? "有线 / USB" : "网络")
            let title = path.status != .satisfied ? "网络未连接" : (isCostly ? "计费网络" : type)
            DispatchQueue.main.async {
                self?.net = title; self?.costly = isCostly; self?.constrained = low
            }
        }
        watch.start(queue:DispatchQueue(label:"FlowGuard.path"))
        if managing { refreshCatalog(); refreshFirewallIfDue(); scanServices() }
        streamTimer = Timer.scheduledTimer(withTimeInterval:0.5,repeats:true) { [weak self] _ in
            Task { @MainActor in
                self?.assistantTick()
                if self?.freeNeedsFocus == true { self?.resumeFreeIfReady() }
                if self?.pausedForFocus == true { self?.resumeWhenReady() }
            }
        }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval:2,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.checkPermission(); self?.resumeWhenReady(); self?.resumeFreeIfReady(); self?.refreshFirewallIfDue(); self?.checkCatalogIfDue(); self?.sample() }
        }
    }
    func refreshCatalog(_ additions:[Program]? = nil) {
        guard managing else { return }
        if additions == nil && indexing { catalogAgain = true; return }
        let all = additions == nil
        let known = additions ?? Array(ledger.allowed.values) + Array(ledger.added.values) + live.keys.compactMap { programs[$0] }
        var running:[URL] = []
        if all {
            indexing = true
            nextCatalogCheck = Date().addingTimeInterval(tab == .library || setupDialog ? 8 : 45)
            if startServices {
                catalogWatch.start(self)
                running = NSWorkspace.shared.runningApplications.compactMap { app in
                    guard app.activationPolicy == .regular, let url = app.bundleURL, url.pathExtension == "app",
                          !url.path.contains(".app/Contents/") else { return nil }
                    return url
                }
            }
        }
        let previous = catalogVersions, opened = running, discovered = installedOwners
        Task {
            let (index,owners,versions,web) = await Task.detached(priority:.utility) {
                let installed = all ? Program.catalog() + opened.compactMap(Program.resolve) : []
                let owners = Dictionary(installed.map { ($0.ownerID,$0) },uniquingKeysWith:{ first,_ in first })
                var versions = [String:Date]()
                var changed = [Program]()
                for (owner,app) in owners {
                    let u = URL(fileURLWithPath:owner)
                    let date = (try? u.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    versions[owner] = date
                    if !discovered.contains(owner) || previous[owner] != date { changed.append(app) }
                }
                let extra = known.filter { !all || owners[$0.ownerID] == nil || previous[$0.ownerID] == nil }
                var result = FamilyIndex.discover(changed + extra,installed:false)
                if all {
                    for p in SystemServices.catalog { result.programs[p.id] = p }
                }
                return (result,owners,versions,all ? NetworkComponents.webKit() : nil)
            }.value
            if all { indexing = false }
            guard managing else { return }
            if all {
                let different = versions != catalogVersions
                reconcileCatalog(owners)
                if notice == "正在重新扫描应用…" { notice = "已识别 \(owners.count) 个应用。新应用\(freeActive ? "默认允许" : strictActive ? "默认不放行" : "遵循当前防火墙配置")。" }
                catalogVersions = versions
                if different { catalogRevision += 1 }
                webService = web
            }
            roots.merge(index.roots) { _,new in new }
            programs.merge(index.programs) { _,new in new }
            objectWillChange.send()
            for g in groups where expanded.contains(g.id) && g.hasApp && plan(for:g) == nil { prepare(g) }
            if all && catalogAgain { catalogAgain = false; refreshCatalog() }
        }
    }
    func plan(for group:Family) -> FamilyPlan? {
        guard let cached = plans[group.id], cached.paths == group.ids else { return nil }
        return cached
    }
    func prepare(_ group:Family, select:Bool = false) {
        guard managing, group.hasApp else { return }
        if select {
            guard canEdit else { return }
            pending.insert(group.id)
        }
        if verifying.contains(group.id) { return }
        verifying.insert(group.id)
        Task {
            let result = await Task.detached(priority:.userInitiated) { FamilyPlan.check(group) }.value
            verifying.remove(group.id)
            let wantsSelection = pending.remove(group.id) != nil
            guard let fresh = groups.first(where:{ $0.id == group.id }) else { return }
            if result.paths != fresh.ids {
                prepare(fresh, select:wantsSelection); return
            }
            plans[group.id] = result
            for unit in result.units { for item in unit.items { observedKeys[item.id] = unit.key } }
            if wantsSelection {
                if let primary = result.suggested.first(where:{ $0.key == nil && !$0.selected(in:ledger) }) {
                    authorize(primary.program) { [weak self] key in
                        guard let self else { return }
                        var next = self.ledger
                        next.setSuggested(result)
                        next.pinnedIdentities?[primary.program.id] = key
                        self.ledger = next
                        self.selectionChanged()
                    }
                    return
                }
                var draft = ledger
                draft.setSuggested(result)
                applyWithComponents(draft)
            }
        }
    }
    func showDetails(_ id:String) {
        expanded = expanded.contains(id) ? [] : [id]
    }
    func expand(_ group:Family) {
        showDetails(group.id)
        guard expanded.contains(group.id) else { return }
        if managing && !freeView && plan(for:group) == nil { prepare(group) }
    }
    func setFamily(_ group:Family,on:Bool) {
        guard canEdit, on || !protects(group) else { return }
        if on { prepare(group,select:true) }
        else {
            ledger.clearOwner(group.id)
            notice = offline ? "" : "已取消「\(group.title)」整组放行。导入规则后生效。"
            selectionChanged()
        }
    }
    func choose(_ unit:AccessUnit,on:Bool) {
        guard canEdit, !protects(unit) else { return }
        if on && unit.key == nil {
            authorize(unit.program) { [weak self] key in
                guard let self else { return }
                var selected = unit
                selected.key = key
                self.ledger.setUnit(selected,on:true)
                self.selectionChanged()
            }
        } else {
            var draft = ledger
            draft.setUnit(unit,on:on); notice = ""
            applyWithComponents(draft)
        }
    }
    func resetDraft() {
        guard canEdit else { return }
        for path in selected where !locked.contains(path) { ledger.removeSelection(path) }
        if locked.isEmpty { ledger.pinnedIdentities = nil }
        notice = ""; selectionChanged()
    }
    @discardableResult func save() -> Bool {
        guard validState, ledger.mode != nil else { return false }
        do { try ledger.save(url); return true } catch { self.error = "无法保存本机数据。\n" + error.localizedDescription; return false }
    }
    func refreshFirewallIfDue(now:Date = Date()) {
        guard managing, now >= nextInspection, !reviewing, !syncing else { return }
        nextInspection = now.addingTimeInterval(12)
        inspect()
    }
    func inspect() {
        guard managing, !reviewing, !syncing, !freeBusy else { return }
        reviewing = true
        let token = UUID(), includeProfiles = startServices
        inspectionToken = token
        if startServices { authorized = client.trusted() }
        let rules = ledger.lastRules, service = client, selection = ledger.selection
        // A UI change can arrive from the menu bar even while our window
        // is inactive. Keep the same hard expiry and recheck on every use.
        let refreshEarly = startServices && automatic && !offline
        Task {
            let (snapshot,issue,list) = await Task.detached(priority:.utility) {
                let started = SyncTiming.now
                let status = service.inspect(rules)
                let renew = refreshEarly && status.profile == ManagedProfile.name
                let issue = status.profile == FreePolicy.name ? nil : service.verifySelection(selection,renew:renew)
                if renew && issue == nil {
                    for path in Policy.system.keys { _ = try? VerifiedExecutables.shared.refresh(path) }
                }
                // Re-read if a cold verification took appreciable time.
                return (SyncTiming.now - started > 1 ? service.inspect(rules) : status,issue,includeProfiles ? ProfileList.read() : nil)
            }.value
            guard token == inspectionToken else { return }
            reviewing = false
            if syncing || !managing || activeOperation != nil { return }
            guard rules == ledger.lastRules, selection == ledger.selection else { inspect(); return }
            if let list { profiles = list }
            if snapshot.profile != firewall.profile {
                freeTask?.cancel(); freeNeedsFocus = false
                if snapshot.profile != FreePolicy.name { freeDraftStrict = false; if ledger.freeBook?.draft != nil { freeReviewRequired = true } }
                diagnosticPane = 0
                filter = 0; expanded.removeAll(); stopAssistant()
            }
            if notice == "正在核对当前配置…" {
                notice = snapshot.profile.isEmpty ? "未读取到配置，请核对 LuLu。" :
                    "已核对「" + snapshot.profile + "」 · " + Date().formatted(date:.omitted,time:.standard)
            }
            identityIssue = issue
            verifiedSelection = issue == nil && snapshot.profile != FreePolicy.name ? selection : nil
            if snapshot.profile == FreePolicy.name {
                firewall = snapshot
                recoverFreeReceipt(snapshot)
            } else { reconcile(snapshot) }
            reviewInterruptedSwitch()
            if offline {
                cancelQueue(); pendingReview = nil; waitingForPermission = false
                if dirty && ledger.requiresApproval != true { ledger.requiresApproval = true; save() }
            }
            lastVerified = aligned ? Date() : nil
            assistantTick()
            if let choice = resumeChoice, activeProfile != nil {
                resumeChoice = nil
                chooseStrategy(free:choice)
            }
        }
    }
    func sample() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let inheritance = managing && ledger.includeTerminalCommands
                let rows = try await Task.detached(priority:.utility) { try NetReader.sample(checkTerminal:inheritance) }.value
                consume(rows)
                healthTick(validRates:true)
                count += 1
                if count % 6 == 0 { save() }
            } catch {
                samples.removeAll(); speed = [:]; live = [:]; terminalChildren.removeAll(); terminalPIDs.removeAll(); meter = DeltaMeter(); graph.removeAll()
                healthTick(validRates:false)
                fault = error.localizedDescription; statusUpdate?("采集暂停")
            }
        }
    }
    func consume(_ rows:[ProcessSample]) {
        let (amounts,seconds) = meter.consume(rows,now:ProcessInfo.processInfo.systemUptime)
        let priorLive = live
        samples = Dictionary(rows.map { ($0.pid,$0) },uniquingKeysWith:{ first,_ in first })
        live = [:]
        terminalPIDs.removeAll()
        // If another instance of the same executable is running independently,
        // don't mark the whole path as covered by the Terminal rule.
        terminalChildren = Set(rows.filter(\.terminalChild).map { $0.program.path })
            .subtracting(rows.filter { !$0.terminalChild }.map { $0.program.path })
        var newApps = [Program]()
        var checkOwners = Set<String>()
        for row in rows {
            let p = row.program
            if row.terminalChild { terminalPIDs[p.id,default:[]].insert(row.pid) }
            if priorLive[p.id] == nil && observedKeys[p.id] != nil { observedKeys[p.id] = nil }
            live[p.id,default:[]].append(row.pid)
            if programs[p.id] == nil {
                programs[p.id] = p
                if let owner = p.bundle {
                    if roots[owner] == nil { newApps.append(p) }
                    if expanded.contains(owner) { checkOwners.insert(owner) }
                }
            }
            if (amounts[p.id]?.total ?? 0) > 0 { ledger.names[p.id] = programs[p.id]?.name }
        }
        if managing && !newApps.isEmpty { refreshCatalog(newApps) }
        if !checkOwners.isEmpty {
            for g in groups where checkOwners.contains(g.id) { prepare(g) }
        }
        if let trace = assistant.trace, trace.active, let retry = trace.retry,
           !trace.transferred, let lastRead, lastRead >= trace.started, (amounts[retry.id]?.down ?? 0) > 0 {
            assistant.trace?.transferred = true
        }
        speed = amounts.mapValues { $0.perSecond(seconds) }
        for (key,amount) in amounts { session[key] = (session[key] ?? Traffic()) + amount }
        ledger.record(amounts)
        graph.append(amounts.values.reduce(Traffic(),+).perSecond(seconds))
        if graph.count > 45 { graph.removeFirst(graph.count - 45) }
        lastRead = Date(); fault = ""
        if managing { resolveActiveKeys() }
        ignoredTraffic = ignoredTraffic.filter { (speed[$0]?.total ?? 0) > 0 }
        statusUpdate?(menuSpeed)
    }
    func switchTo(_ next:SectionTab) {
        if next != .blocks { diagnosticPane = 0 }
        if next != .blocks { focusBlock = nil }
        tab = next; query = ""; filter = 0; notice = ""; expanded.removeAll()
        if next == .setup { inspect() }
        if next == .library && managing { refreshCatalog() }
    }
    func authorize(_ p:Program,commit:@escaping (String)->Void) {
        do {
            if let key = try client.identity(p.path)?.key { commit(key); return }
            let reviewedPath = LuLuPath.fallback(p.path)
            pathConsent = Program(path:reviewedPath,name:p.name)
            acceptPath = { [weak self] in
                guard let self, self.canEdit else { return }
                do {
                    guard try self.client.identity(p.path) == nil, LuLuPath.fallback(p.path) == reviewedPath else {
                        throw FlowError.issue("程序身份已变化，请重新选择。")
                    }
                    commit(reviewedPath)
                } catch { self.error = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }
    func finishConsent(_ allow:Bool) {
        let action = acceptPath
        pathConsent = nil; acceptPath = nil
        if allow { action?() }
    }
    func toggle(_ p:Program) {
        guard canEdit, p.identifiable, !Policy.isDefault(p), !locked.contains(p.id) else { return }
        if ledger.allowed[p.id] != nil {
            ledger.removeSelection(p.id)
            notice = ""; selectionChanged()
            return
        }
        authorize(p) { [weak self] key in
            guard let self else { return }
            if self.ledger.pinnedIdentities == nil { self.ledger.pinnedIdentities = [:] }
            self.ledger.allowed[p.id] = p
            self.ledger.pinnedIdentities?[p.id] = key
            self.notice = ""; self.selectionChanged()
        }
    }
    func addProgram() {
        guard canEdit else { return }
        let open = NSOpenPanel()
        open.title = "选择应用或后台程序"; open.prompt = "加入列表"
        open.directoryURL = URL(fileURLWithPath:"/Applications")
        open.allowsMultipleSelection = true; open.canChooseDirectories = false
        guard open.runModal() == .OK else { return }
        let found = open.urls.compactMap(Program.resolve)
        for p in found { programs[p.id] = p; ledger.added[p.id] = p }
        if found.count != open.urls.count { error = "已跳过不可执行的文件。请选择 .app 或程序实际使用的可执行文件。" }
        switchTo(.library); filter = 3; refreshCatalog(found); save()
    }
    func visible() -> [Family] {
        let search = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let today = daily, rates = speed, inUse = live, added = ledger.added
        let incidentIDs = Set(incidents.filter(\.active).map(\.id))
        var result = groups.filter { g in
            if tab == .library && !managing && !g.members.contains(where:{inUse[$0.id] != nil}) { return false }
            if tab == .live && (search.isEmpty || !managing) && !g.members.contains(where:{inUse[$0.id] != nil || incidentIDs.contains($0.id)}) { return false }
            guard g.matches(search,live:inUse) else { return false }
            switch filter {
            case 1: return freeView ? !freeBlocked(g) : g.members.contains { access($0).allowed }
            case 2: return !g.hasApp
            case 3: return recentOwners.contains(g.id) || g.members.contains { added[$0.id] != nil }
            case 4: return g.total(rates).total > 0
            case 8: return g.members.count > 1 || g.members.contains { $0.path == TerminalScope.executable }
            case 9: return g.members.contains { inUse[$0.id] != nil }
            case 10: return g.total(rates).total >= 1_000_000
            case 5: return freeView ? freeBlocked(g) : g.members.allSatisfy { $0.identifiable && !access($0).allowed }
            case 6: return g.members.contains { needsAttention($0) }
            default: return true
            }
        }
        // Prefer an app-name hit to incidental helper names such as chrome_crashpad_handler.
        if !search.isEmpty && !search.contains("/") {
            let direct = result.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.members.contains(where:{ $0.name.localizedCaseInsensitiveContains(search) }) }
            if !direct.isEmpty { result = direct }
        }
        let order = listSort
        let values = Dictionary(uniqueKeysWithValues:result.map { group in
            (group.id, order.value(group,rates:rates,today:today,cpu:cpuValues))
        })
        result.sort { a,b in
            let left = values[a.id] ?? 0, right = values[b.id] ?? 0
            if left != right { return order.ascending ? left < right : left > right }
            let cmp = a.title.localizedStandardCompare(b.title)
            if cmp == .orderedSame { return a.id < b.id }
            return order.column == .name && !order.ascending ? cmp == .orderedDescending : cmp == .orderedAscending
        }
        return result
    }
    func historyName(_ id:String) -> String {
        if let main = roots[id] { return main.ownerName }
        if id.hasSuffix(".app") { return URL(fileURLWithPath:id).deletingPathExtension().lastPathComponent }
        return Program(path:id,name:ledger.names[id] ?? URL(fileURLWithPath:id).lastPathComponent).displayName
    }
    func generate() {
        guard canEdit, !automatic else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                try ledger.ensurePinned()
                let current = Array(ledger.allowed.values), pins = ledger.pinnedIdentities ?? [:]
                let paths = selected
                let includeCommands = ledger.includeTerminalCommands
                let makeRules = client.makeRules
                let result = try await Task.detached(priority:.userInitiated) {
                    try TerminalScope.apply(includeCommands,to:makeRules(current,pins))
                }.value
                try ledger.validateSelection(result)
                guard selected == paths else { throw FlowError.issue("选择发生变化，请重新生成。") }
                try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try Policy.encode(result).write(to:rulesURL,options:.atomic)
                try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:rulesURL.path)
                ledger.manualExport = RuleRevision(rules:result,selection:ledger.selection)
                notice = ""
                inspectedAt = .distantPast
                guard save() else { return }
                inspect(); showReview = true
            } catch { self.error = error.localizedDescription }
        }
    }
    func openLuLu() {
        guard managing else { return }
        if LuLuInstaller.absent(Firewall.app) {
            NSWorkspace.shared.open(LuLuRelease.site)
        } else { installOrLaunchLuLu(download:false) }
    }
    func copyPath() {
        guard manualIssue == nil else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rulesURL.path,forType:.string)
        notice = "已复制规则路径"
    }
    func checkExport() {
        guard let plan = exportToCheck else { error = "请先为当前选择生成规则。"; return }
        let pick = NSOpenPanel()
        pick.title = "选择从 LuLu 导出的完整规则"; pick.allowedContentTypes = [.json]; pick.prompt = "核对"
        guard pick.runModal() == .OK, let url = pick.url else { return }
        do {
            guard url.resolvingSymlinksInPath() != rulesURL.resolvingSymlinksInPath() else {
                throw FlowError.issue("请选择从 LuLu 重新导出的完整 JSON 文件。")
            }
            let identical = try Policy.matchesExport(Data(contentsOf:url),plan:plan)
            notice = identical ? "导出文件与本次规则一致。仍需实测新连接。" : "规则不一致。请确认所选配置，并重新导入。"
        } catch { self.error = "无法核对文件。\n" + error.localizedDescription }
    }
}
