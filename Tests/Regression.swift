import Foundation

// Use an in-memory stand-in. No calls to the installed firewall, Desktop or accessibility APIs.
final class Fixture {
    typealias Rules = Policy.SetOfRules
    var saved:Rules = [:]
    var destinations = [String]()
    var readCount = 0
    var trusted = true
    var profile = ManagedProfile.name
    var failReadback = false
    static let main = Program(path:"/Applications/Example.app/Contents/MacOS/Example",name:"Example")
    static let terminal = Program(path:TerminalScope.executable,name:"Terminal")
    static let helper = Program(path:"/Applications/Example.app/Contents/Helpers/Helper",name:"Helper")
    static func identity(_ path:String) -> Identity {
        let key = Policy.system[path] ?? (path == TerminalScope.executable ? TerminalScope.identifier : "org.example." + URL(fileURLWithPath:path).lastPathComponent)
        return Identity(signatureIdentifier:key,signatureSigner:1,signatureAuthorities:[])
    }
    static func plan(_ programs:[Program],_ pins:[String:String]) throws -> Rules {
        var plan:Rules = ["*":[LuRule(key:"*",path:"*",name:"Block",action:0)]]
        for (path,key) in Policy.system {
            plan[key] = [LuRule(key:key,path:path,name:key,type:0,action:1,csInfo:identity(path))]
        }
        for p in programs {
            let id = identity(p.path), key = id.key!
            guard pins[p.id] == key else { throw FlowError.issue("pin changed") }
            plan[key] = [LuRule(key:key,path:p.path,name:p.name,action:1,csInfo:id)]
        }
        return plan
    }
    init() throws {
        saved = try Self.plan([],[:])
        saved["*"] = nil
    }
    func inspect(_ expected:Rules?) -> Firewall {
        readCount += 1
        var state = Firewall()
        state.version = "4.6.0"; state.enabled = true; state.profile = profile
        guard profile == ManagedProfile.name else { return state }
        state.installed = saved; state.systemVerified = Policy.hasSystemRules(saved)
        state.passiveDeny = true; state.strict = true
        state.stockOnly = saved.count == Policy.system.count && state.systemVerified
        state.matches = expected.map { Policy.compare(saved,$0) } ?? false
        return state
    }
    func install(_ file:URL,_ bytes:Data,_ before:Firewall,_ proposed:Rules) throws -> Firewall {
        try SyncGuard.unchanged(inspect(nil),since:before)
        guard try Data(contentsOf:file) == bytes, try Policy.matchesExport(bytes,plan:proposed),
              profile == ManagedProfile.name else { throw FlowError.issue("wrong import") }
        destinations.append(profile)
        if !failReadback { saved = proposed }
        return inspect(proposed)
    }
    var service:SyncClient {
        var c = SyncClient()
        c.trusted = { self.trusted }
        c.inspect = inspect
        c.makeRules = Self.plan
        c.identity = { Self.identity($0) }
        c.apply = install
        c.delay = 15_000_000
        c.mergeDelay = 25_000_000
        return c
    }
}

@main @MainActor struct Regression {
    static var count = 0
    static func check(_ condition:Bool,_ label:String) {
        guard condition else { fatalError("FAIL " + label) }
        count += 1
        print("OK \(count)  \(label)")
    }
    static func rejects(_ label:String,_ body:() throws -> Void) {
        do { try body(); fatalError("accepted " + label) }
        catch { check(true,label) }
    }
    static func wait(_ model:Model) async throws {
        for _ in 0..<500 {
            if !model.blocksQuit && !model.reviewing { return }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        fatalError("asynchronous operation timed out")
    }
    static func main() async throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("Tests").resolvingSymlinksInPath()
        let fm = FileManager.default
        let fake = try Fixture()
        try await checkRC2(root.deletingLastPathComponent())
        try checkLayout(root.deletingLastPathComponent())
        try await checkAssistant(root.deletingLastPathComponent())
        try checkDependencies(root.deletingLastPathComponent())
        try checkProcessEvents(root.deletingLastPathComponent())
        try checkFree(root.deletingLastPathComponent())
        try checkDiscovery(root.deletingLastPathComponent())
        try await checkProfiles(root.deletingLastPathComponent())
        let m = Model(base:root)
        m.startServices = false
        m.ledger.managedByThisInstallation = true; m.client = fake.service
        let app = Fixture.main, helper = Fixture.helper, term = Fixture.terminal
        do {
            var status = Firewall()
            let id = "VBG97UB4TA\tcom.objective-see.lulu.extension (4.6.0/4.6.0) LuLu "
            let stopped = id + "[terminated waiting to uninstall on reboot]"
            let active = "*\t*\t" + id + "[activated enabled]"
            status.detectExtension(nil)
            check(status.extensionUnknown && status.validationIssue != nil,"extension query unavailable")
            status.detectExtension(stopped)
            check(status.pendingRemoval && !status.enabled && status.validationIssue != nil,"terminated extension is not active")
            status.detectExtension(stopped + "\n" + active)
            check(status.enabled && !status.pendingRemoval && status.title.contains("仍在运行") && status.validationIssue != nil,"active orphan is visible alongside retired record")
            status.version = "4.6.0"
            check(status.validationIssue != nil,"no active profile cannot sync")
            status.detectExtension(active.replacingOccurrences(of:".extension ",with:".extension.fake "))
            check(!status.enabled,"a similar extension identifier cannot authorize imports")
            let first = Model(base:root.appendingPathComponent("initial-allow"))
            let fixture = try Fixture()
            first.startServices = false
            first.ledger.managedByThisInstallation = true; first.client = fixture.service
            first.client.inspect = { expected in
                var value = fixture.inspect(expected)
                value.passiveDeny = false; value.passiveAllow = true
                value.stockOnly = false; value.strict = false
                return value
            }
            first.chooseMode(.manage)
            first.generate(); try await wait(first)
            check(first.manualIssue != nil,"empty first import cannot switch from allow to block")
            first.showReview = false
            first.toggle(app); first.generate(); try await wait(first)
            check(first.firewall.canStageFirstImport && first.manualIssue == nil && first.enableIssue != nil && !first.rulesConfirmed,"verified stock allow only permits manual staging")
            let desktop = root.appendingPathComponent("SampleDesktop")
            try fm.createDirectory(at:desktop,withIntermediateDirectories:true)
            try first.makeManualLink(on:desktop)
            let name = first.manualLink!.link
            let linked = try Data(contentsOf:name)
            let actual = try Data(contentsOf:first.rulesURL)
            check(linked == actual,"desktop shortcut opens validated draft")
            first.showReview = false
            check(first.manualLink == nil && !fm.fileExists(atPath:name.path) && fm.fileExists(atPath:first.rulesURL.path),"closing review only removes temporary link")
            first.showReview = true
            try first.makeManualLink(on:desktop,duration:1_000_000)
            let expired = first.manualLink!.link
            try await Task.sleep(nanoseconds:50_000_000)
            check(first.manualLink == nil && !fm.fileExists(atPath:expired.path),"manual shortcut expires")
            try first.makeManualLink(on:desktop)
            let swapped = first.manualLink!.link
            try fm.removeItem(at:swapped)
            try Data([1]).write(to:swapped)
            first.clearManualLink()
            check(fm.fileExists(atPath:swapped.path),"manual cleanup preserves unrelated replacement")
            fixture.profile = "Default"
            first.inspect(); try await wait(first)
            rejects("manual link unavailable on Default") { try first.makeManualLink(on:desktop) }
            fixture.profile = ManagedProfile.name
            first.inspect(); try await wait(first)
            try first.makeManualLink(on:desktop)
            first.enableSync()
            check(!first.automatic && fixture.destinations.isEmpty,"allow phase cannot auto-import")
            rejects("strict preflight rejects allow mode") { try SyncGuard.preflight(first.firewall,first.ledger) }
            var candidate = first.firewall
            candidate.warnings = ["unexpected setting"]
            check(!candidate.canStageFirstImport,"unsafe setting blocks first import")
            candidate = first.firewall; candidate.passiveAllow = false
            check(!candidate.canStageFirstImport,"passive action and no-create must be confirmed")
            candidate = first.firewall; candidate.profile = "Default"
            check(!candidate.canStageFirstImport,"no staging on Default")
            candidate = first.firewall; candidate.version = "4.5.0"
            check(!candidate.canStageFirstImport,"wrong version cannot stage")
            fixture.saved = first.ledger.manualExport!.rules
            first.inspect(); try await wait(first)
            check(first.manualLink == nil,"successful manual readback removes shortcut")
            check(first.manualIssue != nil && !first.rulesConfirmed && !first.firewall.canStageFirstImport,"non-stock rules cannot enter staging or confirm in allow mode")
            first.ledger.managedByThisInstallation = true; first.client = fixture.service
            first.inspect(); try await wait(first)
            check(first.rulesConfirmed && first.enableIssue == nil,"strict recheck promotes exact first export")
        }
        check(m.wizard && m.ledger.mode == nil && m.selected.isEmpty && m.locked.isEmpty,"clean first launch")
        check(!m.automatic && !m.canEdit && !m.ledger.includeTerminalCommands,"no implicit permissions")
        check(Model().base.lastPathComponent == "org.flowguard.preview220","isolated support directory")
        m.start()
        check(!m.started && !m.blocksQuit && !m.save() && !fm.fileExists(atPath:m.url.path),"quit without a mode leaves no state file")
        let fresh = Model(base:root)
        fresh.start()
        check(fresh.wizard && !fresh.started && !fresh.automatic,"reopen after quit shows first run without services")
        m.waiting = true
        check(m.blocksQuit,"pending sync still blocks termination")
        m.waiting = false
        m.preparing = true
        check(m.blocksQuit,"rule preparation still blocks termination")
        m.preparing = false
        m.syncing = true
        check(m.blocksQuit,"active import still blocks termination")
        m.syncing = false
        m.pending.insert("test")
        check(m.blocksQuit,"pending component review still blocks termination")
        m.pending.removeAll()
        m.chooseMode(.monitor)
        m.client.trusted = { fatalError("monitor called AX") }
        m.inspect(); m.checkPermission(); m.enableSync(); m.toggle(app); m.switchTo(.library); m.queueSync()
        check(m.tab == .library && !m.canEdit && fake.readCount == 0 && !m.automatic && m.selected.isEmpty,"monitor offers read-only active applications without firewall calls")
        m.switchTo(.live)
        let copy = Model(base:root)
        check(!copy.wizard && !copy.managing && !copy.automatic,"wizard result persists")
        let csv = ",bytes_in,bytes_out,\nExample,Tool.42,500,100,\ninvalid.0,5,1,\n"
        let rows = try NetReader.parse(csv) { pid,name in (app,100) }
        check(rows.count == 1 && rows[0].pid == 42,"nettop CSV, dotted or comma names and invalid PID")
        rejects("invalid metrics rejected") { _ = try NetReader.parse("bad") { _,_ in (app,100) } }
        var meter = DeltaMeter()
        check(meter.consume(rows,now:3,wall:100).0[app.id]?.total == 0,"initial sample is a baseline")
        let next = ProcessSample(pid:42,started:100,program:app,bytes:Traffic(down:1500,up:200))
        check(meter.consume([next],now:5,wall:102).0[app.id]?.total == 1100,"account deltas only")
        check(meter.consume(rows,now:7,wall:104).0[app.id]?.total == 0,"counter reset")
        m.consume(rows); m.speed[app.id] = Traffic(down:950_000,up:60_000)
        check(m.alerts.first == app && m.visible().first?.main == app,"high traffic reminder and monitor grouping")
        check(Family.rollup([app.id:Traffic(down:123),helper.id:Traffic(up:456)])[app.ownerID]?.total == 579,"group helper traffic")
        m.ledger.managedByThisInstallation = true; m.client = fake.service
        m.chooseMode(.manage)
        check(m.managing && !m.automatic && m.canEdit && m.offline,"management begins as an offline draft")
        m.firewall = fake.inspect(nil)
        check(m.enableIssue != nil,"empty draft cannot enable automatic imports")
        m.toggle(app); m.toggle(helper); m.toggleLock([app.id])
        m.resetDraft()
        check(m.selected == [app.id] && m.locked.contains(app.id),"optional user locks survive bulk clear")
        m.toggle(app)
        check(m.selected == [app.id],"locked item resists individual removal")
        m.toggleLock([app.id]); m.toggle(helper)
        for other in ["Default","Other","FlowGuard","FlowGuard 2","flowguard",""] {
            var state = fake.inspect(nil); state.profile = other
            m.firewall = state; m.enableSync()
            check(!m.automatic && !m.canShowOK && !SyncGuard.known(state,m.ledger),"no binding to \(other)")
            rejects("reject wrong profile \(other)") { try SyncGuard.preflight(state,m.ledger) }
        }
        var blocked = fake.inspect(nil); blocked.passiveDeny = false
        rejects("requires passive deny") { try SyncGuard.preflight(blocked,m.ledger) }
        blocked = fake.inspect(nil); blocked.enabled = false
        rejects("requires enabled extension") { try SyncGuard.preflight(blocked,m.ledger) }
        blocked = fake.inspect(nil); blocked.version = "4.5"
        rejects("rejects unknown versions") { try SyncGuard.preflight(blocked,m.ledger) }
        m.firewall = fake.inspect(nil)
        m.enableSync(); try await wait(m)
        check(m.pendingReview != nil && fake.destinations.isEmpty,"first replacement requires confirmation")
        let first = m.pendingReview!
        m.discardReview(); m.confirmReview(first)
        check(!m.waiting && fake.destinations.isEmpty,"dismissed approval cannot be reused")
        check(m.selected.isEmpty && !m.automatic,"cancel first replacement restores stock choices")
        m.toggle(app); m.toggle(helper); m.enableSync(); try await wait(m)
        m.confirmReview(m.pendingReview!); try await wait(m)
        check(m.rulesConfirmed && fake.saved.count == 13 && fake.destinations.count == 1,"verified import of two selections, built-ins and block")
        let previous = fake.saved
        try m.ledger.validateSelection(previous)
        var bad = previous; bad["*"] = nil
        rejects("missing deny") { try ManagedProfile.validate(bad) }
        bad = previous; bad[Fixture.identity(app.id).key!]![0].scope = 2
        rejects("tree scope restricted to system Terminal") { try ManagedProfile.validate(bad) }
        bad = previous; bad[Fixture.identity(helper.id).key!] = nil
        rejects("missing helper") { try m.ledger.validateSelection(bad) }
        var changed = fake.inspect(nil); changed.installed = bad
        rejects("unknown policy cannot be overwritten") { try SyncGuard.preflight(changed,m.ledger) }
        rejects("mid-import rule change") { try SyncGuard.unchanged(changed,since:fake.inspect(nil)) }
        m.toggle(helper); m.toggle(helper); try await wait(m)
        check(fake.destinations.count == 1,"rapid edits coalesce and skip identical plan")
        m.toggle(helper); try await wait(m)
        check(m.rulesConfirmed && fake.saved.count == 12,"single removal auto-syncs")
        m.toggle(term); try await wait(m)
        check(!TerminalScope.includesCommands(fake.saved),"terminal commands initially off")
        m.setTerminalCommands(true); try await wait(m)
        check(m.pendingReview != nil,"tree scope change reviewed")
        m.confirmReview(m.pendingReview!); try await wait(m)
        m.toggle(helper); try await wait(m)
        check(TerminalScope.includesCommands(fake.saved) && m.rulesConfirmed,"terminal child scope survives later sync")
        let baseline = fake.destinations.count
        fake.profile = "Default"
        m.toggle(helper); try await wait(m)
        check(fake.destinations.count == baseline && !m.rulesConfirmed,"active profile changed before apply")
        fake.profile = ManagedProfile.name; m.firewall = fake.inspect(m.ledger.lastRules)
        fake.trusted = false
        m.queueSync(immediate:true); try await wait(m)
        check(fake.destinations.count == baseline && !m.authorized,"denied accessibility cannot import")
        m.disableSync(); fake.trusted = true
        check(!m.automatic && !m.waitingForPermission,"disable cancels delayed grant")
        fake.failReadback = true
        m.enableSync(); try await wait(m)
        check(m.pendingReview != nil,"offline selection needs approval even after reauthorization")
        m.confirmReview(m.pendingReview!); try await wait(m)
        check(!m.rulesConfirmed && !m.syncError.isEmpty,"readback mismatch is not success")
        fake.failReadback = false; m.queueSync(immediate:true); try await wait(m)
        if let review = m.pendingReview { m.confirmReview(review); try await wait(m) }
        check(m.rulesConfirmed && fake.saved.count == 13,"retry after failed apply preserves baseline")
        m.resetDraft(); try await wait(m)
        check(m.pendingReview != nil && !m.ledger.includeTerminalCommands,"clearing all requires review and resets tree")
        m.discardReview(); try await wait(m)
        check(m.selected == [app.id,term.id].sorted() && m.ledger.includeTerminalCommands,"cancel restores all choices and Terminal scope")
        m.disableSync(); m.toggle(term); m.toggleLock([app.id])
        m.chooseMode(.monitor)
        let pending=Model(base:root)
        check(m.transitionPrompt != nil && pending.managing && !pending.automatic && pending.locked == [app.id] && pending.selected == [app.id],"unconfirmed switch preserves draft and locks without sync")
        if let prompt=m.transitionPrompt { m.decide(prompt,apply:false) }
        let again = Model(base:root)
        check(!again.managing && !again.automatic && again.locked == [app.id] && again.selected == [app.id,term.id].sorted() && again.ledger.includeTerminalCommands,"discard strict edit before monitoring restores confirmed terminal scope")
        check(fake.destinations.allSatisfy { $0 == ManagedProfile.name },"only dedicated target used")
        check(PanelMatch.isProfile("Profile: FlowGuard RC1") && !PanelMatch.isProfile("Profile: Default"),"exact menu target")
        let manual = Model(base:root.appendingPathComponent("Manual"))
        manual.startServices = false
        manual.ledger.managedByThisInstallation = true; manual.client = fake.service
        manual.chooseMode(.manage)
        manual.toggle(term); manual.setTerminalCommands(true)
        let initialWrites = fake.destinations.count
        fake.profile = "Default"
        manual.generate(); try await wait(manual)
        check(manual.showReview && !manual.automatic && manual.offline,"local export before installing or switching profiles")
        let exported = try Data(contentsOf:manual.rulesURL)
        let exportedPlan = try JSONDecoder().decode(Policy.SetOfRules.self,from:exported)
        check(TerminalScope.includesCommands(exportedPlan) && exportedPlan.count == 12,"export respects Terminal scope and 10 system exceptions")
        check(fake.destinations.count == initialWrites,"export does not import")
        manual.showReview = false
        manual.ledger.pinnedIdentities?[term.path] = "org.example.changed"
        manual.generate(); try await wait(manual)
        check(try manual.error != nil && Data(contentsOf:manual.rulesURL) == exported,"signature drift leaves last export intact")
        let mockDesktop = root.appendingPathComponent("Links")
        try fm.createDirectory(at:mockDesktop,withIntermediateDirectories:true)
        try Staging.withFile(Data("{}".utf8),under:root) { url in
            let link = try ImportLink(file:url,directory:mockDesktop)
            try link.add(); try link.verify()
            rejects("no overwriting pre-existing link") { try link.add() }
            link.remove()
        }
        check(try fm.contentsOfDirectory(atPath:mockDesktop.path).isEmpty,"temporary link cleanup")
        check(try !fm.contentsOfDirectory(atPath:root.path).contains(where:{$0.hasPrefix("Sync-")}),"staging cleanup")
        let corrupt = Data("invalid".utf8)
        try corrupt.write(to:m.url)
        let broken = Model(base:root)
        check(!broken.validState && !broken.automatic && !broken.save(),"unreadable state stays untouched")
        check(try Data(contentsOf:m.url) == corrupt,"preserve corrupt file")
        try await releaseChecks(root)
        if ProcessInfo.processInfo.environment["FLOWGUARD_CHECK_SYSTEM"] == "1" {
            let local = try Policy.generate([term],pins:[term.id:TerminalScope.identifier])
            try ManagedProfile.validate(local)
            let tree = try TerminalScope.apply(true,to:local)
            check(tree.count == 12 && TerminalScope.includesCommands(tree),"real OS built-in signatures and Terminal")
            check(try Policy.matchesExport(Policy.encode(tree),plan:tree),"native JSON round trip")
            let native = Model(base:root.appendingPathComponent("Native"))
            native.startServices = false
            native.client.inspect = { _ in Firewall() }
            native.client.apply = { _,_,_,_ in fatalError("Unexpected live import") }
            native.chooseMode(.manage)
            native.toggle(term); native.setTerminalCommands(true)
            native.generate(); try await wait(native)
            let localRules = try JSONDecoder().decode(Policy.SetOfRules.self,from:Data(contentsOf:native.rulesURL))
            check(native.showReview && Policy.compare(tree,localRules,sameRevision:false),"native manual export, no firewall access")
        }
        try await syncModeChecks(root)
        try await installationChecks(root)
        try await setupTests(root)
        try await choiceTests(root)
        try checkHealth()
        try await quietAndHistory(root)
        print("Passed \(count) checks")
    }
}

extension Regression {
    private static func seeded(_ base:URL,_ items:[Program]) async throws -> (Model,Fixture) {
        let f = try Fixture()
        let m = Model(base:base)
        m.startServices = false; m.ledger.managedByThisInstallation = true; m.client = f.service; m.chooseMode(.manage)
        m.firewall = f.inspect(nil)
        items.forEach { m.toggle($0) }
        m.enableSync(); try await wait(m)
        guard let proposal = m.pendingReview else { fatalError("missing stock confirmation") }
        m.confirmReview(proposal); try await wait(m)
        precondition(m.rulesConfirmed && f.destinations.count == 1)
        return (m,f)
    }
    static func syncModeChecks(_ root:URL) async throws {
        let a = Fixture.main, h = Fixture.helper, t = Fixture.terminal
        let (m,f) = try await seeded(root.appendingPathComponent("Modes"),[a])
        let original = f.saved
        check(m.syncMode == .smart && m.autoApply && m.ledger.syncMode == nil,"upgrade keeps automation and selects smart")
        check(SyncClient().mergeDelay > SyncClient().delay,"instant keeps the short delay")
        var active = true
        m.editorInFront = { active }
        m.toggle(h)
        check(m.waiting && m.changedGroups == 1 && m.syncText.contains("待同步"),"pending edit visible before a write")
        active = false; m.editorLeft()
        try await wait(m)
        check(m.pausedForFocus && !m.waiting && !m.blocksQuit && f.saved == original,"focus loss pauses with original rules and permits quit")
        m.resumeWhenReady()
        check(!m.waiting && f.destinations.count == 1,"no action while another app is active")
        active = true; m.resumeWhenReady(); m.resumeWhenReady()
        try await wait(m)
        check(m.rulesConfirmed && !m.pausedForFocus && f.destinations.count == 2,"one verified import on return")
        m.toggle(h); m.toggle(h); try await wait(m)
        check(f.destinations.count == 2 && !m.dirty && m.changedGroups == 0,"canceling pair never opens a panel")
        m.toggle(h); m.toggle(t); try await wait(m)
        check(f.destinations.count == 3 && m.rulesConfirmed,"different changes submitted in one batch")
        m.selectSyncMode(.instant)
        check(m.syncMode == .instant && m.autoApply && !m.waiting,"changing timing does not import")
        active = false; m.toggle(h)
        check(m.pausedForFocus && !m.waiting,"instant also respects other applications")
        m.selectSyncMode(.manual)
        active = true; m.resumeWhenReady(); m.checkPermission()
        try await wait(m)
        check(m.dirty && !m.autoApply && !m.pausedForFocus && f.destinations.count == 3,"manual cancels a queued resume")
        let reopened = Model(base:m.base)
        check(reopened.syncMode == .manual && reopened.dirty && !reopened.waiting,"manual drafts survive restart without applying")
        m.queueSync()
        try await wait(m)
        check(!m.rulesConfirmed && f.destinations.count == 3 && m.applyTitle == "应用更改","only explicit apply in manual mode")
        m.queueSync(immediate:true); try await wait(m)
        check(m.rulesConfirmed && f.destinations.count == 4,"explicit apply and readback")
        m.toggle(h); m.selectSyncMode(.smart)
        check(!m.waiting && m.ledger.requiresApproval == true,"leaving manual preserves unsubmitted changes for review")
        m.queueSync(immediate:true); try await wait(m)
        guard let review = m.pendingReview else { fatalError("pending manual review missing") }
        m.confirmReview(review); try await wait(m)
        check(m.rulesConfirmed && f.destinations.count == 5,"reviewed draft applies once")
        m.selectSyncMode(.instant)
        let apply = m.client.apply
        m.client.apply = { _,_,_,_ in throw EditorInterruption.left }
        m.toggle(h); try await wait(m)
        check(m.pausedForFocus && m.ledger.pendingImport == nil && f.destinations.count == 5,"unsubmitted panel interruption clears only pending journal")
        m.client.apply = apply
        f.profile = "Default"; m.resumeWhenReady(); try await wait(m)
        check(f.destinations.count == 5 && !m.rulesConfirmed && !m.pausedForFocus,"resume rechecks profile and rejects Default")
        let (s,g) = try await seeded(root.appendingPathComponent("Delayed"),[a])
        s.selectSyncMode(.manual); s.toggle(t)
        s.waitingForPermission = true; s.checkPermission(); s.resumeWhenReady()
        try await wait(s)
        check(g.destinations.count == 1 && s.dirty && !s.waiting,"permission grant cannot submit a manual draft")
        s.queueSync(immediate:true); try await wait(s)
        s.setTerminalCommands(true)
        check(s.changedGroups == 1 && !s.waiting,"pending terminal scope counted as one group")
        s.queueSync(immediate:true); try await wait(s)
        check(s.pendingReview != nil && g.destinations.count == 2,"manual still requires terminal scope review")
        s.discardReview(); try await wait(s)
        check(!s.ledger.includeTerminalCommands && !s.dirty,"cancel preserves prior terminal scope")
        let (n,q) = try await seeded(root.appendingPathComponent("NoReplay"),[a])
        n.client.apply = { _,_,_,_ in throw ReadbackIssue.notYetMatched }
        n.toggle(h); try await wait(n); n.resumeWhenReady()
        check(!n.waiting && !n.pausedForFocus && n.ledger.pendingImport != nil && q.destinations.count == 1,"uncertain readback never triggers auto replay")
    }
    static func releaseChecks(_ root:URL) async throws {
        let a = Fixture.main, h = Fixture.helper, t = Fixture.terminal
        let tk = Fixture.identity(t.id).key!, hk = Fixture.identity(h.id).key!
        let tools = (1...3).map { Program(path:"/Applications/Demo.app/Contents/Helpers/Tool\($0)",name:"Tool\($0)") }
        let main = Program(path:"/Applications/Demo.app/Contents/MacOS/Demo",name:"Demo")
        let fm = FileManager.default
        func fresh() -> URL { root.appendingPathComponent(UUID().uuidString) }
        do {
            let (m,f) = try await seeded(fresh(),[a,h,t])
            m.toggleLock([a.id]); m.toggle(h); m.toggle(t); try await wait(m)
            check(m.pendingReview?.removed.count == 2,"batch revocation reviewed")
            m.discardReview(); try await wait(m)
            check(m.locked == [a.id] && m.rulesConfirmed && m.selected.count == 3,"cancel restores locks, programs and revision")
            let restarted = Model(base:m.base)
            restarted.startServices = false; restarted.ledger.managedByThisInstallation = true; restarted.client = f.service
            restarted.inspect(); try await wait(restarted)
            restarted.toggle(tools[0]); try await wait(restarted)
            check(f.saved[tk] != nil && f.saved[hk] != nil && f.destinations.count == 2,"unrelated edit after relaunch cannot apply cancelled decisions")
        }
        do {
            let (m,f) = try await seeded(fresh(),[a])
            f.profile = "Default"; m.inspect(); try await wait(m)
            m.toggle(h); try await wait(m)
            check(m.ledger.requiresApproval == true && f.destinations.count == 1,"offline changes are durably held")
            let copy = Model(base:m.base)
            copy.startServices = false; copy.ledger.managedByThisInstallation = true; copy.client = f.service
            f.profile = ManagedProfile.name; copy.inspect(); try await wait(copy)
            copy.toggle(t); try await wait(copy)
            check(copy.pendingReview?.added.count == 2 && f.saved[hk] == nil && f.saved[tk] == nil,"unrelated edit cannot submit offline grants")
            copy.discardReview(); try await wait(copy)
            check(copy.selected == [a.id] && copy.rulesConfirmed,"restore effective choices after offline review")
            f.trusted = false; copy.toggle(t); try await wait(copy)
            f.trusted = true; copy.checkPermission(); try await wait(copy)
            check(copy.pendingReview != nil && f.saved[tk] == nil,"reauthorization needs draft confirmation")
            copy.confirmReview(copy.pendingReview!); try await wait(copy)
            check(copy.rulesConfirmed && f.saved[tk] != nil,"approved offline draft imports once")
        }
        do {
            let (m,f) = try await seeded(fresh(),[a])
            m.disableSync()
            m.client.identity = { _ in Identity(signatureIdentifier:"org.example.Replacement",signatureSigner:1,signatureAuthorities:[]) }
            m.inspect(); try await wait(m)
            check(m.identityIssue != nil && !m.rulesConfirmed,"changed installed identity blocks a positive report")
            m.toggle(a); m.toggle(a); m.inspect(); try await wait(m)
            check(m.dirty && !m.rulesConfirmed && m.exportToCheck == nil,"same path new pin cannot match old plan")
            rejects("same path signature drift fails validation") { try m.ledger.validateSelection(f.saved) }
            m.toggle(a); m.client.identity = { _ in nil }; m.toggle(a); m.finishConsent(true)
            m.inspect(); try await wait(m)
            check(m.dirty && !m.rulesConfirmed,"signed to path-only requires a new rule")
        }
        do {
            let (m,f) = try await seeded(fresh(),[a])
            let old = f.saved
            m.disableSync(); f.profile = "Default"; m.inspect(); try await wait(m)
            m.toggle(h)
            for _ in 1...2 {
                m.generate(); try await wait(m)
                check(m.manualIssue != nil && m.ledger.lastRules == old && m.ledger.manualExport != nil,"export from Default remains a local draft")
                m.showReview = false
            }
            let copy = Model(base:m.base)
            copy.startServices = false; copy.ledger.managedByThisInstallation = true; copy.client = f.service; f.profile = ManagedProfile.name
            copy.inspect(); try await wait(copy)
            check(copy.enableIssue == nil && copy.manualIssue == nil && !copy.rulesConfirmed,"offline export preserves confirmed version across launch")
            f.saved = copy.ledger.manualExport!.rules
            copy.inspect(); try await wait(copy)
            check(copy.rulesConfirmed && copy.ledger.lastRules == f.saved,"only observed exact export promoted")
            f.saved[hk]![0].uuid = UUID().uuidString
            copy.inspect(); try await wait(copy)
            check(copy.manualIssue != nil && copy.enableIssue != nil && !copy.rulesConfirmed,"unknown revision disables import guidance")
        }
        do {
            let (m,f) = try await seeded(fresh(),[a])
            let old = f.saved
            f.failReadback = true; m.toggle(h); try await wait(m)
            check(m.ledger.lastRules == old && m.ledger.pendingImport != nil && m.timedOutRules != nil,"timeout retains last confirmed version")
            m.inspect(); try await wait(m)
            check(!m.rulesConfirmed && !m.syncError.isEmpty,"old readback cannot clear timeout")
            f.saved = m.ledger.pendingImport!.rules; f.failReadback = false
            m.inspect(); try await wait(m)
            check(m.rulesConfirmed && m.ledger.pendingImport == nil && f.destinations.count == 2,"late readback recovers without another import")
            m.syncError = "Other failure"; m.inspect(); try await wait(m)
            check(m.syncError == "Other failure","unrelated errors retained")
        }
        do {
            var l = Ledger()
            let now = Date(), cal = Calendar(identifier:.gregorian)
            func ago(_ n:Int) -> Date { cal.date(byAdding:.day,value:-n,to:now)! }
            l.days = [Ledger.day(ago(90)):[a.id:Traffic(up:2)],Ledger.day(ago(35)):[h.id:Traffic(up:1)],
                      Ledger.day(ago(34)):[t.id:Traffic(down:1)]]
            l.names = [a.id:a.name,h.id:h.name,t.id:t.name]
            l.allowed[a.id] = a; l.pinnedIdentities = [a.id:Fixture.identity(a.id).key!]
            let file = fresh().appendingPathComponent("State.json")
            try l.save(file)
            l = try Ledger.readValidated(file)
            check(l.days.count == 1 && l.names == [t.id:t.name] && l.allowed[a.id] != nil,"calendar cutoff on sparse history keeps allowlist")
            l.record([:],date:cal.date(byAdding:.day,value:1,to:now)!)
            check(l.days.isEmpty && l.names.isEmpty,"idle midnight prunes old names and paths")
        }
        do {
            let base = fresh()
            try fm.createDirectory(at:base,withIntermediateDirectories:true)
            let file = base.appendingPathComponent("State.json")
            let bytes = Data("invalid".utf8); try bytes.write(to:file)
            let m = Model(base:base); m.startServices = false
            check(m.syncText == "只读模式" && !m.canEdit && !m.save(),"broken state stays explicitly read-only")
            m.recoverState(reset:true)
            check(try m.validState && m.ledger.mode == .monitor && Data(contentsOf:m.stateBackup!) == bytes,"reset keeps exact backup and disables management")
            try bytes.write(to:file)
            let other = Model(base:base); other.startServices = false
            try m.ledger.save(file); other.recoverState(reset:false)
            check(other.validState && !other.managing,"fixed state reloads without reset")
        }
        do {
            let base = fresh(), desktop = fresh()
            try fm.createDirectory(at:base,withIntermediateDirectories:true)
            try fm.createDirectory(at:desktop,withIntermediateDirectories:true)
            let future = Date().addingTimeInterval(172800)
            try Staging.withFile(Data("{}".utf8),under:base) { file in
                Staging.cleanExpired(under:base,desktop:desktop,now:future)
                check(fm.fileExists(atPath:file.path),"live import directory lock respected")
            }
            let token = UUID().uuidString
            let dir = base.appendingPathComponent("Sync-" + token)
            try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let file = dir.appendingPathComponent("FlowGuard-" + token + ".json")
            try Data("{}".utf8).write(to:file)
            let link = try ImportLink(file:file,directory:desktop)
            try link.add()
            Staging.cleanExpired(under:base,desktop:desktop)
            check(fm.fileExists(atPath:link.link.path),"recent stage retained")
            link.remove()
            try fm.createSymbolicLink(at:link.link,withDestinationURL:base)
            check(Staging.cleanExpired(under:base,desktop:desktop,now:future) && fm.fileExists(atPath:file.path),"foreign target never removed")
            try fm.removeItem(at:link.link); try link.add()
            Staging.cleanExpired(under:base,desktop:desktop,now:future)
            check(!fm.fileExists(atPath:dir.path) && (try? fm.destinationOfSymbolicLink(atPath:link.link.path)) == nil,"only expired matching link and private stage removed")
        }
        do {
            let (m,f) = try await seeded(fresh(),[a,t,main]+tools)
            let group = Family(id:main.ownerID,main:main,members:[main]+tools)
            let plan = f.saved
            m.setFamily(group,on:false); try await wait(m)
            check(m.pendingReview?.removed.count == 4,"one group switch reviews all four removals")
            m.confirmReview(m.pendingReview!); try await wait(m)
            check(m.rulesConfirmed && f.saved.count == plan.count-4 && f.saved[tk] != nil,"main and three helpers revoked together")
            for p in [main]+tools { m.toggle(p) }
            try await wait(m)
            check(Policy.compare(plan,f.saved,sameRevision:false) && f.destinations.count == 3,"main and three helpers restored in one batch")
            for (label,rules) in [("group",plan),("terminal",try TerminalScope.apply(true,to:plan))] {
                try Policy.encode(rules).write(to:root.appendingPathComponent(label + ".json"))
            }
        }
    }
}

extension Regression {
    static func quietAndHistory(_ root:URL) async throws {
        func ready(_ idle:Double = 2,_ unlocked:Bool = true,_ secure:Bool = false,_ regular:Bool = true) -> Bool {
            QuietPolicy.available(idle:idle,unlocked:unlocked,secure:secure,regular:regular)
        }
        check(ready(1.8),"quiet threshold")
        check(!ready(1.79),"defer while typing")
        check(!ready(3,false),"locked console")
        check(!ready(3,true,true),"secure input")
        check(!ready(3,true,false,false),"no regular foreground app")
        check(!ready(.nan) && !ready(.infinity),"missing idle clock fails closed")
        check(QuietPolicy.mayContinue(origin:10,front:10,target:11,untouched:true),"no foreground handoff required")
        check(!QuietPolicy.mayRestore(origin:10,front:10,target:11,untouched:true),"never reactivate untouched origin")
        check(QuietPolicy.mayRestore(origin:10,front:11,target:11,untouched:true),"restore only from importer")
        check(!QuietPolicy.mayRestore(origin:10,front:11,target:11,untouched:false),"input cancels restoration")
        check(!QuietPolicy.mayContinue(origin:10,front:12,target:11,untouched:true),"no third-party focus chase")
        var policy = QuietPolicy()
        for _ in 0..<5 { policy.interrupted(at:0,reason:.input) }
        check(!policy.permits(at:1) && policy.permits(at:2) && policy.failures == 0,"user activity defers without exhausting retry budget")
        var menu = QuietPolicy()
        for _ in 0..<3 { menu.interrupted(at:0,reason:.menu) }
        check(!menu.permits(at:60) && menu.waitingText.contains("菜单"),"bounded failure reports menu")
        policy.interrupted(at:2)
        check(!policy.permits(at:3) && policy.permits(at:4),"first backoff")
        policy.interrupted(at:4)
        check(!policy.permits(at:8) && policy.permits(at:9),"second backoff")
        policy.interrupted(at:9)
        check(!policy.permits(at:500),"bounded attempts")
        let a = Fixture.main, b = Fixture.helper
        let (m,f) = try await seeded(root.appendingPathComponent("QuietModes"),[a])
        m.editorInFront = { false }
        let apply = m.client.apply
        m.client.apply = { file,bytes,before,expected in
            guard QuietFocus.permitted else { throw FlowError.issue("missing background intent") }
            return try apply(file,bytes,before,expected)
        }
        m.toggle(b); try await wait(m)
        check(m.pausedForFocus && f.destinations.count == 1,"strict edit waits during input")
        m.backgroundReady = { true }
        m.resumeWhenReady(); m.resumeWhenReady(); try await wait(m)
        check(f.destinations.count == 2 && m.rulesConfirmed,"one quiet import after idle")
        m.selectSyncMode(.instant)
        m.toggle(b); try await wait(m)
        check(f.destinations.count == 3 && m.rulesConfirmed,"instant honors background guard")
        m.selectSyncMode(.manual)
        m.toggle(b); m.resumeWhenReady(); try await wait(m)
        check(f.destinations.count == 3 && m.dirty && !m.pausedForFocus,"manual draft never resumes in background")
        let (v,g) = try await seeded(root.appendingPathComponent("QuietInterrupted"),[a])
        v.editorInFront = { false }; v.backgroundReady = { true }
        v.client.apply = { _,_,_,_ in throw EditorInterruption.left }
        v.toggle(b); try await wait(v)
        check(v.quietPolicy.failures == 1 && v.pausedForFocus && v.ledger.pendingImport == nil,"clean precommit interruption")
        v.quietPolicy = QuietPolicy()
        v.client.apply = { _,_,_,_ in throw ReadbackIssue.notYetMatched }
        v.resumeWhenReady(); try await wait(v); v.resumeWhenReady()
        check(g.destinations.count == 1 && !v.waiting && !v.pausedForFocus && v.timedOutRules != nil,"uncertain submission never replays")
        var health = HealthMonitor()
        let life = Vital(lifetime:Lifetime(pid:77,birth:400),cpu:nil)
        health.ingest([a.id:120,b.id:112],at:1)
        health.refresh([a.id:[life]],paths:[a.id,b.id],restricted:[],at:1)
        health.refresh(nil,paths:[a.id,b.id],restricted:[],at:2,gone:{ _ in true })
        check(health.records[a.id]?.exited == false,"no exit from unavailable snapshot")
        health.refresh([:],paths:[a.id,b.id],restricted:[],at:3,gone:{ _ in false })
        check(health.records[a.id]?.exited == false,"missing socket or path cannot prove exit")
        health.refresh([:],paths:[a.id,b.id],restricted:[],at:4,gone:{ _ in true })
        health.refresh([:],paths:[a.id,b.id],restricted:[],at:5)
        check(health.records[a.id]?.exited == true && health.records[a.id]?.active == false && health.records[a.id]?.current == nil,"external exit leaves history without active alarm")
        v.health = health; v.publishHealth(); v.confirmedExit([b.id])
        v.programs = [:]; v.live = [:]; v.roots = [:]
        check(v.healthRows.count == 2 && v.healthRows.allSatisfy(\.exited),"exited helpers survive catalog eviction as independent records")
        check(v.featuredIncident == nil && v.healthRows.allSatisfy { !$0.active },"no stale warning")
        v.query = "helper"
        check(v.healthRows.map(\.id) == [b.id],"search history after exit")
        v.query = "no-match"; check(v.healthRows.isEmpty,"empty search has zero count")
        v.revealHealth(health.records[b.id]!)
        check(v.tab == .blocks && v.diagnosticPane == 0 && v.healthRows.first?.id == b.id && v.healthRows.count == 2,"reveal clears search and shows requested incident")
        v.recheckHealth(b.id)
        check(v.healthRows.map(\.id) == [a.id] && v.tab == .blocks && v.diagnosticPane == 0,"recheck affects only one record")
        health = v.health
        health.refresh([a.id:[Vital(lifetime:Lifetime(pid:77,birth:401),cpu:0)]],paths:[a.id],restricted:[],at:6)
        check(health.records[a.id]?.exited == false && health.records[a.id]?.active == false,"PID reuse clears exited label without resurrecting stale denials")
        for t in stride(from:10,through:600,by:10) {
            health.refresh([:],paths:[a.id,b.id],restricted:[],at:Double(t))
        }
        check(health.records.count == 1,"peak available before time limit")
        health.refresh([:],paths:[a.id,b.id],restricted:[],at:603)
        check(health.records[a.id]?.last == 4,"exit records final retry peak once")
        health.refresh([:],paths:[a.id,b.id],restricted:[],at:604)
        check(health.records.isEmpty,"history expires after ten minutes without new symptoms")
    }
}
