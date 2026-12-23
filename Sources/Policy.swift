import Foundation
import Security

struct Identity: Codable, Equatable {
    let signatureIdentifier: String
    let signatureSigner: Int
    let signatureAuthorities: [String]
    var signatureStatus: Int = 0
    var key: String? {
        switch signatureSigner {
        case 1,2: return signatureIdentifier
        case 3: return signatureAuthorities.first.map { signatureIdentifier + ":" + $0 }
        default: return nil
        }
    }
    static func decode(_ raw:Any) throws -> Identity {
        guard let item = raw as? [String:Any], let id = item["signatureIdentifier"] as? String,
              let signer = item["signatureSigner"] as? Int, let status = item["signatureStatus"] as? Int,
              let names = item["signatureAuthorities"] as? [String], !id.isEmpty, status == 0 else {
            throw FlowError.issue("无法核对规则签名。")
        }
        let result = Identity(signatureIdentifier:id,signatureSigner:signer,signatureAuthorities:names,signatureStatus:status)
        guard result.key != nil else { throw FlowError.issue("无法核对签名类型。") }
        return result
    }
    static func read(_ path:String) throws -> Identity? {
        var publisher: String?
        return try read(path, publisher: &publisher)
    }
    static func read(_ path:String, publisher:inout String?) throws -> Identity? {
        publisher = nil
        let url = URL(fileURLWithPath:path)
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        if status == errSecCSUnsigned { return nil }
        guard status == errSecSuccess, let code else {
            throw FlowError.issue("无法读取程序签名，请重新选择可执行文件。\n" + path)
        }
        let flags = SecCSFlags(rawValue:kSecCSDoNotValidateResources | (1 << 29)) // kSecCSNoNetworkAccess
        let validity = SecStaticCodeCheckValidity(code,flags,nil)
        if validity == errSecCSUnsigned { return nil }
        guard validity == errSecSuccess else { throw FlowError.issue("签名无法验证（\(validity)），未生成规则。\n" + path) }
        var data:CFDictionary?
        guard SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&data) == 0,
              let info = data as? [String:Any],
              let id = info[kSecCodeInfoIdentifier as String] as? String, !id.isEmpty else {
            throw FlowError.issue("无法获取签名标识。\n" + path)
        }
        let certs = (info[kSecCodeInfoCertificates as String] as? [SecCertificate]) ?? []
        let names:[String] = certs.compactMap {
            var common:CFString?
            guard SecCertificateCopyCommonName($0,&common) == 0 else { return nil }
            return common as String?
        }
        func satisfies(_ text:String) -> Bool {
            var req:SecRequirement?
            return SecRequirementCreateWithString(text as CFString,[],&req) == 0 && req != nil &&
                SecStaticCodeCheckValidity(code,flags,req) == 0
        }
        let signer:Int
        if satisfies("anchor apple") { signer = 1 }
        else if satisfies("anchor apple generic") {
            guard let first = names.first else { throw FlowError.issue("缺少开发者证书。\n" + path) }
            signer = ["Apple Mac OS Application Signing","Apple iPhone OS Application Signing"].contains(first) ? 2 : 3
        } else { return nil }
        if signer == 1 { publisher = "apple" }
        else if let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
            publisher = "team/" + team
        }
        return Identity(signatureIdentifier:id,signatureSigner:signer,signatureAuthorities:names)
    }
}

// LuLu 4.6 uses the resolved SecCodeCopyPath when there is no publisher
// identity. For a bundled main executable this is usually the bundle itself.
// Never replace a helper with its outer app just because it lives inside it.
enum LuLuPath {
    static func fallback(_ path:String) -> String {
        guard path.contains("/Contents/") else { return path }
        var code:SecStaticCode?
        var location:CFURL?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath:path) as CFURL,[],&code) == errSecSuccess,
              let code, SecCodeCopyPath(code,[],&location) == errSecSuccess,
              let location else { return path }
        let candidate = (location as URL).resolvingSymlinksInPath().path
        guard candidate != path, path.hasPrefix(candidate + "/Contents/"),
              executable(candidate) == path else { return path }
        return candidate
    }
    static func executable(_ path:String) -> String {
        let url = URL(fileURLWithPath:path)
        guard ["app","xpc","appex"].contains(url.pathExtension.lowercased()),
              let file = Bundle(url:url)?.executableURL?.resolvingSymlinksInPath().path,
              file.hasPrefix(path + "/Contents/") else { return path }
        return file
    }
    static func matches(_ rule:LuRule, executable path:String) -> Bool {
        if rule.path == path { return true }
        return rule.csInfo == nil && rule.key == rule.path &&
            path.hasPrefix(rule.path + "/Contents/") && executable(rule.path) == path
    }
}

// Matches the native JSON exchange format of LuLu 4.6.0. No writes to its own files.
struct LuRule: Codable, Equatable {
    let key: String
    var uuid = UUID().uuidString
    let path: String
    let name: String
    var endpointAddr = "*"
    var endpointPort = "*"
    var isEndpointAddrRegex = 0
    var type = 3
    var isDisabled = 0
    var scope = 0
    let action: Int
    var csInfo: Identity?
    var creation: String?
    var expiration: String?
    var endpointHost: String?
}

enum Policy {
    typealias SetOfRules = [String:[LuRule]]
    // Validate the LuLu 4.6.0 built-ins against the local macOS installation.
    static let system: [String:String] = [
        "/usr/sbin/mDNSResponder":"com.apple.mDNSResponder",
        "/sbin/mount_nfs":"com.apple.mount_nfs",
        "/usr/sbin/ocspd":"com.apple.ocspd",
        "/usr/sbin/automount":"com.apple.automount",
        "/usr/libexec/mount_url":"com.apple.mount_url",
        "/usr/bin/sntp":"com.apple.sntp",
        "/System/Library/PrivateFrameworks/HelpData.framework/Versions/A/Resources/helpd":"com.apple.helpd",
        "/usr/libexec/trustd":"com.apple.trustd",
        "/System/Library/PrivateFrameworks/AssistantServices.framework/Versions/A/Support/assistantd":"com.apple.assistantd",
        "/System/Library/PrivateFrameworks/ApplePushService.framework/apsd":"com.apple.apsd"
    ]
    static let systemPaths = Set(system.keys.map { URL(fileURLWithPath:$0).resolvingSymlinksInPath().path }).union(system.keys)
    static let identifiers = Set(system.values)
    static func isDefault(_ p:Program) -> Bool { systemPaths.contains(p.path) }
    static func hasSystemRules(_ saved:SetOfRules) -> Bool {
        system.allSatisfy { path,key in
            guard let list = saved[key], list.count == 1, let r = list.first else { return false }
            return r.key == key && r.path == path && r.type == 0 && r.scope == 0 && r.action == 1 && r.isDisabled == 0 &&
                r.endpointAddr == "*" && r.endpointPort == "*" && r.isEndpointAddrRegex == 0 && r.expiration == nil &&
                r.endpointHost == nil && r.csInfo?.signatureSigner == 1 && r.csInfo?.key == key && r.csInfo?.signatureStatus == 0
        }
    }
    static func generate(_ apps:[Program], pins:[String:String] = [:]) throws -> SetOfRules {
        let format = DateFormatter()
        format.locale = Locale(identifier:"en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        let now = format.string(from:Date())
        // LuLu performs a full import when the file includes its type-0 built-in rules.
        // Explicitly carry over only these defaults, never any automatic app exceptions.
        let deny = LuRule(key:"*",path:"*",name:"默认拒绝未勾选的应用",action:0,creation:now)
        var rules = ["*":[deny]]
        for (path,key) in system {
            guard let info = try VerifiedExecutables.shared.read(path), info.signatureSigner == 1, info.key == key else {
                throw FlowError.issue("无法核实系统例外，未生成新规则。\n" + path)
            }
            let name = URL(fileURLWithPath:path).lastPathComponent
            rules[key] = [LuRule(key:key,path:path,name:name,type:0,action:1,csInfo:info,creation:now)]
        }
        for p in apps.sorted(by:{$0.path < $1.path}) {
            guard p.identifiable, let live = Program.resolve(URL(fileURLWithPath:p.path)), live.path == p.path,
                  !p.path.contains("*"), !p.path.contains("\""), !p.path.contains("\n") else {
                throw FlowError.issue("路径缺失或程序已移动，请关闭该项开关并重新添加。\n" + p.path)
            }
            let info = try VerifiedExecutables.shared.read(p.path)
            let key = info?.key ?? LuLuPath.fallback(p.path)
            guard key != "*", !key.isEmpty, !key.contains("*"), !key.contains("\"") else {
                throw FlowError.issue("不能使用通配符身份。")
            }
            if let pinned = pins[p.id], pinned != key {
                throw FlowError.issue("程序签名已变化。请重新检查该应用及组件。\n" + p.name)
            }
            if rules[key] != nil { continue }
            rules[key] = [LuRule(key:key,path:info == nil ? key : p.path,name:p.name,action:1,csInfo:info,creation:now)]
        }
        return rules
    }
    static func encode(_ rules:SetOfRules) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(rules)
    }
    static func matchesExport(_ data:Data, plan:SetOfRules) throws -> Bool {
        guard data.count < 8_000_000 else { throw FlowError.issue("规则文件过大。") }
        let imported = try JSONDecoder().decode(SetOfRules.self,from:data)
        try TerminalScope.check(imported)
        return compare(imported,plan) && imported == plan
    }
    static func compare(_ imported:SetOfRules, _ planned:SetOfRules, sameRevision:Bool = true) -> Bool {
        guard Set(imported.keys) == Set(planned.keys) else { return false }
        for (key,items) in imported {
            guard items.count == 1, let a = items.first, planned[key]?.count == 1, let b = planned[key]?.first,
                  a.key == key, b.key == key, a.csInfo == b.csInfo, a.path == b.path, (!sameRevision || a.uuid == b.uuid), a.action == b.action,
                  a.type == b.type, a.scope == b.scope, a.isDisabled == 0, b.isDisabled == 0,
                  a.endpointAddr == "*", b.endpointAddr == "*", a.endpointPort == b.endpointPort, a.isEndpointAddrRegex == 0, b.isEndpointAddrRegex == 0,
                  a.expiration == nil, b.expiration == nil, a.endpointHost == nil, b.endpointHost == nil else { return false }
        }
        return true
    }
}

// Read only the documented exchange fields from a local, secure keyed archive. A mismatch
// prevents a positive report. This is not evidence that traffic is being filtered.
final class DiskRule: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let rule: LuRule
    func encode(with coder:NSCoder) {}
    required init?(coder c:NSCoder) {
        func str(_ key:String) -> String? { c.decodeObject(of:NSString.self,forKey:key) as String? }
        func num(_ key:String) -> Int? { c.decodeObject(of:NSNumber.self,forKey:key)?.intValue }
        guard let key = str("key"), let uuid = str("uuid"), let path = str("path"), let name = str("name"),
              let addr = str("endpointAddr"), let port = str("endpointPort"),
              let type = num("type"), let action = num("action"),
              c.decodeObject(of:NSDate.self,forKey:"expiration") == nil,
              str("endpointHost") == nil, num("pid") == nil else { return nil }
        let classes:[AnyClass] = [NSDictionary.self,NSArray.self,NSString.self,NSNumber.self]
        let raw = c.decodeObject(of:classes,forKey:"csInfo")
        let signature:Identity?
        do { signature = try raw.map(Identity.decode) } catch { return nil }
        guard signature?.key == key || (signature == nil && path == key) else { return nil }
        let date = c.decodeObject(of:NSDate.self,forKey:"creation") as Date?
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        rule = LuRule(key:key,uuid:uuid,path:path,name:name,endpointAddr:addr,endpointPort:port,
                      isEndpointAddrRegex:num("isEndpointAddrRegex") ?? -1,type:type,
                      isDisabled:num("isDisabled") ?? 0,scope:num("scope") ?? 0,action:action,csInfo:signature,
                      creation:date.map(formatter.string))
    }
    static func read(_ data:Data) throws -> Policy.SetOfRules {
        guard data.count < 8_000_000 else { throw FlowError.issue("规则文件过大") }
        let decoder = try NSKeyedUnarchiver(forReadingFrom:data)
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        decoder.setClass(DiskRule.self,forClassName:"Rule")
        defer { decoder.finishDecoding() }
        let classes:[AnyClass] = [NSDictionary.self,NSArray.self,NSString.self,NSNumber.self,
                                  NSSet.self,NSDate.self,DiskRule.self]
        guard let db = decoder.decodeObject(of:classes,forKey:NSKeyedArchiveRootObjectKey) as? [String:[String:Any]],
              decoder.error == nil else { throw FlowError.issue("无法核对本机规则") }
        return try db.mapValues {
            guard let list = $0["rules"] as? [DiskRule] else { throw FlowError.issue("规则格式不兼容") }
            let info = try $0["signingInfo"].map(Identity.decode)
            guard list.allSatisfy({ $0.rule.csInfo == info }) else {
                throw FlowError.issue("归档中的签名记录不一致，未确认规则。")
            }
            return list.map(\.rule)
        }
    }
}

struct Firewall {
    var importTiming:ImportTiming?
    var version = ""
    var profile = ""
    var enabled = false
    var matches = false
    var stockOnly = false
    var strict = false
    var systemVerified = false
    var installed:Policy.SetOfRules?
    var passiveDeny = false
    var passiveAllow = false
    var pendingRemoval = false
    var extensionUnknown = false

    // A successful uninstall can leave an active filter behind. A new
    // activation can also coexist with an old record awaiting a reboot.
    mutating func detectExtension(_ listing:String?) {
        extensionUnknown = listing?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty != false
        let rows = (listing ?? "").split(separator:"\n").filter { row in
            let columns = row.split(whereSeparator:\.isWhitespace)
            guard let team = columns.firstIndex(of:"VBG97UB4TA") else { return false }
            return columns.dropFirst(team + 1).first == "com.objective-see.lulu.extension"
        }
        enabled = rows.contains { $0.contains("[activated enabled]") }
        pendingRemoval = !enabled && rows.contains { $0.contains("waiting to uninstall on reboot") }
    }

    var setupIssue:String? {
        if version.isEmpty && enabled { return "LuLu 已移除，网络扩展仍在运行。请先在系统设置中核对 LuLu 网络扩展。" }
        if pendingRemoval { return "LuLu 旧扩展已停止，等待重启清理。若无法重新启用，请保存工作后重启 Mac。" }
        if extensionUnknown { return "无法读取网络扩展状态。请在系统设置中核对 LuLu，再重新检查。" }
        if version.isEmpty { return "当前仅保存草稿。请安装 LuLu 4.6.0 并完成首次设置。" }
        if version != LuLuRelease.version { return "当前版本未经验证。联网管理需要 LuLu 4.6.0。" }
        if !enabled { return "请完成 LuLu 向导，启用网络扩展并允许过滤网络内容。" }
        if let first = warnings.first { return first }
        if profile != ManagedProfile.name { return "点「开启保护」，根据本机建议勾选应用。确认前不会切换配置。" }
        if !systemVerified || installed == nil { return "请核对规则归档和 10 项系统例外。" }
        return nil
    }
    static let loopbackWarning = "专用配置允许 localhost，本机代理可能转发其他程序的流量。"
    var mayNormalizeLoopback:Bool {
        guard warnings == [Self.loopbackWarning] else { return false }
        var candidate = self
        candidate.warnings = []
        return candidate.canStageFirstImport
    }
    var canStageFirstImport:Bool {
        guard setupIssue == nil, passiveAllow, !passiveDeny, let saved = installed else { return false }
        return saved.count == Policy.system.count && Policy.hasSystemRules(saved)
    }
    var validationIssue:String? {
        if let issue = setupIssue { return issue }
        if canStageFirstImport { return "请核对必需应用，再继续配置或手动导入。导入即限制新连接。" }
        if !passiveDeny { return "核实导入的规则和必需应用后，将 LuLu 设为被动拒绝、不创建规则。" }
        return nil
    }
    var protected: Bool { validationIssue == nil && (matches || stockOnly) && strict }
    var warnings = [String]()
    var title: String {
        if version.isEmpty && enabled { return "LuLu 扩展仍在运行" }
        if pendingRemoval { return "旧扩展待清理" }
        if extensionUnknown { return "扩展状态未知" }
        if version.isEmpty { return "未安装 LuLu" }
        if canStageFirstImport { return "首次导入准备中" }
        if !enabled { return "未确认过滤扩展" }
        if protected && stockOnly { return "仅放行 10 项系统例外" }
        if !matches { return "待核对规则" }
        if validationIssue != nil { return "请检查 LuLu 设置" }
        return "本机规则一致"
    }
    static let app = URL(fileURLWithPath:"/Applications/LuLu.app")
    static func inspect(_ rules:Policy.SetOfRules?) -> Self {
        inspectRules(rules,inactive:false)
    }
    // Inactive inspection is for preflight only. Never use this as proof of activation.
    static func inspectRules(_ rules:Policy.SetOfRules?,inactive:Bool) -> Self {
        var out = Self()
        out.detectExtension(try? NetReader.run("/usr/bin/systemextensionsctl",["list"]))
        guard let bundle = Bundle(url:app), bundle.bundleIdentifier == "com.objective-see.lulu.app",
              let v = bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String else { return out }
        out.version = v
        let root = URL(fileURLWithPath:"/Library/Objective-See/LuLu",isDirectory:true)
        func prefs(_ dir:URL) -> NSDictionary? {
            try? NSDictionary(contentsOf:dir.appendingPathComponent("preferences.plist"),error:())
        }
        guard let main = prefs(root) else { out.warnings.append("尚未完成 LuLu 初始化或无法读取配置"); return out }
        var folder = root
        if main["currentProfile"] != nil && (main["currentProfile"] as? String)?.isEmpty != false {
            out.warnings.append("当前配置标记无效"); return out
        }
        if let raw = main["currentProfile"] as? String, !raw.isEmpty {
            let candidate = URL(fileURLWithPath:raw).resolvingSymlinksInPath()
            guard URL(fileURLWithPath:raw).standardizedFileURL.path == candidate.path,
                  candidate.deletingLastPathComponent().path == root.appendingPathComponent("Profiles").path else {
                out.warnings.append("未识别当前配置目录"); return out
            }
            folder = candidate; out.profile = candidate.lastPathComponent
        } else { out.profile = "Default" }
        if inactive {
            folder = root.appendingPathComponent("Profiles").appendingPathComponent(ManagedProfile.name)
            out.profile = ManagedProfile.name
        }
        guard out.profile == ManagedProfile.name || out.profile == FreePolicy.name else { return out }
        guard ["preferences.plist", "rules.plist"].allSatisfy({ file in
            let path = folder.appendingPathComponent(file)
            return path.resolvingSymlinksInPath().path == path.path
        }) else { out.warnings.append("配置文件路径异常"); return out }
        guard let settings = prefs(folder) else { out.warnings.append("配置不可读，请手动核对"); return out }
        func yes(_ key:String) -> Bool { (settings[key] as? NSNumber)?.boolValue == true }
        if yes("disabled") { out.warnings.append("LuLu 已禁用") }
        if (main["disabled"] as? NSNumber)?.boolValue == true && !yes("disabled") { out.warnings.append("LuLu 主设置已禁用过滤") }
        if yes("blockMode") { out.warnings.append("阻止模式会拦截已允许的程序") }
        if yes("useAllowList") || yes("useBlockList") { out.warnings.append("端点列表可能覆盖应用规则") }
        if yes("allowLocalHost") { out.warnings.append(Self.loopbackWarning) }
        if yes("allowApple") || yes("allowInstalled") || yes("allowSimulatorApps") {
            out.warnings.append("请关闭程序的自动放行选项")
        }
        let passiveDeny = yes("passiveMode") && (settings["passiveModeAction"] as? NSNumber)?.intValue == 1
        let noNewRules = (settings["passiveModeRules"] as? NSNumber)?.intValue == 0
        out.passiveDeny = passiveDeny && noNewRules
        out.passiveAllow = yes("passiveMode") && noNewRules && (settings["passiveModeAction"] as? NSNumber)?.intValue == 0
        if let contents = try? Data(contentsOf:folder.appendingPathComponent("rules.plist")),
           let saved = try? DiskRule.read(contents) {
            out.installed = saved
            out.systemVerified = Policy.hasSystemRules(saved)
            out.stockOnly = out.systemVerified && saved.count == Policy.system.count && out.passiveDeny
            if let rules { out.matches = Policy.compare(saved,rules) }
            out.strict = out.passiveDeny && (out.stockOnly || saved["*"]?.first?.action == 0)
        } else if rules != nil {
            out.warnings.append("无法核实归档或签名，请检查 LuLu 的规则")
        }
        return out
    }
}

// LuLu 4.6.0 ACTION_SCOPE_PROCESS_TREE. Never attach it to a shell, a
// directory, or to a different app sharing the same display name.
enum TerminalScope {
    static let bundle = "/System/Applications/Utilities/Terminal.app"
    static let executable = bundle + "/Contents/MacOS/Terminal"
    static let identifier = "com.apple.Terminal"
    static let tree = 2

    static func applicable(_ r:LuRule) -> Bool {
        r.key == identifier && r.path == executable && r.type == 3 &&
        r.action == 1 && r.isDisabled == 0 && r.endpointAddr == "*" && r.endpointPort == "*" &&
        r.endpointHost == nil && r.expiration == nil && r.isEndpointAddrRegex == 0 &&
        r.csInfo?.key == identifier && r.csInfo?.signatureIdentifier == identifier &&
        r.csInfo?.signatureSigner == 1 && r.csInfo?.signatureStatus == 0
    }
    static func includesCommands(_ rules:Policy.SetOfRules?) -> Bool {
        rules?[identifier]?.first?.scope == tree
    }
    static func check(_ rules:Policy.SetOfRules) throws {
        for (key,list) in rules {
            for r in list where r.scope != 0 {
                guard list.count == 1, key == identifier, r.scope == tree, applicable(r) else {
                    throw FlowError.issue("仅允许系统「终端」使用子进程放行规则。")
                }
            }
        }
    }
    static func apply(_ enabled:Bool,to fresh:Policy.SetOfRules) throws -> Policy.SetOfRules {
        try check(fresh)
        guard enabled else {
            guard !includesCommands(fresh) else { throw FlowError.issue("子进程范围超出了本次选择。") }
            return fresh
        }
        guard let list = fresh[identifier], list.count == 1, var r = list.first, applicable(r) else {
            throw FlowError.issue("无法核实系统终端的路径和 Apple 签名，已取消同步。")
        }
        var rules = fresh
        r.scope = tree
        rules[identifier] = [r]
        return rules
    }
    // A scope-only operation must not silently change any other identity.
    // Reuse the exact previous entries when just changing Terminal's scope.
    static func isolateChange(_ proposed:Policy.SetOfRules,previous:Policy.SetOfRules) throws -> Policy.SetOfRules {
        guard let old = previous[identifier]?.first, var next = proposed[identifier]?.first,
              applicable(old), applicable(next), old.csInfo == next.csInfo,
              old.scope != next.scope, Set([old.scope,next.scope]) == Set([0,tree]) else {
            throw FlowError.issue("终端规则已变化，请重新核对。")
        }
        try check(proposed)
        next.scope = old.scope
        var checkPlan = proposed
        checkPlan[identifier] = [next]
        guard Policy.compare(previous,checkPlan,sameRevision:false),
              previous.allSatisfy({ key,values in values.first?.csInfo == checkPlan[key]?.first?.csInfo }) else {
            throw FlowError.issue("发现终端以外的规则变化，本次未提交。")
        }
        var result = previous
        result[identifier] = proposed[identifier]
        return result
    }
}

extension Ledger {
    var includeTerminalCommands:Bool {
        terminalTree == true && allowed[TerminalScope.executable]?.path == TerminalScope.executable
    }
}
