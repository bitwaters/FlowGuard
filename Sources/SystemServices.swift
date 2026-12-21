import Foundation

// Optional, individually revocable grants. Do not add these to LuLu's ten
// built-ins or assume an arbitrary executable named "timed" is a system tool.
enum SystemServices {
    static let basics = ["configd","timed","syspolicyd"].map { Program(path:"/usr/libexec/" + $0,name:$0) }
    static var catalog:[Program] {
        let builtins = Policy.system.keys.map { Program(path:$0,name:URL(fileURLWithPath:$0).lastPathComponent) }
        return (builtins + basics).filter { FileManager.default.isExecutableFile(atPath:$0.path) }
    }
    static func verify(_ app:Program,read:(String)throws->Identity? = Identity.read) -> String? {
        guard basics.contains(app), let id = try? read(app.path), id.signatureSigner == 1, id.signatureStatus == 0,
              id.key == "com.apple." + app.name else { return nil }
        return id.key
    }
    static func verified() -> [Program:String] {
        var result = [Program:String]()
        for app in basics where URL(fileURLWithPath:app.path).resolvingSymlinksInPath().path == app.path {
            result[app] = verify(app)
        }
        return result
    }
    static func apply(_ confirmed:[Program:String],to draft:inout Ledger) {
        for (program,key) in confirmed where basics.contains(program) && key == "com.apple." + program.name && draft.allowed[program.id] == nil {
            if draft.pinnedIdentities == nil { draft.pinnedIdentities = [:] }
            draft.pinnedIdentities?[program.id] = key
            draft.allowed[program.id] = program
        }
    }
}

@MainActor extension Model {
    var missingBasics:[Program] { SystemServices.basics.filter { ledger.allowed[$0.id] == nil } }
    func includeBasicServices() {
        guard canEdit, !blocksQuit, !readOnlyProfile, !missingBasics.isEmpty else { return }
        let selection = ledger.selection, missing = missingBasics
        preparing = true
        Task {
            let verified = await Task.detached(priority:.userInitiated) { SystemServices.verified() }.value
            preparing = false
            guard canEdit, !blocksQuit, !readOnlyProfile, ledger.selection == selection else { error = "选择已变化，请重新核对。"; return }
            guard missing.allSatisfy({ verified[$0] != nil }) else { error = "系统服务缺失或 Apple 签名未通过验证，未更改白名单。"; return }
            var draft = ledger
            SystemServices.apply(verified,to:&draft)
            let prior = ledger
            ledger = draft
            guard save() else { ledger = prior; return }
            selectionChanged()
            if !autoApply || offline { notice = "已添加到专用白名单草稿，确认应用后生效。" }
        }
    }
}
