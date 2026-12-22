import Foundation

extension Regression {
    static func checkFree(_ root:URL) throws {
        let fake = try Fixture()
        let app = Fixture.main, terminal = Fixture.terminal
        let stock = fake.saved
        try FreePolicy.validate(stock)
        let name = FreePolicy.name
        let key = Fixture.identity(app.path).key!
        let deny = LuRule(key:key,path:app.path,name:app.name,action:0,csInfo:Fixture.identity(app.path))
        let settings = ["passiveMode":1,"passiveModeAction":0,"passiveModeRules":0,"allowDNS":1,"allowLocalHost":0]
        func profile(_ n:String,_ rules:Policy.SetOfRules,_ options:[String:Int]) throws -> SavedProfile {
            SavedProfile(name:n,rules:rules,preferences:try PropertyListSerialization.data(fromPropertyList:options,format:.xml,options:0))
        }
        let plain = try profile(name,stock,settings)
        check(FreePolicy.options(plain),"free starts allowed without accumulating permission rules")
        for k in ["blockMode","allowApple","allowInstalled","useAllowList","useBlockList","passiveModeRules","passiveModeAction","allowLocalHost","disabled"] {
            var bad = settings; bad[k] = 1
            let mismatch = try profile(name,stock,bad)
            check(!FreePolicy.options(mismatch),"reject interfering option " + k)
        }
        var blocked = stock; blocked[key] = [deny]
        try FreePolicy.transition(stock,blocked); try FreePolicy.transition(blocked,stock)
        let base = try profile("Default",blocked,["allowDNS":1])
        let denied = try FreePolicy.baseline(base)
        check(denied == [deny],"show existing explicit restrictions for review")
        var port = blocked; port[key]?[0].endpointPort = "443"
        rejects("do not silently broaden a restricted endpoint") { _ = try FreePolicy.baseline(profile("Default",port,settings)) }
        rejects("never interpret strict policy as free") { try ManagedProfile.validate(blocked) }
        let strict = try Fixture.plan([app],[app.id:key])
        rejects("never import wildcard into free") { try FreePolicy.validate(strict) }
        rejects("never introduce arbitrary allowances on edit") { try FreePolicy.transition(stock,strict.filter{$0.key != "*"}) }
        let locked = RuleSelection(apps:[app.id:app],pins:[app.id:key],locks:[app.id],commands:false)
        let p = try profile(name,blocked,settings)
        check(p.issue(locked) != nil,"block conflicts with locked app")
        let scope = try TerminalScope.apply(true,to:Fixture.plan([terminal],[terminal.id:TerminalScope.identifier]))
        let inherited = scope.filter{$0.key != "*"}
        try FreePolicy.validate(inherited)
        rejects("cannot remove terminal tree by free edit") { try FreePolicy.transition(inherited,stock) }
        var snapshot = Firewall()
        snapshot.profile = name; snapshot.version = "4.6.0"; snapshot.enabled = true
        snapshot.passiveAllow = true; snapshot.installed = stock; snapshot.systemVerified = true
        let job = FreeTransfer(before:stock,after:blocked)
        try job.check(snapshot,expected:stock)
        for n in ["Default",ManagedProfile.name,"Other"] {
            var bad = snapshot; bad.profile = n
            rejects("refuse free transfer to " + n) { try job.check(bad,expected:stock) }
        }
        rejects("strict preflight must refuse free") { try SyncGuard.validate(snapshot) }
        var drift = stock
        if let id = stock.keys.first { drift[id]?[0].uuid = UUID().uuidString }
        rejects("external change even when counts match") { try job.check(snapshot,expected:drift) }
        var book = FreeBook(origin:ManagedProfile.name,installed:stock,draft:blocked)
        try book.reconcile(stock)
        check(book.draft != nil,"missing receipt keeps unsynced draft")
        rejects("unknown revision not promoted") { try book.reconcile(drift) }
        try book.reconcile(blocked)
        check(book.draft == nil && book.programs.count == 1,"exact delayed receipt promoted")
        let m = Model(base:root.appendingPathComponent("DualMode"))
        m.startServices = false; m.ledger.mode = .manage; m.wizard = false
        m.ledger.lastRules = strict; m.ledger.lastSelected = [app.path]
        var choice = locked; choice.locks = []
        choice.apply(to:&m.ledger); m.ledger.autoSync = true
        var proof=m.ledger
        locked.apply(to:&proof)
        proof.confirmedSelection=locked
        proof.freeBook=FreeBook(origin:ManagedProfile.name,installed:stock)
        let repair=try LockRefresh.prepare(plain,ledger:proof)
        check(repair?.after[key]?.first?.action==1 && repair?.added.count==1,"new confirmed lock available on return")
        if let repair {
            try repair.validate()
            try FreeTransfer(before:stock,after:repair.after,repair:repair).check(snapshot,expected:stock)
            var bad=repair.after; bad[key]=[deny]
            rejects("repair cannot turn into denial") { try LockRefresh(before:stock,after:bad,protectedKeys:[key]).validate() }
        }
        proof.freeBook=book
        rejects("existing conflicting denial preserved") { _=try LockRefresh.prepare(p,ledger:proof) }
        rejects("journal cannot repair foreign profile") { try PendingSwitch(source:name,target:"Default",creating:false,repair:repair).validate() }
        let original = m.ledger.selection
        m.ledger.freeBook = book
        m.profiles.items = [p]; snapshot.installed = blocked; m.firewall = snapshot
        check(m.freeView && m.freeSafe && m.freeBlocked(app) && !m.freeBlocked(terminal),"default allow only blocks named app")
        check(!m.monitoring && !m.rulesConfirmed && m.offline,"no strict assistant or import loop in free mode")
        let review = FreeReview(book:book,next:stock,title:"Example",allow:true,entries:[deny])
        m.ledger.freeBook?.mode = .manual
        var manual = book; manual.mode = .manual
        m.acceptFree(FreeReview(book:manual,next:stock,title:review.title,allow:true,entries:[deny]))
        check(m.ledger.freeBook?.draft == stock && !m.freeBlocked(app) && m.switchIssue != nil,"pending manual edit cannot switch profiles")
        check(m.deniedNow(app) && m.freeCount==1 && m.freeChanges.count==1,"draft is separate from enforced denial")
        check(m.needsDecision(.monitor) && m.freeReviewRequired,"resolve manual draft before monitoring")
        if let prompt=m.transitionPrompt { m.decide(prompt,apply:false) }
        check(m.ledger.mode == .monitor && !m.automatic && m.ledger.autoSync == true,"monitor suspends synchronization without changing setting")
        check(!m.applicationHint.contains("开关") && m.applicationHint.contains("只显示活跃进程"),"monitor hint never instructs changing firewall permissions")
        check(m.monitorCopies.count==2 && m.monitorCopies.first?.rules==blocked && m.monitorCopies.last?.rules==strict,"monitor preview uses both confirmed local copies")
        check(m.monitorCopies.allSatisfy { $0.issue(original) != nil },"read-only previews cannot switch firewall")
        check(HistoryTicks.indices(count:31,width:170)==[0,15,30] && HistoryTicks.indices(count:24,width:620).last==23,"history keeps both endpoints")
        m.ledger.mode = .manage; m.firewall=snapshot; m.profiles.items=[p]
        check(m.applicationHint.contains("默认允许") && m.monitorCopies.isEmpty,"active management does not reuse monitor snapshots")
        m.freeDraftStrict=true
        check(m.applicationHint.contains("草稿") && m.activeLabel=="自由联网","strict draft keeps current mode")
        m.freeDraftStrict=false
        check(m.freeBlocked(app) && m.ledger.freeBook?.draft == nil,"cancel pending allow")
        check(m.ledger.selection == original && m.ledger.lastRules == strict && m.automatic,"strict selection and automatic sync unchanged")
        // Use a real Mach-O inside a bundle. A process path is not always
        // the path returned to the firewall by Security.framework.
        let url = root.resolvingSymlinksInPath().appendingPathComponent("LocalTest.app")
        let folder = url.appendingPathComponent("Contents/MacOS")
        let file = folder.appendingPathComponent("Main")
        let other = folder.appendingPathComponent("Sibling")
        let fm = FileManager.default
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let metadata = ["CFBundleExecutable":"Main","CFBundleName":"LocalTest","CFBundlePackageType":"APPL","CFBundleIdentifier":"test.local.bundle"]
        try PropertyListSerialization.data(fromPropertyList:metadata,format:.xml,options:0)
            .write(to:url.appendingPathComponent("Contents/Info.plist"))
        try fm.copyItem(at:URL(fileURLWithPath:CommandLine.arguments[0]),to:file)
        try fm.copyItem(at:file,to:other)
        let path = url.path
        let local = Program(path:file.path,name:"LocalTest")
        check(LuLuPath.fallback(local.path) == path, "bundle fallback uses the same SecCode path as LuLu")
        check(LuLuPath.executable(path) == local.path,"recover bundle executable for monitoring and revocation")
        check(LuLuPath.fallback(other.path) == other.path,"never collapse a sibling executable into its parent")
        check(LuLuPath.fallback("/usr/bin/tool") == "/usr/bin/tool","preserve standalone tool paths")
        let byPath = LuRule(key:path,path:path,name:local.name,action:0)
        check(!LuLuPath.matches(byPath,executable:other.path),"path rule never covers unselected helper")
        var exact = stock; exact[path] = [byPath]
        let bundleBook = FreeBook(origin:ManagedProfile.name,installed:exact)
        try bundleBook.validate()
        m.ledger.freeBook = bundleBook
        check(m.freeBlocked(local) && !m.freeBlocked(Program(path:other.path,name:"Sibling")),"free UI uses exact bundle rule")
        check(bundleBook.programs == [local],"persisted bundle maps to one monitored executable")
        let clear = try FreePolicy.edit(exact,programs:[local],allow:true,locks:choice)
        check(clear == stock,"revoking a bundle deny restores exact originals")
        let pin = RuleSelection(apps:[local.id:local],pins:[local.id:path],locks:[],commands:false)
        var allowed = try Fixture.plan([],[:])
        allowed[path] = [LuRule(key:path,path:path,name:local.name,action:1)]
        try RuleRevision(rules:allowed,selection:pin).validate()
        check(pin.matches(allowed) && pin.identityProblem({ _ in nil }) == nil, "strict revision retains exact path consent")
        m.firewall.profile = "Default"
        check(!m.freeSafe && !m.freeActive,"Default never becomes writable")
        var old = Ledger(); old.mode = .manage; old.autoSync = true
        let legacy = try JSONDecoder().decode(Ledger.self,from:JSONEncoder().encode(old))
        check(legacy.freeBook == nil && legacy.preferFree == nil && legacy.autoSync == true,"existing users retain their mode")
        let fresh = Model(base:root.appendingPathComponent("FreeOnboarding"))
        fresh.startServices = false
        fresh.chooseStrategy(free:true)
        check(fresh.freePreparing && fresh.ledger.allowed.isEmpty && fresh.ledger.lastRules == nil,"no whitelist prerequisite on first launch")
    }
}
