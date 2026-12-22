import Foundation

extension Regression {
    static func checkAssistant(_ root:URL) async throws {
        let git = KnownService.git
        let date = Date(timeIntervalSince1970:150)
        let item = Denial(path:git.id,count:2,last:"00:02:30")
        let denied = DenialReport(entries:[item])
        let apple = Identity(signatureIdentifier:git.key,signatureSigner:1,signatureAuthorities:[])
        check(git.matches(apple),"Apple Git helper signature matches")
        check(!git.matches(nil) && !git.matches(Identity(signatureIdentifier:git.key,signatureSigner:3,signatureAuthorities:["Test"])),"untrusted signer never gets Git grant")
        check(!git.recognizes("/tmp/git-remote-http") && KnownService.possibleKind("/tmp/git-remote-http") == .git,"lookalike has hint only")
        var stream = DenialReport.Reader()
        let json = try JSONSerialization.data(withJSONObject:["eventMessage":"blocked "+git.id+" -> private.invalid:443","subsystem":"com.objective-see.lulu"])
        stream.feed(Data(repeating:65,count:65537)); stream.feed(json + Data([10]))
        check(stream.finish().entries.isEmpty,"discard oversized line suffixes")
        stream.feed(json + Data([10]))
        check(stream.finish().entries.first?.path == git.id,"recover next valid event, discard address")
        var events = BlockTimeline()
        events.ingest(denied,now:date)
        check(events.next([git],allowed:[git.key],now:date) == nil,"already allowed rule cannot trigger a grant")
        check(events.next([git],allowed:[],now:date) == git,"first block produces Git recommendation")
        events.trace = BlockTrace(kind:.git,started:date+1,end:date+31)
        events.ingest(denied,now:date+2)
        check(events.next([git],allowed:[],now:date+2) == nil,"dedupe notification")
        check(events.rows.count == 1 && events.rows[git.id]?.count == 4 && events.trace?.rows[git.id]?.count == 2,"merge retries and isolate new detection")
        events.ingest(denied,now:date+307)
        check(events.trace?.rows[git.id]?.count == 2 && events.next([git],allowed:[],now:date+307) == git,"trace ends and cooldown expires")
        events.dismiss(git.id)
        events.ingest(denied,now:date+700)
        check(events.next([git],allowed:[],now:date+700) == nil,"ignore per component")
        for i in 0...200 { events.ingest(DenialReport(entries:[Denial(path:"/tmp/mock\(i)",count:1,last:"")]),now:date+Double(701+i)) }
        check(events.partial && events.rows.count == BlockTimeline.capacity && events.rows[git.id] == nil,"bounded in-memory history")
        let m = Model(base:root.appendingPathComponent("Assistant"))
        let f = try Fixture()
        m.startServices = false; m.ledger.managedByThisInstallation = true; m.client = f.service; m.chooseMode(.manage)
        m.services = [git]; m.firewall = f.inspect(nil)
        m.authorized = true; m.editorInFront = {false}
        var alerts = [String]()
        m.assistantPopup = { if let s = $0 { alerts.append(s.id) } }
        m.assistant.ingest(denied,now:Date()); m.announceIfNeeded(); m.announceIfNeeded()
        check(m.featuredService == git && alerts == [git.id],"background prompt once without granting")
        m.viewBlock()
        check(m.focusBlock == git.id && m.tab == .blocks,"prompt opens correct inline record")
        m.requestService(git)
        check(m.serviceChange?.granting == true && !m.dirty,"grant requires explicit review")
        guard let change = m.serviceChange else { throw FlowError.issue("missing consent") }
        m.firewall.profile = "Default"
        m.applyService(change)
        check(m.ledger.allowed.isEmpty && f.destinations.isEmpty && !m.monitoring,"profile drift blocks commit")
        m.stopAssistant()
        check(m.assistant.rows.isEmpty,"profile switch drops buffered records")
        m.firewall = f.inspect(nil); m.ledger.smartProtection = false
        m.assistant.ingest(denied,now:Date()); m.announceIfNeeded()
        check(!m.alertsOn && alerts.count == 1 && m.assistant.rows.count == 1,"strict mode remains quiet")
        m.chooseMode(.monitor)
        check(!m.monitoring && m.assistant.rows.isEmpty && f.destinations.isEmpty,"monitor mode clears history and never imports")
        if ProcessInfo.processInfo.environment["FLOWGUARD_CHECK_SYSTEM"] == "1" {
            let services = KnownService.scan()
            check(services.contains(where:{$0.key == "com.apple.ssh"}),"native SSH identity")
            check(services.allSatisfy { $0.verify() },"every suggested service verifies")
            if services.contains(git) {
                let m = Model(base:root.appendingPathComponent("RealGitFixture"))
                m.startServices = false; m.chooseMode(.manage); m.services = services
                m.firewall = f.inspect(nil); m.requestService(git)
                if let request = m.serviceChange { m.applyService(request) }
                check(m.ledger.pinnedIdentities?[git.id] == git.key && f.destinations.isEmpty,"verified Git in isolated draft only")
            }
        }
    }
}
