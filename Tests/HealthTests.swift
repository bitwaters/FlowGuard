import Foundation

extension Regression {
    static func checkHealth() throws {
        let path = "/Applications/Example.app/Contents/MacOS/Example"
        func sample(_ b:UInt64,_ percent:Double?,pid:Int32 = 30) -> Vital {
            Vital(lifetime:Lifetime(pid:pid,birth:b),cpu:percent)
        }
        var brief = HealthMonitor()
        brief.refresh([path:[sample(3,0)]],paths:[path],restricted:[path],at:1)
        brief.ingest([path:130],at:2)
        brief.refresh([:],paths:[path],restricted:[path],at:3,gone:{_ in true})
        check(brief.records[path]?.peak.retries==130 && brief.records[path]?.exited==true && brief.records[path]?.active==false,"exit settles final retry burst as recent")
        brief.muted[path]=3603
        brief.refresh([path:[sample(4,0)]],paths:[path],restricted:[path],at:21)
        check(brief.muted[path]==3603 && brief.records[path]?.active==false && brief.windows[path]?.count==0,"long gaps preserve history and mute, not retry buckets of dead processes")
        brief.refresh([:],paths:[],restricted:[],at:603)
        check(brief.records.isEmpty && !brief.muted.isEmpty,"independent expiry of history")
        brief.refresh([:],paths:[],restricted:[],at:3603)
        check(brief.muted.isEmpty,"mute expires after one hour")
        var w = HealthWindow()
        w.add(99,at:1)
        check(w.evaluate(path,at:10,instances:[],restricted:true).tags.isEmpty,"no early retry warning")
        w.add(1,at:20)
        check(w.evaluate(path,at:30,instances:[],restricted:true).tags.count == 1,"100 denials in 30 seconds")
        check(w.evaluate(path,at:31,instances:[],restricted:true).tags.isEmpty,"rolling expiry")
        var warm = HealthWindow()
        for t in 0..<30 { check(warm.evaluate(path,at:Double(t),instances:[sample(1,50)],restricted:false).cpu == 0,"moderate sample below duration") }
        check(warm.evaluate(path,at:30,instances:[sample(1,50)],restricted:false).cpu == 50,"sustained 50 percent CPU")
        check(warm.evaluate(path,at:32,instances:[sample(1,nil)],restricted:true).cpu == 0,"unreadable CPU breaks duration")
        for t in [33,38,43,48] { _ = warm.evaluate(path,at:Double(t),instances:[sample(1,90)],restricted:true) }
        check(warm.evaluate(path,at:48,instances:[sample(1,90)],restricted:true).seconds == 15,"15 seconds at 90 percent CPU")
        check(warm.evaluate(path,at:50,instances:[sample(2,95)],restricted:true).cpu == 0,"new birth resets CPU")
        check(warm.evaluate(path,at:80,instances:[sample(2,95)],restricted:true).cpu == 0,"missing samples break duration")
        var restarts = HealthWindow()
        for i in 1...4 {
            _ = restarts.evaluate(path,at:Double(i)*6,instances:[sample(UInt64(i),15)],restricted:true)
            _ = restarts.evaluate(path,at:Double(i)*6+1,instances:[],restricted:true)
        }
        check(restarts.evaluate(path,at:27,instances:[sample(4,0)],restricted:true).restarts == 3,"three fresh births even with PID reuse")
        check(restarts.evaluate(path,at:145,instances:[sample(4,0)],restricted:true).restarts == 0,"restart expiry")
        for n in 5...12 {
            _ = restarts.evaluate(path,at:Double(n)+145,instances:[sample(4,100),sample(UInt64(n),100,pid:31)],restricted:true)
        }
        check(restarts.evaluate(path,at:160,instances:[sample(4,100)],restricted:true).tags.isEmpty,"parallel workers are not restarts")
        for n in 0...5 { restarts.traffic(true,at:162+Double(n*2)) }
        check(restarts.evaluate(path,at:172,instances:[],restricted:true).transfer == 10,"continuous transfer after restriction")
        check(restarts.evaluate(path,at:173,instances:[],restricted:false).transfer == 0,"unrestricted transfer is normal")
        var h = HealthMonitor()
        h.ingest([path:120],at:0)
        for i in 0...4 { h.refresh([path:[sample(9,96)]],paths:[path],restricted:[path],at:Double(i*4)) }
        check(h.records.count == 1 && h.records[path]?.peak.tags.count == 2,"multiple symptoms merge by verified executable")
        for i in 5...10 { h.refresh([path:[sample(9,1)]],paths:[path],restricted:[path],at:Double(i*4)) }
        check(h.records[path]?.active == false && h.records[path]?.peak.cpu == 96,"keep the last incident after recovery")
        h.reset(path,at:41)
        check(h.records.isEmpty && h.windows.isEmpty,"recheck clears prior observations")
        let values = VitalSampler.usage(" 42 112.0\n 43 NaN\n 44 -123.0\n garbage")
        check(values == [42:112.0],"CPU parsing, multiple cores and invalid values")
        let packet = try JSONSerialization.data(withJSONObject:["eventMessage":"blocked \(path) -> example.invalid:443","subsystem":"com.objective-see.lulu"]) + Data([10])
        var reader = DenialReport.Reader(live:true)
        reader.countsOnly = true
        for _ in 0..<1200 { reader.feed(packet) }
        let report = reader.drainLive()
        check(report.entries.isEmpty && report.frequencies == [path:1200] && !report.incomplete,"free mode counts flood beyond attribution capacity")
        check(reader.drainLive().frequencies.isEmpty,"no duplicate retries")
        let assets = Program(path:StopTarget.assets,name:"idleassetsd")
        check(Remedy.forProgram(assets).wallpaper && !Remedy.forProgram(Program(path:path,name:"idleassetsd")).wallpaper,"only exact wallpaper path gets system actions")
        if ProcessInfo.processInfo.environment["FLOWGUARD_CHECK_SYSTEM"] == "1" {
            if let lifetime = VitalSampler.read([assets.path])?[assets.path]?.first?.lifetime {
                let target = StopTarget(sample:ProcessSample(pid:lifetime.pid,started:lifetime.birth,program:assets,bytes:Traffic()))
                try target.validate(locks:[])
                check(target.state == .running,"read-only confirmation of the system download service")
                rejects("locked system service never signalled") { try target.validate(locks:[assets.id]) }
            }
        }
    }
}
