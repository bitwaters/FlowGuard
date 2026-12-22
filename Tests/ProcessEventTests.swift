import Foundation

extension Regression {
    static func checkProcessEvents(_ root:URL) throws {
        let foo = CallerEvidence(ownerID:"/Foo.app",chain:["Foo","git","git-remote-http"],foreground:true,terminal:false)
        let bar = CallerEvidence(ownerID:"/Bar.app",chain:["Bar","git-remote-http"],foreground:false,terminal:false)
        let path = KnownService.git.id
        let start = Date(timeIntervalSince1970:100)
        let a = ObservedCall(path:path,pid:12,began:start,sampled:start+0.002,caller:foo,ended:start+0.005)
        let b = ObservedCall(path:path,pid:12,began:start+0.050,sampled:start+0.052,caller:bar,ended:start+0.055)
        let helper = KnownService.git.program
        check(!DependencySampler.needsHint(client:helper,parentPath:path,owner:bar.ownerID,existing:[a]),"pre-exec copy does not trigger debug logging")
        check(!DependencySampler.needsHint(client:helper,parentPath:nil,owner:foo.ownerID,existing:[a]),"same caller does not need extra logging")
        check(DependencySampler.needsHint(client:helper,parentPath:nil,owner:bar.ownerID,existing:[a]),"competing tool can request a PID hint")
        var first = Denial(path:path,count:1,last:"",occurred:start+0.003)
        var second = Denial(path:path,count:1,last:"",occurred:start+0.053)
        first.associate([a,b]); second.associate([a,b])
        check(first.attribution?.caller == foo && second.attribution?.caller == bar,"same PID reused across short lifetimes")
        check(Attribution.match([a,b],path:path,at:start+0.020) == nil,"never join after exit")
        let competing = ObservedCall(path:path,pid:15,began:start,sampled:start+0.003,caller:bar)
        var unresolved = Denial(path:path,count:1,last:"",occurred:start+0.003)
        unresolved.associate([a,competing])
        check(unresolved.attribution == .ambiguous && unresolved.candidates == ["Bar","Foo"],"do not prefer foreground during contention")
        var invalid = Denial(path:path,count:1,last:"")
        invalid.associate([a])
        check(invalid.attribution == nil,"no arrival-time guesses for missing timestamps")
        var history = BlockTimeline()
        history.ingest(DenialReport(entries:[second,first,first]),now:start+48)
        check(history.rows[path]?.attribution?.caller == bar && history.groups.count == 2,"delayed logs preserve separate callers")
        check(history.groups.values.first(where:{$0.attribution?.caller == foo})?.count == 2,"deduplicate per owner only")
        check(history.trace == nil && history.rows[path]?.count == 3,"passive processing without a trace")
        let detail = Denial(path:"/tmp/helper",count:1,last:"",occurred:start+1,attribution:.linked(foo))
        history.ingest(DenialReport(entries:[detail]),now:start+49)
        check(history.peers(for:history.rows[detail.path]!,traceOnly:false).map(\.path) == [path],"unfiltered dependency link preserved after second caller")
        let event = ["eventMessage":"blocked "+path+" -> sample.invalid:443","timestamp":"2026-01-01 08:29:33.123456+0000","subsystem":"com.objective-see.lulu"]
        let bytes = try JSONSerialization.data(withJSONObject:event)+Data([10])
        var stream = DenialReport.Reader(live:true)
        stream.feed(bytes+bytes)
        let entries = stream.drainLive().entries
        check(entries.count == 2 && entries.allSatisfy{$0.path == path && $0.count == 1 && $0.occurred != nil},"live reader preserves individual denials without addresses")
        check(stream.drainLive().entries.isEmpty,"live events drained once")
        let packet = Data([0,0]) + bytes + bytes + bytes
        for cut in [3, bytes.count + 1, bytes.count + 2, bytes.count + 3, packet.count - 1] {
            stream.feed(packet[2..<cut]); stream.feed(packet[cut...])
            let result = stream.drainLive()
            check(result.entries.count == 3 && !result.incomplete,"carry split lines including nonzero offsets")
        }
        stream.feed(Data(repeating:65,count:65536))
        stream.feed(Data([65,10])+bytes)
        let recovered = stream.drainLive()
        check(recovered.entries.count == 1 && recovered.incomplete,"recover in same buffer after oversized line")
        for _ in 0...1024 { stream.feed(bytes) }
        let overflow = stream.drainLive()
        check(overflow.entries.count == 1024 && overflow.incomplete && !stream.incomplete,"bounded event buffer, visible overflow")
        let rootPath = "/System/Example.app", executable = rootPath + "/Contents/MacOS/Example"
        let old = ObservedCall(path:executable,pid:22,began:start,sampled:start+0.1,caller:bar)
        let fresh = ObservedCall(path:executable,pid:23,began:start,sampled:start+0.2,caller:foo)
        var appEvent = Denial(path:rootPath,count:1,last:"",occurred:start+0.1,sourcePID:23)
        appEvent.associate([old,fresh])
        check(appEvent.sourcePID == nil && appEvent.attribution?.caller == foo,"only the logged PID and app executable match")
        appEvent.sourcePID = 24
        appEvent.associate([old,fresh])
        check(appEvent.attribution == nil,"missing source PID is not assigned to a different process")
        check(Attribution.match([old],path:"/System",at:start) == nil,"no arbitrary directory matches")
        check(Attribution.match([old],path:rootPath,at:start)?.caller == bar,"app bundle matches its immediate executable")
        func line(_ msg:String,_ timestamp:String = "100000",thread:Int = 101,pid:Int=800) throws -> Data {
            let body:[String:Any] = ["timestamp":"2026-10-01 05:00:00."+timestamp+"+0000","eventMessage":msg,"processID":pid,
                                     "threadID":thread,"subsystem":"com.objective-see.lulu"]
            return try JSONSerialization.data(withJSONObject:body)+Data([10])
        }
        let hint = try line("found matching rule for 23/Example: RULE: pid: all, action: 0, type: 1")
        let block = "blocked "+rootPath+" -> sample.invalid:443"
        stream.feed(hint)
        check(stream.drainLive().entries.isEmpty,"decision without a denial is not a block")
        stream.feed(try line(block,"101000"))
        stream.feed(try line(block,"102000"))
        let matched = stream.drainLive().entries
        check(matched.count == 2 && matched[0].sourcePID == 23 && matched[1].sourcePID == nil,"pid hint used once and never confused with extension pid")
        for row in [try line(block,"210000"),try line(block,"101000",thread:99),try line(block,"100001",pid:3),
                    try line("blocked /tmp/AnotherTool -> sample.invalid","101000"),try line(block,"050000")] {
            stream.feed(hint+row)
            check(stream.drainLive().entries.first?.sourcePID == nil,"reject mismatched decision, thread, extension, order or age")
        }
        stream.feed(try line(block,"100116")+line(block,"100502"))
        let times = stream.drainLive().entries.compactMap(\.occurred)
        check(times.count == 2 && abs(times[1].timeIntervalSince(times[0])-0.000386) < 0.000001,"microsecond timestamps survive high-rate retries")
        let m = Model(base:root.appendingPathComponent("auto"))
        let f = try Fixture()
        m.startServices = false; m.client = f.service; m.chooseMode(.manage)
        let before = m.groups.count
        m.programs[Fixture.main.path] = Fixture.main
        check(m.groups.count == before+1,"family cache invalidates for new processes")
        m.roots[Fixture.main.ownerID] = Fixture.main
        check(m.groups.contains(where:{$0.main == Fixture.main}),"family cache invalidates for updated app roots")
        m.firewall = f.inspect(nil); m.services = [.git]; m.assistant = history
        var refreshed = 0
        let updates = m.objectWillChange.sink { refreshed += 1 }
        var retry = history
        retry.ingest(DenialReport(entries:[second]),now:start+50)
        m.receiveTimeline(retry)
        check(refreshed == 0 && m.assistant.rows[path]?.count == 4,"background retries retain counts without redrawing unrelated views")
        var changed = first
        changed.occurred = start+2
        retry.ingest(DenialReport(entries:[changed]),now:start+51)
        m.receiveTimeline(retry)
        check(refreshed == 1 && m.assistant.rows[path]?.attribution?.caller == foo,"new caller refreshes immediately")
        updates.cancel()
        check(m.pendingBlocks == 1,"one outstanding permission across multiple owners")
        m.dismissReminder(.git)
        check(m.pendingBlocks == 0 && m.assistant.groups.count == 3,"ignoring a reminder retains evidence")
        m.stopAssistant()
        check(m.assistant.groups.isEmpty && m.correlation == nil && f.destinations.isEmpty,"no automatic grants or retained evidence")
    }
}
