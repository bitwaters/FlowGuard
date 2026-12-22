import Foundation

extension Regression {
    static func checkRC2(_ root:URL) async throws {
        var reader = DenialReport.Reader()
        func event(_ msg:String,subsystem:String = "com.objective-see.lulu") throws -> Data {
            var data = try JSONSerialization.data(withJSONObject:["timestamp":"2026-01-01 12:01:20.55","eventMessage":msg,"subsystem":subsystem])
            data.append(10); return data
        }
        let message = "blocked /System/Library/StagedFrameworks/Safari/WebKit.framework/XPCServices/com.apple.WebKit.Networking.xpc -> example.invalid:443 (rule: *)"
        let data = try event(message)
        reader.feed(data.prefix(25))
        reader.feed(data.dropFirst(25))
        reader.feed(data)
        reader.feed(try event(message,subsystem:"other"))
        reader.feed(try event("blocked <private> -> hidden"))
        reader.feed(Data("not json\n".utf8))
        let result = reader.finish()
        check(result.incomplete && result.entries.count == 1 && result.entries[0].count == 2,"streaming diagnostic aggregation and partial log")
        let row = result.entries[0]
        check(!row.path.contains("example.invalid") && row.last == "12:01:20","no endpoint in report")
        check(row.matchesWebKit && row.relates(to:Fixture.main,safari:true) && !row.relates(to:Fixture.main,safari:false),"associate WebKit only for Safari")
        let helper = Program(path:"/Applications/Example.app/Contents/XPCServices/Networking.xpc/Contents/MacOS/NetworkService",name:"NetworkService")
        check(ComponentRole.guess(helper) == .network,"recognize network XPC")
        for folder in ["Updater","CrashReporter","LoginItems","Extension","CloudBackup","Telemetry"] {
            let path = "/Applications/Example.app/Contents/" + folder + "/NetworkService"
            check(!ComponentRole.guess(Program(path:path,name:"NetworkService")).recommended,"exclude risky network helper "+folder)
        }
        check(!FamilyPlan.check(Family(id:Fixture.main.ownerID,main:Fixture.main,members:[Fixture.main,helper])).suggested.contains(where:{!$0.main}),"name cannot authorize unverified network helper")
        var draft = Ledger()
        draft.pinnedIdentities = [Fixture.main.id:NetworkComponents.safari]
        check(NetworkComponents.needsWeb(draft),"Safari requires shared service")
        draft.pinnedIdentities?[helper.id] = NetworkComponents.web
        check(!NetworkComponents.needsWeb(draft),"no duplicate shared service")
        let app = Fixture.main, term = Fixture.terminal, child = Fixture.helper
        check(StopTarget.protected(child,locks:[app.id]) && StopTarget.protected(app,locks:[child.id]),"locked family protected")
        check(StopTarget.protected(term,locks:[]) && StopTarget.protected(Program(path:"/Applications/LuLu.app/Contents/MacOS/LuLu",name:"LuLu"),locks:[]),"terminal and firewall protected")
        let system = Program(path:"/usr/libexec/networkserviceproxy",name:"networkserviceproxy")
        check(StopTarget.protected(system,locks:[]),"core service disabled before review")
        let wallpaper = Program(path:StopTarget.assets,name:"idleassetsd")
        check(!StopTarget.protected(wallpaper,locks:[]) && StopTarget.protected(wallpaper,locks:[wallpaper.id]),"wallpaper exception respects locks")
        let stale = StopTarget(sample:ProcessSample(pid:1,started:1,program:app,bytes:Traffic()))
        rejects("never terminate system init"){ try stale.validate(locks:[]) }
        let staleUser = StopTarget(sample:ProcessSample(pid:getppid(),started:1,program:app,bytes:Traffic()))
        rejects("stale PID never accepted"){ try staleUser.validate(locks:[]) }
        let paths = [app,child,term]
        let apps = Dictionary(uniqueKeysWithValues: paths.map { ($0.id,$0) })
        let pins = apps.mapValues { Fixture.identity($0.id).key! }
        var selection = RuleSelection(apps:apps,pins:pins,locks:[term.id],commands:true)
        let plan = try TerminalScope.apply(true,to:Fixture.plan(paths,pins))
        func request(_ subset:Set<String>) -> StopRequest {
            StopRequest(targets:[stale],paths:subset,selection:selection,title:"Example",block:true,family:true)
        }
        let revoke = try request([app.id,child.id]).plan(plan,keys:[pins[app.id]!])
        check(revoke.proposed.count == plan.count-2 && TerminalScope.includesCommands(revoke.proposed),"combined action retains terminal tree")
        rejects("shared identity cannot be revoked"){ _ = try request([app.id]).plan(plan,keys:[pins[child.id]!]) }
        rejects("no terminal revocation"){ _ = try request([term.id]).plan(plan,keys:[pins[term.id]!]) }
        selection.locks.insert(child.id)
        rejects("stop cannot change lock"){ _ = try request([child.id]).plan(plan,keys:[pins[child.id]!]) }
        selection.locks.remove(child.id)
        let fake = try Fixture()
        fake.saved = plan
        let model = Model(base:root.appendingPathComponent("rc2"))
        model.startServices = false; model.ledger.managedByThisInstallation = true; model.client = fake.service
        model.ledger.mode = .manage; model.ledger.autoSync = true; model.wizard = false
        selection.apply(to:&model.ledger)
        model.ledger.lastRules = plan; model.ledger.lastSelected = model.selected
        model.ledger.confirmedSelection = selection
        model.verifiedSelection = selection; model.reconcile(fake.inspect(plan))
        await model.runStop(request([app.id]),picked:[1])
        check(model.ledger.selection == selection && fake.destinations.isEmpty,"invalid process aborts before any firewall change")
        model.ledger.clearOwner(app.ownerID)
        model.handlingStop = true
        var wrong = revoke.proposed
        wrong["*"]?[0].uuid = UUID().uuidString
        await model.syncNow(revocation:SyncReview(installed:plan,proposed:wrong))
        check(fake.destinations.isEmpty && !model.syncError.isEmpty,"changed scope or revision stops transaction")
        await model.syncNow(revocation:revoke)
        check(model.rulesConfirmed && Policy.compare(fake.saved,revoke.proposed) && fake.destinations == [ManagedProfile.name],"exact removal and readback")
        model.handlingStop = false
        fake.profile = "Default"
        rejects("combined action refuses Default"){ try SyncGuard.verify(fake.inspect(nil),revoke.proposed) }
        check(!model.blocksQuit,"action completed")
    }
}
