import Foundation

extension Regression {
    static func installationChecks(_ root:URL) async throws {
        for raw in ["http://github.com/path","https://github.com.evil.invalid/path",
                    "https://github.com:8888/", "file:///tmp/untrusted"] {
            check(!LuLuRelease.permitted(URL(string:raw)),"disallow untrusted download route")
        }
        var injected = URLComponents(url:LuLuRelease.url,resolvingAgainstBaseURL:false)!
        injected.user="unexpected"
        check(!LuLuRelease.permitted(injected.url),"reject URL credentials")
        check(LuLuRelease.permitted(LuLuRelease.url),"official download URL")
        check(LuLuRelease.permitted(URL(string:"https://release-assets.githubusercontent.com/asset")),"official redirect")
        typealias Release = LuLuRelease.Release
        let asset = Release.Asset(browser_download_url:LuLuRelease.url.absoluteString,digest:"sha256:"+LuLuRelease.checksum,size:LuLuRelease.size)
        let tag = "v"+LuLuRelease.version
        check(try Release(tag_name:tag,draft:false,prerelease:false,assets:[asset]).matches(),"match official latest stable")
        check(try !Release(tag_name:"v99",draft:false,prerelease:false,assets:[asset]).matches(),"never auto-install unknown release")
        rejects("reject preview") { _ = try Release(tag_name:tag,draft:false,prerelease:true,assets:[asset]).matches() }
        rejects("reject draft release") { _ = try Release(tag_name:tag,draft:true,prerelease:false,assets:[asset]).matches() }
        let other = Release.Asset(browser_download_url:"https://github.com/other/LuLu.dmg",digest:asset.digest,size:asset.size)
        rejects("reject unexpected download path") { _ = try Release(tag_name:tag,draft:false,prerelease:false,assets:[other]).matches() }
        let short = Release.Asset(browser_download_url:asset.browser_download_url,digest:asset.digest,size:asset.size-1)
        rejects("reject unexpected asset size") { _ = try Release(tag_name:tag,draft:false,prerelease:false,assets:[short]).matches() }
        rejects("reject duplicate download") { _ = try Release(tag_name:tag,draft:false,prerelease:false,assets:[asset,asset]).matches() }
        let bad = Release.Asset(browser_download_url:asset.browser_download_url,digest:"sha256:0",size:asset.size)
        rejects("mismatched release digest") { _ = try Release(tag_name:tag,draft:false,prerelease:false,assets:[bad]).matches() }
        rejects("reject short response") { try LuLuRelease.verify(Data([0])) }
        rejects("reject tampered full-length image") { try LuLuRelease.verify(Data(count:LuLuRelease.size)) }
        let privateRoot = root.appendingPathComponent("Installer")
        let target = privateRoot.appendingPathComponent("Existing.app")
        let staged = privateRoot.appendingPathComponent("Staged.app")
        let fm = FileManager.default
        try fm.createDirectory(at:privateRoot,withIntermediateDirectories:true)
        try fm.createDirectory(at:staged,withIntermediateDirectories:false)
        try fm.createDirectory(at:target,withIntermediateDirectories:false)
        rejects("reject unsigned program") { try LuLuInstaller.validate(staged,assess:false) }
        rejects("never replace preexisting folder") { try LuLuInstaller.publish(staged,to:target) }
        let link = privateRoot.appendingPathComponent("Alias")
        try fm.createSymbolicLink(at:link,withDestinationURL:privateRoot.appendingPathComponent("NotPresent"))
        check(!LuLuInstaller.absent(link),"dangling alias is occupied")
        rejects("never replace symbolic link") { try LuLuInstaller.publish(staged,to:link) }
        let install = privateRoot.appendingPathComponent("New.app")
        try LuLuInstaller.publish(staged,to:install)
        check(LuLuInstaller.absent(staged) && !LuLuInstaller.absent(install),"exclusive install publishes once")
        let path = "/Library/SystemExtensions/EXAMPLE/com.objective-see.lulu.extension.systemextension/Contents/MacOS/com.objective-see.lulu.extension"
        check(LuLuReadiness.providerActive("  "+path+"\n"),"detect live filter")
        check(!LuLuReadiness.providerActive("/tmp"+path),"ignore inactive app copies")
        var f = Firewall()
        func derive(_ present:Bool=true,_ valid:Bool=true,_ running:Bool=true,_ live:Bool=true,_ prefs:Bool=true,_ disabled:Bool=false) -> LuLuReadiness {
            LuLuReadiness.derive(present:present,valid:valid,running:running,state:f,provider:live,preferences:prefs,disabled:disabled)
        }
        check(derive(false) == .absent,"new install")
        f.pendingRemoval=true
        check(derive(false) == .pendingRemoval,"waiting to uninstall")
        f.pendingRemoval=false; f.enabled=true
        check(derive(false) == .occupied,"leftover system extension")
        f.version="99.0.0"
        check(derive() == .incompatible,"incompatible update")
        f.version=LuLuRelease.version
        check(derive(true,false) == .incompatible,"wrong signature")
        check(derive(true,true,false) == .stopped,"installed app not running")
        f.extensionUnknown=true
        check(derive() == .unknown,"missing extension evidence")
        f.extensionUnknown=false; f.enabled=false
        check(derive() == .extensionNeeded,"network extension permission")
        f.enabled=true
        check(derive() == .initializing,"empty profile")
        f.profile="Default"
        check(derive(true,true,true,false) == .initializing,"filter not started")
        check(derive(true,true,true,true,false) == .initializing,"unreadable initialization")
        check(derive(true,true,true,true,true,true) == .disabled,"disabled firewall")
        check(derive() == .available,"ready for review")
        let m = Model(base:privateRoot.appendingPathComponent("NoChanges"))
        m.startServices=false
        m.prerequisites=derive()
        check(!m.readyForSetup,"system permission is independent")
        m.authorized=true
        check(m.readyForSetup && m.ledger.mode == nil && !m.started && m.freeSetup == nil,"detection never commits a mode")
        m.authorized=false
        check(!m.readyForSetup,"revocation closes setup gate")
        m.authorized=true
        m.installPhase = .verifying
        check(!m.readyForSetup,"pending validation blocks continuation")
        m.installPhase=nil
        m.chooseMode(.monitor)
        check(!m.needsLuLuGuide && !m.managing,"no dependency in monitoring")
    }
}
