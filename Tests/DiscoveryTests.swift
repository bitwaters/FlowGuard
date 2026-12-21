import Foundation

extension Regression {
    static func checkDiscovery(_ root:URL) throws {
        let fm = FileManager.default
        let location = root.appendingPathComponent("Scan")
        let app = location.appendingPathComponent("Company/Tools/Product.app")
        let bin = app.appendingPathComponent("Contents/MacOS/Product")
        try fm.createDirectory(at:bin.deletingLastPathComponent(),withIntermediateDirectories:true)
        let plist = ["CFBundleExecutable":"Product","CFBundleName":"Product","CFBundlePackageType":"APPL","CFBundleIdentifier":"org.example.product"]
        try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0)
            .write(to:app.appendingPathComponent("Contents/Info.plist"))
        try Data().write(to:bin)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:bin.path)
        let all = Program.scanApplications(under:[location.path])
        check(all.count == 1 && all.first?.id == bin.path,"discover nested app before first connection")
        let model = Model(base:root.appendingPathComponent("NewApps"))
        model.startServices = false; model.wizard = false; model.ledger.mode = .manage
        model.reconcileCatalog([:])
        model.reconcileCatalog([app.path:all[0]])
        model.programs[bin.path] = all[0]; model.roots[app.path] = all[0]
        model.tab = .library; model.filter = 3
        check(model.visible().first?.id == app.path && model.selected.isEmpty,"recent discovery does not grant access")
        model.tab = .live; model.filter = 0; model.query = "Product"
        check(model.visible().count == 1,"search includes inactive installed app")
        model.query = ""
        check(model.visible().isEmpty,"inactive apps stay out of ordinary live list")
        model.reconcileCatalog([:])
        check(model.programs[bin.path] == nil && model.recentOwners.isEmpty,"prune removed discovery")
        model.reconcileCatalog([app.path:all[0]])
        model.programs[bin.path] = all[0]; model.ledger.allowed[bin.path] = all[0]
        model.reconcileCatalog([:])
        check(model.programs[bin.path] != nil && model.selected == [bin.path],"uninstall does not erase explicit choices")

        let basics = SystemServices.basics
        let expected = Dictionary(uniqueKeysWithValues:basics.map { ($0,"com.apple." + $0.name) })
        var draft = ProtectionDraft(Ledger().selection)
        draft.preselectServices(expected)
        check(draft.choices.allowed.count == 3 && !draft.hasNonSystemChoice,"new setup preselects verified essentials only")
        var empty = Ledger()
        rejects("system services alone cannot start protection") { try draft.apply(to:&empty) }
        draft.remove(basics[0].id)
        check(!draft.selected(basics[0].id),"service selection is individually revocable")
        for p in basics {
            let id = Identity(signatureIdentifier:"com.apple." + p.name,signatureSigner:1,signatureAuthorities:[])
            check(SystemServices.verify(p,read:{_ in id}) == id.key,"exact Apple service identity")
            check(SystemServices.verify(Program(path:"/tmp/" + p.name,name:p.name),read:{_ in id}) == nil,"same name elsewhere cannot match")
            check(SystemServices.verify(p,read:{_ in Fixture.identity(p.id)}) == nil,"wrong signature rejected")
        }
        check(Policy.system.keys.allSatisfy {
            let p = Program(path:$0,name:URL(fileURLWithPath:$0).lastPathComponent)
            return p.displayName != p.name && p.detail.count > 5
        },"explain all built-in services")
    }
}
