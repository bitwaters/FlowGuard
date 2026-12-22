import Foundation

final class ProfileFixture {
    let fake:Fixture
    var exists = false
    var allowed = true
    var events = [String]()
    var failure = ""
    var loopback = false
    init() throws { fake = try Fixture(); fake.profile = "Default" }
    func read(_ plan:Policy.SetOfRules?,_ inactive:Bool = false) -> Firewall {
        let source = fake.profile
        defer { fake.profile = source }
        if inactive { fake.profile = ManagedProfile.name }
        var f = fake.inspect(plan)
        if f.profile == ManagedProfile.name && allowed {
            if loopback { f.warnings = [Firewall.loopbackWarning] }
            f.passiveAllow = true; f.passiveDeny = false; f.stockOnly = false; f.strict = false
        }
        return f
    }
    func client() -> SetupClient {
        var c = SetupClient()
        c.sourceSnapshot = { _ in nil }
        c.current = { self.fake.profile }
        c.exists = { $0 == "Default" || self.exists && $0 == ManagedProfile.name }
        c.inspect = read
        c.identities = { try SetupSafety.identities($0,read:Fixture.identity) }
        c.create = { source in
            guard source == "Default", self.fake.profile == source, !self.exists else { throw FlowError.issue("bad source") }
            self.events.append("create"); self.exists = true; self.fake.profile = ManagedProfile.name
        }
        c.activate = { source,check in
            if self.failure == "race" { self.fake.saved["*"] = nil }
            try check()
            self.events.append("switch"); self.fake.profile = ManagedProfile.name
        }
        c.restore = { origin in
            guard origin == "Default" && self.fake.profile == ManagedProfile.name else { throw FlowError.issue("bad restore") }
            self.events.append("return"); self.fake.profile = origin
        }
        c.commit = { plan,before,initial,_ in
            guard self.fake.profile == ManagedProfile.name else { throw FlowError.issue("wrong target") }
            if initial { try SetupSafety.bootstrap(self.read(nil),plan:plan,previous:before) }
            else { try SyncGuard.unchanged(self.read(nil),since:before) }
            self.events.append("import")
            if self.failure == "external" { self.fake.profile = "Other"; throw FlowError.issue("external") }
            if self.failure != "missing" { self.fake.saved = plan }
            return self.read(plan)
        }
        c.normalize = { observed in
            guard self.fake.profile == ManagedProfile.name, observed.mayNormalizeLoopback else { throw FlowError.issue("unexpected normalization") }
            self.events.append("loopback"); self.loopback = false
        }
        c.tighten = { plan in
            try SetupSafety.beforeDeny(self.read(plan),plan)
            if self.failure == "mode" { throw FlowError.issue("mode") }
            self.events.append("deny"); self.allowed = false
        }
        c.pause = {}
        return c
    }
}

extension Regression {
    static func setupTests(_ root:URL) async throws {
        let name = ManagedProfile.name
        check(ProfileCheck.allowedTransition(from:"Default",to:name,origin:"Default"),"dedicated profile only")
        check(!ProfileCheck.allowedTransition(from:name,to:"Default",origin:"Other"),"only original profile can be restored")
        check(!ProfileCheck.allowedTransition(from:"..",to:name,origin:"..") && !ProfileCheck.valid("a/b"),"reject ambiguous paths")
        let folder = root.appendingPathComponent("Setup")
        let f = try ProfileFixture()
        let model = Model(base:folder)
        model.startServices = false
        model.client = f.fake.service
        model.chooseMode(.manage)
        try await wait(model)
        model.firewall = f.read(nil)
        model.toggle(Fixture.main); model.toggle(Fixture.terminal)
        model.ledger.terminalTree = true
        model.toggleLock([Fixture.main.id])
        let draft = model.ledger
        let plan = try TerminalScope.apply(true,to:Fixture.plan(Array(draft.allowed.values),draft.pinnedIdentities ?? [:]))
        let late = try ProfileFixture()
        var delayed = late.client()
        delayed.create = { _ in late.fake.profile=name;throw SwitchSubmitted(FreePolicy.changed) }
        rejects("menu error after create") {
            _ = try delayed.start(source:"Default",origin:"Default",ledger:draft,plan:plan,base:folder){ _,_,_ in }
        }
        check(late.fake.profile=="Default" && late.events == ["return"],"restore after post-switch failure")
        delayed.create = { _ in late.fake.profile=name;throw FreePolicy.changed }
        rejects("unrelated external switch") {
            _ = try delayed.start(source:"Default",origin:"Default",ledger:draft,plan:plan,base:folder){ _,_,_ in }
        }
        check(late.fake.profile==name && late.events == ["return"],"no rollback for unissued action")
        let empty = try Fixture.plan([],[:])
        var stock = f.read(nil,true)
        rejects("empty policy cannot enable protection") { try SetupSafety.bootstrap(stock,plan:empty) }
        rejects("stage has to be active target") { try SetupSafety.bootstrap(f.read(nil),plan:plan) }
        try SetupSafety.bootstrap(stock,plan:plan)
        stock.installed?[Policy.identifiers.first!]?[0].uuid = UUID().uuidString
        rejects("stock revision race") { try SetupSafety.bootstrap(f.read(nil,true),plan:plan,previous:stock) }
        rejects("detect changed signature at submit") { try SetupSafety.identities(plan,read:{ _ in nil }) }
        f.fake.trusted = false
        model.presentSetup()
        await model.runSetup(driver:f.client())
        check(f.events.isEmpty && model.setupDialog && !model.automatic,"missing accessibility grant has no side effects")
        f.fake.trusted = true
        await model.runSetup(driver:f.client())
        check(f.events == ["create","import","deny"],"new dedicated profile, stage then deny")
        check(model.aligned && model.automatic && model.canReturn && model.ledger.pendingImport == nil,"readback before enabling sync")
        check(TerminalScope.includesCommands(f.fake.saved) && model.locked == [Fixture.main.id],"locked app and Terminal tree preserved")
        let live = try Ledger.readValidated(model.url)
        check(live.returnProfile == "Default" && live.managedByThisInstallation == true,"origin and ownership survive restart")
        model.presentSetup(restore:true)
        await model.runSetup(driver:f.client())
        check(f.events.last == "return" && !model.automatic && f.fake.profile == "Default","safe restore and stop auto sync")
        model.presentSetup()
        await model.runSetup(driver:f.client())
        check(f.events == ["create","import","deny","return","switch"] && model.aligned,"matching profile reactivation without a second import")
        try f.client().restoreChecked("Default")
        let before = f.events
        rejects("never take over a same-name profile") {
            _ = try f.client().start(source:"Default",origin:"Default",ledger:draft,plan:plan,base:folder) { _,_,_ in }
        }
        f.failure = "race"
        rejects("recheck before activating an inactive profile") {
            _ = try f.client().start(source:"Default",origin:"Default",ledger:live,plan:live.lastRules!,base:folder) { _,_,_ in }
        }
        check(f.events == before,"no switch on failed recheck")
        for cause in ["missing","external","mode"] {
            let x = try ProfileFixture(); x.failure = cause
            rejects("reject setup fault " + cause) {
                _ = try x.client().start(source:"Default",origin:"Default",ledger:draft,plan:plan,base:folder) { _,_,_ in }
            }
            check(x.fake.profile == (cause == "external" ? "Other" : "Default") && !x.events.contains("deny"),"safe recovery " + cause)
        }
        let resume = try ProfileFixture()
        resume.exists = true; resume.loopback = true
        var interrupted = draft
        interrupted.managedByThisInstallation = true; interrupted.returnProfile = "Default"
        let incomplete = resume.read(nil,true)
        check(!incomplete.canStageFirstImport && incomplete.mayNormalizeLoopback,"allowLocalHost defaults to true on unset")
        rejects("no import when loopback enabled") { try SetupSafety.bootstrap(incomplete,plan:plan) }
        var unsafe = incomplete
        unsafe.warnings.append("other")
        check(!unsafe.mayNormalizeLoopback,"do not auto-fix unrelated warnings")
        rejects("no normalization on unowned profile") {
            _ = try resume.client().start(source:"Default",origin:"Default",ledger:draft,plan:plan,base:folder) { _,_,_ in }
        }
        _ = try resume.client().start(source:"Default",origin:"Default",ledger:interrupted,plan:plan,base:folder) { _,_,_ in }
        check(resume.events == ["switch","loopback","import","deny"],"resume only a known empty profile, verify then tighten")
        var calls = 0
        let file = root.appendingPathComponent("stamp")
        try Data([0]).write(to:file)
        let cache = VerifiedExecutables(check:{ path in calls += 1; return Fixture.identity(path) })
        _ = try cache.read(file.path); _ = try cache.read(file.path)
        check(calls == 1,"stable executable cache hit")
        try Data([1]).write(to:file,options:.atomic)
        _ = try cache.read(file.path)
        check(calls == 2,"new inode invalidates identity")
        let pathOnly = VerifiedExecutables(check:{ _ in calls += 1; return nil })
        _ = try pathOnly.read(file.path); _ = try pathOnly.read(file.path)
        check(calls == 4,"path-only approvals never cached")
        var tick = 0.0, lookups = 0
        var fail = false
        let timed = VerifiedExecutables(clock:{tick}) { path in
            lookups += 1
            if fail { throw FlowError.issue("expired") }
            return Fixture.identity(path)
        }
        _ = try timed.read(file.path)
        tick = 20; _ = try timed.refresh(file.path)
        check(lookups == 1,"no unnecessary early check")
        tick = 24; _ = try timed.refresh(file.path)
        tick = 46; _ = try timed.read(file.path)
        check(lookups == 2,"preflight avoids previous deadline stall")
        tick = 69; _ = try timed.read(file.path)
        check(lookups == 3,"hard expiry after 45 seconds")
        tick = 95; fail = true
        rejects("failed preflight is never accepted") { _ = try timed.refresh(file.path) }
        rejects("failed refresh invalidates existing entry") { _ = try timed.read(file.path) }
        let parallel = VerifiedExecutables(check:{ path in
            lookups += 1
            Thread.sleep(forTimeInterval:0.04)
            return Fixture.identity(path)
        })
        let beforeCalls = lookups
        let path = file.path
        DispatchQueue.concurrentPerform(iterations:6) { _ in _ = try? parallel.read(path) }
        check(lookups == beforeCalls + 1,"concurrent cold reads share one verification")
        var recovery = PanelFocus()
        check(recovery.step(at:0,focused:false,modal:false,related:true) == .activate,"handoff without a fixed delay")
        check(recovery.step(at:0.02,focused:false,modal:false,related:true) == .wait,"activation is rate limited")
        check(recovery.step(at:0.12,focused:true,modal:true,related:true) == .wait,"do not dismiss a system prompt")
        check(recovery.step(at:0.13,focused:false,modal:false,related:true) == .activate,"recover only panel focus")
        check(recovery.step(at:0.15,focused:true,modal:false,related:false) == .stop,"stop on app switch even with stale focus")
        check(recovery.step(at:0.16,focused:true,modal:false,related:true) == .proceed,"continue on ready panel")
        for t in [0.4,0.9] {
            check(recovery.step(at:t,focused:false,modal:false,related:true) == .activate,"bounded activation")
        }
        check(recovery.step(at:1.9,focused:false,modal:false,related:true) == .wait,"no endless reactivation")
        check(!PanelMatch.isFile("FlowGuard-copy.json",file:URL(fileURLWithPath:"/tmp/FlowGuard.json")),"avoid similarly named file")
        var batch = RuleSelection(apps:[:],pins:[:],locks:[],commands:false)
        let batchCache = VerifiedExecutables(check: { path in
            if path.hasSuffix("bad") { throw FlowError.issue("unverified") }
            return Fixture.identity(path)
        })
        for i in 0..<12 {
            let path = root.appendingPathComponent("binary-\(i)").path
            try Data([UInt8(i)]).write(to:URL(fileURLWithPath:path))
            batch.apps[path] = Program(path:path,name:"Test")
            batch.pins[path] = Fixture.identity(path).key
        }
        check(batchCache.inspect(batch,renewing:true) == nil,"parallel signature check")
        let changed = batch.apps.keys.sorted()[5]
        batch.pins[changed] = "changed"
        check(batchCache.inspect(batch,renewing:false) != nil,"cached signature must match the current pin")
        batch.pins[changed] = Fixture.identity(changed).key
        let bad = root.appendingPathComponent("bad").path
        batch.apps[bad] = Program(path:bad,name:"Unreadable")
        batch.pins[bad] = bad
        check(batchCache.inspect(batch,renewing:true) != nil,"failed read cannot become a path-only approval")
        let other = try TerminalScope.apply(true,to:Fixture.plan(Array(draft.allowed.values),draft.pinnedIdentities ?? [:]))
        check(Policy.compare(Policy.retainingUnchanged(other,previous:plan),plan),"unchanged entries keep UUID")
    }
}
