import SwiftUI
import AppKit

// Offscreen windows with synthetic data only. Never launch the installed app or inspect LuLu.
@main @MainActor struct Render {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if let icon=NSImage(contentsOfFile:"docs/icon.png") { app.applicationIconImage=icon }
        app.appearance = NSAppearance(named:.aqua)
        let out = URL(fileURLWithPath:CommandLine.arguments[2])
        let m = Model(base:URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("Preview"))
        m.startServices = false
        m.client.trusted = { fatalError("Unexpected permission request") }
        m.client.inspect = { _ in fatalError("Unexpected firewall inspection") }
        m.client.apply = { _,_,_,_ in fatalError("Unexpected import") }
        func capture<V:View>(_ view:V,_ filename:String,width:CGFloat=1080,height:CGFloat=728,fit:Bool=false) throws {
            let host = NSHostingView(rootView:view)
            let natural = host.fittingSize
            let size = fit && natural.height > 0 ? natural : NSSize(width:width,height:height)
            host.sizingOptions = []
            host.frame = NSRect(origin:.zero,size:size)
            let window = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.borderless],backing:.buffered,defer:false)
            window.contentView = host
            RunLoop.main.run(until:Date(timeIntervalSinceNow:0.38))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { fatalError("missing bitmap \(filename) \(host.bounds) \(natural)") }
            host.cacheDisplay(in:host.bounds,to:bitmap)
            try bitmap.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(filename+".png"))
            print(filename,host.bounds,host.fittingSize)
        }
        // The welcome card must not block the application quit event with a sheet.
        let root = NSHostingView(rootView:Dashboard(m:m))
        let screen = NSWindow(contentRect:NSRect(x:0,y:0,width:1080,height:728),
                              styleMask:[.titled],backing:.buffered,defer:false)
        screen.isReleasedWhenClosed = false
        screen.contentView = root
        screen.alphaValue = 0
        screen.orderFront(nil)
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.8))
        guard screen.attachedSheet == nil, m.wizard, m.ledger.mode == nil,
              !m.blocksQuit, !m.started, !FileManager.default.fileExists(atPath:m.url.path) else {
            throw FlowError.issue("Unexpected first-run sheet, service or data")
        }
        print("First run has no modal sheet, no data and no pending work")
        try capture(Dashboard(m:m),"first-run")
        m.wizard = false
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.35))
        screen.orderOut(nil)
        try capture(Welcome(m:m),"welcome",width:552,height:460,fit:true)
        m.prerequisites = .absent
        try capture(Welcome(m:m,steps:true),"installer",width:552,height:460,fit:true)
        m.installPhase = .downloading(52)
        try capture(Welcome(m:m,steps:true),"installer-progress",width:552,height:460,fit:true)
        m.installPhase = nil
        m.installIssue = "官方安装包响应异常，未安装。请稍后重试。"
        try capture(Welcome(m:m,steps:true),"installer-retry",width:552,height:460,fit:true)
        m.installIssue = ""
        m.prerequisites = .available
        try capture(Welcome(m:m,steps:true),"installer-access",width:552,height:460,fit:true)
        m.authorized = true
        try capture(Welcome(m:m,smart:false,steps:true),"installer-strict",width:552,height:460,fit:true)
        m.authorized = false; m.prerequisites = .checking
        m.chooseMode(.monitor)
        m.net = "Wi-Fi"
        for (i,name) in ["Preview","Notes","Mail","Calendar","Reminders","Calculator"].enumerated() {
            let p = Program(path:"/System/Applications/\(name).app/Contents/MacOS/\(name)",name:name)
            let rate = Traffic(down:1_245_200/Int64((i+1)*(i+1)),up:2700/Int64(i+1))
            m.programs[p.id] = p; m.roots[p.ownerID] = p
            m.live[p.id] = [Int32(i+101)]
            m.speed[p.id] = rate
            m.session[p.id] = Traffic(down:rate.down*90,up:rate.up*90)
            m.ledger.record([p.id:Traffic(down:rate.down*180,up:rate.up*180)])
        }
        for i in 0..<45 {
            m.graph.append(Traffic(down:Int64(1_410_000 + 440_000 * sin(Double(i)*0.35) + 136_000 * cos(Double(i)*0.92)),
                                   up:Int64(5500 + 1400 * cos(Double(i)*0.54) + 380 * sin(Double(i)*1.28))))
        }
        m.lastRead = Date()
        try capture(Dashboard(m:m),"monitor")
        m.chooseMode(.manage)
        m.firewall = Firewall()
        try capture(Dashboard(m:m),"manage")
        m.firewall.version = "4.6.0"; m.firewall.enabled = true; m.firewall.profile = "Default"
        let catalog:[ProtectionChoice] = [
            ("Safari",ChoiceReason.browser),("Mail",.active),("Messages",.messaging),("FaceTime",.running),
            ("Calendar",.optional),("Notes",.optional),("Preview",.optional)
        ].map { name,role in
            let folder = name == "Safari" ? "/Applications" : "/System/Applications"
            return ProtectionChoice(program:Program(path:"\(folder)/\(name).app/Contents/MacOS/\(name)",name:name),reason:role)
        }
        try capture(ProtectionSheet(m:m,preview:catalog),"protect-empty",fit:true)
        m.setupAccess = true
        m.ledger.allowed[catalog[0].program.id] = catalog[0].program
        m.ledger.protectedPaths = [catalog[0].program.id]
        m.ledger.allowed[catalog[1].program.id] = catalog[1].program
        m.ledger.pinnedIdentities = [catalog[0].program.id: NetworkComponents.safari]
        let web = Program(path:"/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",name:NetworkComponents.web)
        m.webService = web
        try capture(ProtectionSheet(m:m,preview:catalog),"protect",fit:true)
        let demo = ProcessSample(pid:101,started:1,program:catalog[1].program,bytes:Traffic())
        let stop = StopRequest(targets:[StopTarget(sample:demo)],paths:[demo.program.id],selection:m.ledger.selection,title:"Mail",block:true,family:true)
        try capture(StopSheet(m:m,request:stop),"stop",fit:true)
        let report = DenialReport(entries:[Denial(path:web.path,count:12,last:"12:14:10"),Denial(path:StopTarget.assets,count:6,last:"12:14:09")])
        try capture(DiagnosticSheet(m:m,request:DiagnosticRequest(),preview:report),"diagnostics",fit:true)
        try capture(SharingSheet(m:m,offer:SharingOffer(original:RuleSelection(apps:[:],pins:[:],locks:[],commands:false),proposed:m.ledger.selection,service:web)),"sharing",fit:true)
        app.appearance = NSAppearance(named:.darkAqua)
        try capture(ProtectionSheet(m:m,preview:catalog),"protect-dark",fit:true)
        app.appearance = NSAppearance(named:.aqua)
        let safari = catalog[0].program
        let assets = Program(path:StopTarget.assets,name:"idleassetsd")
        let terminal = Program(path:TerminalScope.executable,name:"Terminal")
        let demoPrograms = [safari,web,assets,terminal]
        for (i,p) in demoPrograms.enumerated() {
            m.programs[p.id] = p
            if p.bundle != nil { m.roots[p.ownerID] = p }
            m.live[p.id] = [Int32(i+2001)]
            m.speed[p.id] = Traffic(down:[570000,0,1380000,200][i],up:[4200,0,530,0][i])
            m.ledger.record([p.id:Traffic(down:10000000/Int64(i+1),up:51000)])
        }
        m.ledger.allowed[web.id] = web
        m.ledger.allowed[terminal.id] = terminal
        for p in m.programs.values where p.bundle != nil && p.id != safari.id {
            m.ledger.allowed[p.id] = p
        }
        m.ledger.protectedPaths = [catalog[1].program.id]
        let pins = Dictionary(uniqueKeysWithValues:m.ledger.allowed.keys.map { path in
            (path,path == web.path ? NetworkComponents.web : path == safari.path ? NetworkComponents.safari : path)
        })
        m.ledger.pinnedIdentities = pins
        var rules:Policy.SetOfRules = ["*":[LuRule(key:"*",path:"*",name:"Block",action:0)]]
        for (path,key) in Policy.system { rules[key] = [LuRule(key:key,path:path,name:key,type:0,action:1)] }
        for (path,key) in pins {
            let sig = Identity(signatureIdentifier:key,signatureSigner:1,signatureAuthorities:[])
            rules[key] = [LuRule(key:key,path:path,name:key,action:1,csInfo:key == path ? nil : sig)]
        }
        m.ledger.lastRules = rules; m.ledger.lastSelected = m.selected
        m.verifiedSelection = m.ledger.selection; m.firewall.profile = ManagedProfile.name
        m.firewall.installed = rules; m.firewall.systemVerified = true
        m.firewall.matches = true; m.firewall.passiveDeny = true; m.firewall.strict = true
        m.authorized = true; m.ledger.autoSync = true
        m.ledger.managedByThisInstallation=true
        m.inspectedAt=Date()
        let options = try PropertyListSerialization.data(fromPropertyList:["passiveMode":1,"passiveModeAction":1,"passiveModeRules":0,"allowLocalHost":0,"allowDNS":1],format:.xml,options:0)
        m.profiles.items=[SavedProfile(name:ManagedProfile.name,rules:rules,preferences:options)]
        guard m.rulesConfirmed else { throw FlowError.issue("Preview rules do not match") }
        m.net = "计费网络"; m.costly = true
        m.graph[m.graph.count-1] = m.speed.values.reduce(Traffic(),+)
        m.tab = .live
        try capture(Dashboard(m:m),"live")
        m.services = [.git,KnownService(kind:.shell,title:"SSH 客户端",program:Program(path:"/usr/bin/ssh",name:"ssh"),key:"com.apple.ssh")]
        m.assistant.ingest(DenialReport(entries:[
            Denial(path:KnownService.gitPath,count:2,last:""),
            Denial(path:"/usr/bin/ssh",count:1,last:""),
            Denial(path:"/tmp/example",count:3,last:"")
        ]),now:Date())
        m.announceIfNeeded()
        try capture(Dashboard(m:m),"assistant-banner",width:810,height:610)
        m.viewBlock()
        try capture(Dashboard(m:m),"blocked")
        try capture(Dashboard(m:m),"blocked-small",width:810,height:610)
        try capture(ServiceDialog(m:m,change:ServiceChange(service:.git,granting:true,baseline:m.ledger.selection)),"grant",fit:true)
        try capture(BlockToast(service:.git,open:{},close:{}),"toast",width:362,height:118)
        let caller = CallerEvidence(ownerID:"/Applications/Sample.app",chain:["示例编辑器","git","git-remote-http"],foreground:true,terminal:false)
        let call = Denial(path:KnownService.gitPath,count:2,last:"",attribution:.linked(caller))
        let related = Denial(path:"/usr/bin/ssh",count:1,last:"",attribution:.linked(caller))
        let moment = Date()
        m.assistant.trace = nil
        m.assistant.ingest(DenialReport(entries:[call,related]),now:moment)
        m.focusBlock = m.assistant.rows[KnownService.gitPath]?.id
        try capture(Dashboard(m:m),"dependencies",width:960,height:702)
        try capture(Dashboard(m:m),"dependencies-small",width:810,height:610)
        m.assistant.trace = nil
        m.tab = .setup; m.preferencesPage = .protection; m.expandedPreference="services"
        try capture(Dashboard(m:m),"services",width:955,height:610)
        m.expandedPreference="alerts"
        try capture(Dashboard(m:m),"reminders",width:955,height:610)
        m.preferencesPage = .protection; m.tab = .live; m.stopAssistant()

        m.expand(m.groups.first { $0.id == safari.ownerID }!)
        try capture(Dashboard(m:m),"inline")
        app.appearance = NSAppearance(named:.darkAqua)
        try capture(Dashboard(m:m),"live-small",width:810,height:610)
        m.tab = .library; m.sortBy(.today)
        try capture(Dashboard(m:m),"library-dark")
        m.query = "Terminal"
        m.expand(m.groups.first { $0.id == terminal.ownerID }!)
        try capture(Dashboard(m:m),"terminal",width:960,height:655)
        m.query = ""
        app.appearance = NSAppearance(named:.aqua)
        m.authorized = false; m.tab = .live
        try capture(Dashboard(m:m),"permission",width:956,height:610)
        m.authorized = true
        m.tab = .setup
        m.profiles.items = [ManagedProfile.name,"Default","Home","Work","Mobile"].map { SavedProfile(name:$0,rules:rules,preferences:options) }
        try capture(Dashboard(m:m),"settings")
        try capture(MenuCard(m:m,select:{ _ in },navigate:{ _ in }),"menu",fit:true)
        m.preferencesPage = .profiles
        try capture(Dashboard(m:m),"profiles")
        m.preferencesPage = .general
        try capture(Dashboard(m:m),"general",width:810,height:610)
        m.preferencesPage = .help
        try capture(Dashboard(m:m),"advanced")
        try capture(ChangeSheet(m:m,change:ProfileChange(source:m.profiles.items[0],target:m.profiles.items[2],selection:m.ledger.selection)),"confirm",fit:true)
        app.appearance = NSAppearance(named:.darkAqua)
        m.tab = .history
        try capture(Dashboard(m:m),"history-dark",width:976,height:655)
        try capture(Welcome(m:m),"welcome-dark",width:552,height:460,fit:true)
        m.tab = .live; m.filter = 0; m.query = ""; m.expanded = []
        m.ledger.protectedPaths = []; m.notice = ""
        let strictState=m.firewall
        var defaults = rules.filter { Policy.identifiers.contains($0.key) }
        defaults[assets.path]=[LuRule(key:assets.path,path:assets.path,name:assets.name,action:0)]
        let opts = try PropertyListSerialization.data(fromPropertyList:["passiveMode":1,"passiveModeAction":0,"passiveModeRules":0,"allowLocalHost":0,"allowDNS":1],format:.xml,options:0)
        let openPolicy = SavedProfile(name:FreePolicy.name,rules:defaults,preferences:opts)
        m.profiles.items.append(openPolicy)
        m.ledger.freeBook = FreeBook(origin:ManagedProfile.name,installed:defaults)
        m.firewall.profile = FreePolicy.name; m.firewall.passiveAllow = true; m.firewall.passiveDeny = false
        m.firewall.strict=false; m.firewall.installed = defaults; m.firewall.enabled = true; m.authorized = true
        try capture(Dashboard(m:m),"free-small",width:810,height:610)
        app.appearance = NSAppearance(named:.aqua)
        try capture(Dashboard(m:m),"free-live")
        m.cpuValues = [assets.path:96.5]
        let burst = Incident(id:assets.path,retries:240,restarts:3,cpu:97,seconds:19)
        m.incidents = [HealthRecord(peak:burst,active:true,last:Date().timeIntervalSince1970,related:true)]
        m.tab = .blocks; m.diagnosticPane = 0; m.filter = 0
        try capture(Dashboard(m:m),"health-narrow",width:810,height:610)
        app.appearance = NSAppearance(named:.darkAqua)
        try capture(Dashboard(m:m),"health-dark")
        m.incidents[0].exited = true; m.incidents[0].active = false
        m.programs[assets.path] = nil; m.live[assets.path] = nil
        try capture(Dashboard(m:m),"health-exited",width:810,height:610)
        app.appearance = NSAppearance(named:.aqua)
        m.filter = 0; m.incidents = []
        m.tab = .setup; m.preferencesPage = .protection
        try capture(Dashboard(m:m),"free-settings",width:924,height:644)
        let empty = RuleSelection(apps:[:],pins:[:],locks:[],commands:false)
        let origin = SavedProfile(name:"Default",rules:defaults,preferences:opts)
        let setup = FreeSetup(source:origin,base:origin,selection:empty,inherit:[])
        try capture(FreeSetupSheet(m:m,setup:setup),"free-start",fit:true)

        let freeState=m.firewall
        m.programs[assets.path]=assets
        m.live[assets.path]=[123]
        for (index,mode) in ["monitor","free","strict"].enumerated() {
            m.ledger.mode=index == 0 ? .monitor : .manage
            m.firewall=index == 2 ? strictState : freeState
            m.ledger.preferFree=index == 1
            m.verifiedSelection=m.ledger.selection
            m.ledger.lastSelected=m.selected
            m.query=""; m.expanded=[]; m.expandedPreference=""
            for (id,page) in SectionTab.allCases.enumerated() {
                m.tab=page; m.inspectedAt=Date(); m.filter=0
                if page == .setup {
                    for (n,item) in PreferencesPage.allCases.enumerated() {
                        m.preferencesPage=item
                        try capture(Dashboard(m:m),"mode-\(mode)-settings-\(n)",width:880,height:620)
                    }
                } else {
                    try capture(Dashboard(m:m),"mode-\(mode)-\(id)")
                    try capture(Dashboard(m:m),"compact-\(mode)-\(id)",width:810,height:610)
                }
            }
            try capture(MenuCard(m:m,select:{ _ in },navigate:{ _ in }),"mode-\(mode)-menu",fit:true)
        }
    }
}
