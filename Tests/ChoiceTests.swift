import Foundation

extension Regression {
    static func choiceTests(_ root:URL) async throws {
        let main = Fixture.main, helper = Fixture.helper, term = Fixture.terminal
        let item = ProtectionChoice(program:main,reason:.active)
        let terminalItem = ProtectionChoice(program:term,reason:.optional)
        let special = Program(path:"/usr/bin/curl",name:"curl")
        let builtin = Program(path:Policy.system.keys.first!,name:"System")
        let inventory = ProtectionInventory(connected:[main.ownerID],browser:term.ownerID,selected:[helper],added:[special])
        let options = inventory.choices(installed:[main,main,term,builtin])
        check(options.count == 3 && Set(options.map(\.id)) == [main.ownerID,term.ownerID,special.path],"dynamic app discovery, deduplication and no system duplicates")
        check(options.first?.id == main.ownerID && options.first?.reason == .active,"active helper contributes to one application")
        check(options.first(where:{$0.id == term.ownerID})?.reason == .browser,"browser follows current system association")
        check(!ChoiceReason.background.suggested && !ChoiceReason.running.suggested,"running alone does not imply a recommendation")
        check(ChoiceReason.classify(browser:false,running:false,connected:false,category:"",schemes:["rdp"],program:main) == .remote,"remote connection role from local metadata")
        let picker = ProtectionPicker(selection:Ledger().selection,preview:options)
        check(picker.draft.choices.allowed.isEmpty && picker.visible.count == 3,"fresh recommendations never auto-grant")
        picker.filter = 1
        check(picker.visible.count == 2,"recommendations exclude optional CLI")
        picker.query = "curl"
        check(picker.visible.map(\.id) == [special.path],"search across all programs")
        var ledger = Ledger()
        ledger.allowed[term.id] = term; ledger.pinnedIdentities = [term.id:TerminalScope.identifier]
        ledger.terminalTree = true
        var proposal = ProtectionDraft(ledger.selection)
        proposal.remove(term.ownerID)
        check(!proposal.choices.includeTerminalCommands && ledger.includeTerminalCommands,"draft cancellation never revokes live terminal inheritance")
        check(proposal.restore(term.ownerID) && proposal.choices.includeTerminalCommands,"reselect restores explicit command inheritance")
        let mainUnit = AccessUnit(id:"a",items:[main],role:.primary,suggested:true,key:Fixture.identity(main.id).key,main:true,samePublisher:true)
        let engine = AccessUnit(id:"b",items:[helper],role:.engine,suggested:true,key:Fixture.identity(helper.id).key,main:false,samePublisher:true)
        let updater = Program(path:main.ownerID + "/Contents/Helpers/Updater",name:"Updater")
        let optional = AccessUnit(id:"c",items:[updater],role:.updater,suggested:false,key:"updater",main:false,samePublisher:true)
        let plan = FamilyPlan(paths:[main.id,helper.id,updater.id],units:[mainUnit,engine,optional])
        try proposal.include(plan,for:item)
        check(proposal.entries(item.id).count == 2 && proposal.choices.allowed[updater.id] == nil,"only main and verified recommended helpers")
        check(ledger.allowed.count == 1 && ledger.protectedPaths == nil,"editing never mutates live state")
        var changed = ledger
        changed.protectedPaths = [term.id]
        rejects("changed locks invalidate a stale confirmation") { try proposal.apply(to:&changed) }
        var protected = ProtectionDraft(changed.selection)
        protected.remove(term.ownerID)
        check(protected.locked(terminalItem.id) && protected.choices.includeTerminalCommands,"locked group cannot be removed")
        var foreign = engine
        foreign.samePublisher = false
        rejects("unverified helper not auto-granted") {
            try protected.include(FamilyPlan(paths:plan.paths,units:[mainUnit,foreign]),for:item)
        }
        var anonymous = mainUnit
        anonymous.key = nil
        rejects("unsigned app cannot be silently allowed by path") {
            try protected.include(FamilyPlan(paths:[main.id],units:[anonymous]),for:item)
        }
        try proposal.apply(to:&ledger)
        check(ledger.allowed.count == 3 && ledger.includeTerminalCommands,"only confirmation commits choices")
        let selected = ProtectionPicker(selection:ledger.selection,preview:options)
        selected.filter = 2
        check(selected.visible.count == 2,"selected count is grouped by owner")
        selected.draft.remove(item.id)
        check(selected.visible.count == 1 && selected.draft.choices.allowed[helper.id] == nil,"group removal includes children")
        let fixture = try ProfileFixture()
        let model = Model(base:root.appendingPathComponent("Choices"))
        model.startServices = false; model.client = fixture.fake.service
        model.chooseMode(.manage); try await wait(model)
        model.firewall = fixture.read(nil)
        model.presentSetup()
        var confirmed = ProtectionDraft(model.ledger.selection)
        try confirmed.include(plan,for:item)
        check(fixture.events.isEmpty && model.ledger.allowed.isEmpty,"no import before confirmation")
        await model.runSetup(driver:fixture.client(),proposal:confirmed)
        check(model.automatic && model.aligned && model.ledger.allowed.count == 2 &&
              fixture.fake.saved.count == 13 && fixture.events == ["create","import","deny"],"picker commits through guarded setup and readback")
        let reopened = try Ledger.readValidated(model.url)
        check(reopened.allowed == confirmed.choices.allowed && reopened.selection == confirmed.choices.selection,"confirmed choices persist without personal defaults")
        if ProcessInfo.processInfo.environment["FLOWGUARD_CHECK_SYSTEM"] == "1" {
            let real = try terminalItem.verifiedPlan(known:[])
            var fresh = ProtectionDraft(Ledger().selection)
            try fresh.include(real,for:terminalItem)
            check(fresh.choices.pinnedIdentities?[term.id] == TerminalScope.identifier &&
                  !fresh.choices.includeTerminalCommands,"real Terminal selection has no implicit shell grants")
        }
    }
}
