import Foundation

extension Regression {
    static func checkDependencies(_ root:URL) throws {
        let path = "/opt/homebrew/Cellar/gh/1.0/bin/gh"
        let tool = ProcessNode(pid:104,start:4,parent:103,app:Program(path:path,name:"gh"))
        let shell = ProcessNode(pid:103,start:3,parent:102,app:Program(path:"/bin/sh",name:"sh"))
        let app = ProcessNode(pid:102,start:2,parent:1,app:Fixture.main)
        let chain:[Int32:ProcessNode] = [102:app,103:shell]
        let a = tool.ancestor(foreground:Fixture.main.bundle,lookup:{chain[$0]})
        check(a?.foreground == true && a?.chain == ["Example","sh","gh"],"multi-hop chain ties foreground owner to tool")
        check(tool.ancestor(foreground:nil,lookup:{_ in nil}) == nil,"missing parent supplies no attribution")
        let reused = ProcessNode(pid:103,start:5,parent:1,app:Fixture.main)
        check(tool.ancestor(foreground:nil,lookup:{_ in reused}) == nil,"reject reused parent PID")
        let cycle = ProcessNode(pid:103,start:4,parent:104,app:shell.app)
        check(tool.ancestor(foreground:nil,lookup:{_ in cycle}) == nil,"stop on parent cycle")
        let terminal = ProcessNode(pid:103,start:1,parent:1,app:Fixture.terminal)
        let b = tool.ancestor(foreground:nil,lookup:{_ in terminal})
        check(b?.terminal == true && b?.foreground == false,"terminal ancestry distinct from a global grant")
        let now = Date(timeIntervalSince1970:1000)
        let sample = ObservedCall(path:path,pid:104,began:now-1,sampled:now,caller:a)
        let concurrent = ObservedCall(path:path,pid:114,began:now-1,sampled:now,caller:b)
        let link = Attribution.match([sample],path:path,at:now)
        check(link?.caller?.title == "Example","exact tool path and time match")
        check(Attribution.match([sample,concurrent],path:path,at:now) == .ambiguous,"concurrent tools cannot impersonate one caller")
        check(Attribution.match([sample],path:path,at:now+4) == nil,"stale observation not a dependency")
        check(Attribution.match([sample],path:path,at:now-1.2) == nil,"future launch excluded")
        check(Attribution.match([sample],path:"/tmp/gh",at:now) == nil,"basename collision cannot inherit caller")
        var reader = DenialReport.Reader()
        let event = ["eventMessage":"blocked "+path+" -> ignored.invalid:443","timestamp":"2026-09-02 09:58:00.125000+0000","subsystem":"com.objective-see.lulu"]
        reader.feed(try JSONSerialization.data(withJSONObject:event) + Data([10]))
        check(reader.finish().entries.first?.occurred != nil,"timestamp retained without endpoint")
        let git = KnownService.git
        var timeline = BlockTimeline()
        timeline.trace = BlockTrace(kind:.git,started:now,end:now+30)
        let rows = [Denial(path:path,count:1,last:"",occurred:now,attribution:link),
                    Denial(path:git.id,count:2,last:"",occurred:now+1,attribution:link),
                    Denial(path:"/tmp/other",count:1,last:"",occurred:now-1,attribution:link)]
        timeline.ingest(DenialReport(entries:rows),now:now+2)
        check(timeline.trace?.rows.count == 2,"late event outside diagnostic window excluded")
        let origin = timeline.rows[path]!
        check(timeline.peers(for:origin,traceOnly:true).map(\.path) == [git.id],"related multi-tool blocks grouped by application")
        timeline.ingest(DenialReport(entries:[Denial(path:git.id,count:1,last:"",attribution:.ambiguous)]),now:now+3)
        check(timeline.peers(for:origin,traceOnly:true).isEmpty,"ambiguous new event clears old association")
        var retry = BlockTrace(kind:.git,started:now,end:now+30,retry:git)
        check(retry.verdict?.contains("无法确认") == true,"silence cannot verify success")
        retry.transferred = true
        check(retry.verdict?.contains("接收数据") == true,"distinguish received bytes from task success")
        retry.rows[git.id] = timeline.rows[git.id]
        check(retry.verdict?.contains("仍有拦截") == true,"retry denial takes precedence over observed data")
        check(!NetworkChecks.proxyEnabled(["HTTPEnable":0]) && NetworkChecks.proxyEnabled(["ProxyAutoConfigEnable":1]),"system proxy flags only")
        check(ExternalTools.inspect("/tmp/gh") == nil && !ExternalTools.safe("/opt/homebrew/../tmp/gh"),"untrusted location gets no quick action")
        check(KnownService.possibleKind(path) == .git && KnownService.possibleKind("/tmp/npm") == .developer,"unverified names are clues only")
        check(KnownService.git.impact.contains("推送"),"Git transfer explanation distinct from CLI")
        check(ExternalTools.tools["brew"] == nil && ExternalTools.tools["npm"] == nil,"do not grant script launchers as native binaries")
        let fixture = try Fixture()
        let m = Model(base:root.appendingPathComponent("Attribution"))
        m.startServices = false; m.ledger.managedByThisInstallation = true; m.client = fixture.service; m.chooseMode(.manage)
        m.firewall = fixture.inspect(nil); m.authorized = true
        m.checks.dns = .failure
        check(m.finding(retry).contains("DNS"),"DNS issue avoids widening permissions")
        if ProcessInfo.processInfo.environment["FLOWGUARD_CHECK_SYSTEM"] == "1" {
            for item in ExternalTools.scan() {
                check(item.verify() && item.origin != nil,"external executable revalidated")
                check(item.byPath == (item.key == item.id),"external permission scope matches identity")
                if item.program.name == "gh" {
                    check(item.impact.contains("GitHub CLI"),"detected native GitHub CLI with specific advice")
                    m.services = [item]
                    m.requestService(item,recheck:true)
                    check(m.serviceChange?.granting == true && m.ledger.allowed.isEmpty,"path access requires confirmation")
                    m.serviceChange = nil
                    check(m.ledger.allowed.isEmpty && fixture.destinations.isEmpty,"cancel grant has no firewall effect")
                    m.requestService(item)
                    if let request = m.serviceChange { m.applyService(request) }
                    check(m.ledger.pinnedIdentities?[item.id] == item.key && fixture.destinations.isEmpty,"third-party grant in isolated local draft")
                }
            }
        }
    }
}
