import Foundation

extension Regression {
    static func checkProfiles(_ root:URL) async throws {
        let m = Model(base:root.appendingPathComponent("Profiles"))
        m.startServices = false
        m.ledger.mode = .manage; m.wizard = false
        m.ledger.managedByThisInstallation = true; m.ledger.autoSync = true
        let f = try Fixture()
        m.client = f.service
        let app = Fixture.main, terminal = Fixture.terminal
        let apps = [app,terminal]
        let pins = Dictionary(uniqueKeysWithValues:apps.map { ($0.id,Fixture.identity($0.id).key!) })
        var selection = RuleSelection(apps:[app.id:app,terminal.id:terminal],pins:pins,locks:[app.id],commands:true)
        selection.apply(to:&m.ledger)
        let rules = try TerminalScope.apply(true,to:Fixture.plan(apps,pins))
        m.ledger.lastRules = rules; m.ledger.lastSelected = m.selected; m.ledger.confirmedSelection = selection
        m.verifiedSelection = selection
        f.saved = rules
        m.reconcile(f.inspect(rules))
        check(m.rulesConfirmed && m.automatic,"verified editable profile")
        m.ledger.terminalTree = false
        check(!m.rulesConfirmed && m.dirty && !m.verificationMatches,"editing command scope invalidates cached comparisons")
        m.ledger.terminalTree = true
        m.verifiedSelection = nil
        check(!m.rulesConfirmed && !m.dirty,"expired signature snapshot invalidates confirmation")
        m.verifiedSelection = selection
        m.inspectedAt = Date().addingTimeInterval(-60)
        check(!m.rulesConfirmed,"display cache never extends the firewall deadline")
        m.inspectedAt = Date()
        m.ledger.allowed[app.id] = nil
        check(!m.selected.contains(app.id) && m.dirty && !m.rulesConfirmed,"in-place removal invalidates cached paths")
        m.ledger.allowed[app.id] = app
        check(m.selected.contains(app.id) && m.rulesConfirmed,"prior comparison can be restored")
        func profile(_ name:String,_ rows:Policy.SetOfRules,_ options:[String:Int] = ["passiveMode":1,"passiveModeAction":1,"passiveModeRules":0,"allowDNS":1,"allowLocalHost":0]) throws -> SavedProfile {
            SavedProfile(name:name,rules:rows,preferences:try PropertyListSerialization.data(fromPropertyList:options,format:.xml,options:0))
        }
        let a = try profile(ManagedProfile.name,rules)
        let b = try profile("Other",Fixture.plan(apps,pins))
        let open = try profile("Public",[:],["passiveMode":1,"passiveModeAction":0])
        check(a.terminal != b.terminal && a.count == b.count,"show actual terminal scope for each profile")
        let missing = try profile("Missing",[:])
        check(missing.issue(selection) != nil,"refuse a passive deny profile missing a lock")
        check(open.issue(selection) == nil && open.missing(selection).count == 1,"show inherited policy separately from explicit grants")
        let denied = try profile("Blocked",[:],["blockMode":1])
        check(denied.issue(selection) != nil,"block mode cannot supersede protected programs")
        var blocked = rules
        let key = pins[app.id]!
        blocked[key] = [LuRule(key:key,path:app.id,name:app.name,action:0)]
        let bad = try profile("Explicit",blocked,["passiveMode":0])
        check(bad.issue(selection) != nil,"block an explicit denial even in prompt mode")
        let change = ProfileChange(source:a,target:b,selection:selection)
        try change.validate(current:a.name) { $0 == a.name ? a : b }
        rejects("reject current profile drift") { try change.validate(current:"Default") { _ in b } }
        rejects("reject policy drift during confirmation") {
            try change.validate(current:a.name) { $0 == a.name ? a : try profile(b.name,b.rules,["blockMode":1]) }
        }
        rejects("reject changed command scope") { try change.validate(current:a.name) { $0 == a.name ? a : try profile(b.name,a.rules) } }
        m.profiles.items = [a,b]
        m.switchProfile = { plan in f.profile = plan.target.name }
        m.waiting = true
        check(m.switchIssue != nil,"block concurrent sync and switch")
        m.waiting = false
        f.trusted = false
        check(m.switchIssue != nil,"explain missing accessibility")
        f.trusted = true
        m.requestProfile(b)
        check(m.profileChange != nil && f.profile == a.name,"request cannot change active profile")
        m.profileChange = nil
        check(f.profile == a.name && m.rulesConfirmed,"cancel switch is inert")
        let created = m.makeCopy()
        check(created,"backup verified selection " + (m.error ?? ""))
        let copy = try m.readCopy()
        check(copy.revision.selection == selection && copy.mode == .smart,"backup round trip includes command scope")
        m.ledger.terminalTree = false
        check(m.switchIssue != nil,"pending local draft needs attention")
        m.revertSelection()
        try await wait(m)
        check(!m.dirty && m.ledger.includeTerminalCommands,"revert unsubmitted selection without import")
        m.requestProfile(b)
        m.changeProfile(m.profileChange!)
        try await wait(m)
        check(f.profile == b.name && m.offline && m.readOnlyProfile && m.automatic && f.destinations.isEmpty,"switch away pauses writes without dropping sync preference")
        m.profiles.items = [a,b]
        m.requestProfile(a)
        m.changeProfile(m.profileChange!)
        try await wait(m)
        check(m.rulesConfirmed && m.automatic && f.destinations.isEmpty && m.ledger.selection == selection,"switch back verifies exact ledger without import")
        m.profiles.items = [a,b]
        m.requestProfile(b)
        m.switchProfile = { _ in throw FlowError.issue("simulated refusal") }
        m.changeProfile(m.profileChange!)
        try await wait(m)
        check(m.error != nil && f.profile == a.name && m.rulesConfirmed,"failed switch reports actual state")
        selection.commands = false
        let old = LocalCopy(time:Date(),revision:RuleRevision(rules:b.rules,selection:selection),mode:.manual)
        m.loadCopy(old)
        try await wait(m)
        check(m.dirty && m.ledger.requiresApproval == true && m.syncMode == .manual && f.destinations.isEmpty,"restore stages draft without network changes")
        var ledger = Ledger()
        ledger.record(["a":Traffic(down:34),"b":Traffic(up:8)])
        check(ledger.hours?.values.reduce(Traffic(),+).total == 42,"hourly totals use byte deltas")
        ledger.record(["a":Traffic(down:1)],date:Date(timeIntervalSinceNow:86400*2))
        check(ledger.hours?.values.reduce(Traffic(),+).total == 1,"daily chart resets at day boundary")
    }
}
