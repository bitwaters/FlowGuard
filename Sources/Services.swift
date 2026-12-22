import Foundation

enum ActivityKind:String, CaseIterable {
    case git = "Git 仓库传输", shell = "SSH 远程连接", web = "网页浏览", shop = "App Store"
    case base = "网络与安全", alerts = "消息推送", developer = "开发与下载工具"
    case cloud = "iCloud 同步", update = "系统更新", wallpaper = "动态墙纸", metrics = "分析与诊断"
    var hint:String {
        switch self {
        case .git: return "GitHub 等仓库通过 HTTPS 推送、拉取或克隆时会调用此组件。其他应用也可调用。"
        case .shell: return "供远程登录、SCP 及通过 SSH 访问 Git 仓库使用。其他工具也能调用 SSH。"
        case .web: return "Safari 需要网页网络服务。其他使用 WebKit 的应用也能共享该权限。"
        case .shop: return "商店浏览、账户与下载使用不同组件。下载和自动更新可能消耗大量流量。"
        case .base: return "检查域名解析、网络配置、证书信任、自动校时与应用安全检查。"
        case .alerts: return "Apple 推送服务用于接收通知。应用可能还需要自己的消息连接。"
        case .developer: return "多个应用或脚本可调用同一下载工具。仅按实际需要逐项选择。"
        case .cloud: return "多项云端服务共用数据通道。使用热点时建议暂停大文件同步。"
        case .update: return "系统更新可能包含大型下载。建议在非计费网络及时更新。"
        case .wallpaper: return "下载航拍屏保等资源。使用热点时建议保持关闭。"
        case .metrics: return "分析和诊断数据。使用热点时建议保持关闭。"
        }
    }
    var priority:Int {
        switch self {
        case .git,.shell: return 3
        case .web,.shop: return 2
        case .developer,.base,.alerts: return 1
        default: return 0
        }
    }
}

// Fixed Apple identities and individually reviewed third-party executables.
// Never derive a grant target solely from a process name, parent or log.
struct KnownService:Identifiable,Equatable {
    let kind:ActivityKind
    let title:String
    let program:Program
    let key:String
    var origin:ToolOrigin? = nil
    var id:String { program.path }
    var builtin:Bool { Policy.identifiers.contains(key) }
    static let gitPath = "/Library/Developer/CommandLineTools/usr/libexec/git-core/git-remote-http"
    static let gitID = "com.apple.git-remote-http"
    static let git = KnownService(kind:.git,title:"Git 仓库传输",program:Program(path:gitPath,name:"git-remote-http"),key:gitID)
    func matches(_ identity:Identity?) -> Bool {
        identity?.signatureSigner == 1 && identity?.signatureStatus == 0 && identity?.key == key
    }
    func verify() -> Bool {
        if let origin {
            return ExternalTools.inspect(origin.entry) == self
        }
        guard Program.resolve(URL(fileURLWithPath:id))?.path == id else { return false }
        return matches(try? Identity.read(id))
    }
    func recognizes(_ path:String) -> Bool {
        if path == id { return true }
        if let origin { return path == origin.entry }
        if path.hasSuffix(".app") || path.hasSuffix(".xpc") { return id.hasPrefix(path + "/Contents/MacOS/") }
        return false
    }
    static func scan() -> [KnownService] {
        var list = [KnownService]()
        func add(_ kind:ActivityKind,_ title:String,_ path:String,_ key:String) {
            guard let p = Program.resolve(URL(fileURLWithPath:path)),!list.contains(where:{$0.id == p.path}) else { return }
            let service = KnownService(kind:kind,title:title,program:p,key:key)
            if service.verify() { list.append(service) }
        }
        for path in [gitPath,"/Applications/Xcode.app/Contents/Developer/usr/libexec/git-core/git-remote-http",
                     "/usr/libexec/git-core/git-remote-http"] { add(.git,git.title,path,gitID) }
        add(.shell,"SSH 客户端","/usr/bin/ssh","com.apple.ssh")
        add(.web,"Safari","/Applications/Safari.app",NetworkComponents.safari)
        if let p = NetworkComponents.webKit() { add(.web,"网页网络服务 · WebKit",p.path,NetworkComponents.web) }
        add(.developer,"Python · 脚本共用","/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/Current/Resources/Python.app/Contents/MacOS/Python","com.apple.python3")
        add(.developer,"curl 命令行下载","/usr/bin/curl","com.apple.curl")
        add(.developer,"系统后台传输 · 多个应用共用","/usr/libexec/nsurlsessiond","com.apple.nsurlsessiond")
        add(.shop,"App Store","/System/Applications/App Store.app","com.apple.AppStore")
        let privateRoot = "/System/Library/PrivateFrameworks/"
        add(.shop,"商店后台服务",privateRoot+"AppStoreDaemon.framework/Support/appstoreagent","com.apple.appstoreagent")
        add(.wallpaper,"屏保与墙纸下载",StopTarget.assets,"com.apple.idleassetsd")
        add(.cloud,"云端数据服务",privateRoot+"CloudKitDaemon.framework/Support/cloudd","com.apple.cloudd")
        add(.update,"系统更新服务","/System/Library/CoreServices/Software Update.app/Contents/Resources/softwareupdated","com.apple.softwareupdated")
        add(.metrics,"系统分析服务","/System/Library/PrivateFrameworks/CoreAnalytics.framework/Support/analyticsd","com.apple.analyticsd")
        for p in SystemServices.basics {
            add(.base,p.displayName,p.path,"com.apple."+p.name)
        }
        for path in Policy.system.keys.sorted() {
            guard let key = Policy.system[path] else { continue }
            let p = Program(path:path,name:URL(fileURLWithPath:path).lastPathComponent)
            add(p.name == "apsd" ? .alerts : .base,p.displayName,path,key)
        }
        return list + ExternalTools.scan()
    }
    // Suggestions outside the built-in catalog are descriptive only.
    static func possibleKind(_ path:String) -> ActivityKind? {
        switch (path as NSString).lastPathComponent {
        case "git-remote-http","git-remote-https","git-lfs","gh": return .git
        case "ssh","scp","sftp": return .shell
        case "com.apple.WebKit.Networking","com.apple.WebKit.Networking.xpc","Safari": return .web
        case "App Store","appstoreagent","appstored","storeaccountd": return .shop
        case "python","python3","Python","node","npm","brew","pnpm","yarn","bun","deno","go","uv","curl","wget","nsurlsessiond": return .developer
        case "cloudd","bird","cloudphotod": return .cloud
        case "identityservicesd","apsd": return .alerts
        case "idleassetsd": return .wallpaper
        case "softwareupdated","mobileassetd": return .update
        case "analyticsd","SubmitDiagInfo": return .metrics
        default: return nil
        }
    }
}

struct ServiceChange:Identifiable {
    let id = UUID()
    let service:KnownService
    let granting:Bool
    let baseline:RuleSelection
    var recheck = false
    var source:CallerEvidence? = nil
}

@MainActor extension Model {
    var smartProtection:Bool { managing && ledger.smartProtection != false }
    var alertsOn:Bool { smartProtection && ledger.assistantAlerts != false }
    var serviceIssue:String? {
        if !managing || offline { return "请先开启专用配置。其他配置下仅可查看。" }
        if !canEdit || blocksQuit || activeOperation != nil { return "请等待当前操作完成。" }
        if !rulesConfirmed || dirty || ledger.pendingImport != nil { return "请先在应用管理核对当前更改与防火墙规则。" }
        if automatic && !authorized { return "请先在设置中核对辅助功能权限。" }
        return nil
    }
    func serviceOn(_ service:KnownService) -> Bool {
        (service.builtin && firewall.systemVerified) || ledger.pinnedIdentities?.values.contains(service.key) == true
    }
    func requestService(_ service:KnownService, recheck:Bool = false, row:BlockEntry? = nil) {
        if let issue = serviceIssue { error = issue; return }
        guard services.contains(service), !service.builtin, !locked.contains(service.id),
              !serviceOn(service) || ledger.pinnedIdentities?[service.id] == service.key else { return }
        serviceChange = ServiceChange(service:service,granting:!serviceOn(service),baseline:ledger.selection,recheck:recheck && !serviceOn(service),source:row?.attribution?.caller)
    }
    func applyService(_ change:ServiceChange) {
        guard serviceChange?.id == change.id else { return }
        serviceChange = nil
        let service = change.service, p = service.program
        guard change.baseline == ledger.selection, serviceIssue == nil, !service.builtin,
              services.contains(service), !locked.contains(p.id), serviceOn(service) != change.granting,
              (!change.granting || service.verify()), change.granting ? ledger.allowed[p.id] == nil : ledger.pinnedIdentities?[p.id] == service.key
        else { error = "组件签名、规则或当前配置有变化，未修改白名单。请重新检测。"; return }
        programs[p.id] = p
        // Use the normal identity guard, focus-aware queue and full rule readback.
        var draft = ledger
        if change.granting {
            draft.allowed[p.id] = p
            if draft.pinnedIdentities == nil { draft.pinnedIdentities = [:] }
            draft.pinnedIdentities?[p.id] = service.key
        } else { draft.removeSelection(p.id) }
        guard draft.selection.locks == locked, draft.includeTerminalCommands == ledger.includeTerminalCommands else {
            error = "锁定项或终端权限有变化，已停止。"; return
        }
        if change.granting && assistant.highlight == service.id { assistant.highlight = nil; assistantPopup?(nil) }
        if change.granting && service.byPath { pendingFiles[p.id] = service }
        else { pendingFiles.removeValue(forKey:p.id) }
        if change.recheck && autoApply && service.kind != .web {
            retest = Retest(service:service,expected:draft.selection,expires:Date().addingTimeInterval(90))
        } else { retest = nil }
        applyWithComponents(draft)
    }
    func scanServices() {
        guard startServices, managing, !scanningServices else { return }
        scanningServices = true
        let installed = Array(assistant.rows.keys.filter { ExternalTools.candidate($0) }.prefix(32))
        Task {
            let (result,found) = await Task.detached(priority:.utility) {
                var items = KnownService.scan()
                var seen = Set(items.map(\.id))
                for path in installed where !seen.contains(path) {
                    if let item = ExternalTools.inspect(path), seen.insert(item.id).inserted { items.append(item) }
                }
                return (items,ExternalTools.launchers())
            }.value
            scanningServices = false
            guard managing else { return }
            services = result
            launchers = found
            nextToolScan = Date().addingTimeInterval(90)
            for item in result { programs[item.id] = item.program }
            announceIfNeeded()
        }
    }
}
