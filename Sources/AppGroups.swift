import Foundation

extension Program {
    var ownerID:String { bundle ?? path }
    var ownerName:String {
        guard let bundle else { return name }
        let title = URL(fileURLWithPath:bundle).deletingPathExtension().lastPathComponent
        switch title {
        case "Terminal" where path == TerminalScope.executable: return "终端 Terminal"
        default: return title
        }
    }
    var isSystemTool: Bool {
        bundle == nil && (Policy.isDefault(self) || ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains(where:path.hasPrefix))
    }
    var purpose: String {
        if Policy.isDefault(self) { return (Self.services[name] ?? "系统组件") }
        guard identifiable else { return "路径未知 · 仅统计" }
        if isSystemTool {
            return Self.services[name] ?? "系统后台服务"
        }
        if bundle != nil { return ComponentRole.guess(self).description }
        return "后台程序"
    }
    static let services = [
        "mDNSResponder":"DNS 域名解析 · 把网址解析成地址，也用于发现局域网设备",
        "apsd":"Apple 消息推送 · 接收应用通知，关闭后消息可能延迟",
        "assistantd":"Siri 助理 · 处理语音助手请求",
        "automount":"网络卷自动挂载 · 按需接入网络共享目录",
        "helpd":"系统帮助 · 获取应用和系统的帮助内容",
        "mount_nfs":"NFS 文件共享 · 连接网络文件服务器",
        "mount_url":"网络资源挂载 · 从网络地址打开共享卷",
        "ocspd":"证书状态检查 · 查询证书是否已被撤销",
        "sntp":"网络校时工具 · 按需向时间服务器查询时间",
        "trustd":"证书信任检查 · 网站和应用验证证书时可能使用",
        "timed":"自动校时 · 校准系统时间，时间偏差过大会影响安全连接",
        "configd":"网络配置 · 维护网络接口和地址配置，切换热点时可能使用",
        "syspolicyd":"应用安全检查 · macOS 评估软件安全性时可能需要联网",
        "com.apple.geod":"地图与地理信息 · 提供地图数据和地点查询，按需放行",
        "networkserviceproxy":"Apple 网络代理 · 为多项系统服务转发请求，放行范围较广",
        "dataaccessd":"账户数据同步 · 用于日历、通讯录等账户数据更新",
        "CategoriesService":"内容分类服务 · 按相关应用需求放行",
        "parsec-fbf":"搜索建议反馈 · 与系统搜索建议相关，热点下可按需开启",
        "com.apple.Safari.SafeBrowsing.Service":"Safari 安全浏览 · 辅助检查欺诈网站风险",
        "com.apple.WebPrivacy.Service":"网页隐私保护 · 获取浏览器隐私保护相关数据",
        "appstored":"应用商店下载 · 安装和更新应用可能消耗较多流量",
        "nsurlstoraged":"网络存储服务 · 管理应用共用的网络缓存和存储",
        "locationd":"定位服务 · 地图与查找等功能可能需要",
        "sharingd":"附近设备共享 · 用于隔空投送和接力等功能",
        "rapportd":"附近设备通信 · 用于 Apple 设备间协作",
        "identityservicesd":"设备身份服务 · 信息和 FaceTime 等服务可能需要",
        "accountsd":"互联网账户 · 处理本机账户和登录请求",
        "securityd":"安全与钥匙串 · 与访问凭据和安全服务有关",
        "nscloudd":"云端数据同步 · 可能产生后台流量",
        "storeaccountd":"商店账户 · 处理购买与账户状态",
        "mobileassetd":"系统资源下载 · 获取系统资源，可能消耗较多流量",
        "fmd":"查找设备 · 设备定位相关功能可能需要",
        "findmylocateagent":"查找位置共享 · 查找与位置共享可能需要",
        "gamed":"游戏中心 · 排行榜和游戏账户功能",
        "weatherd":"天气数据 · 获取天气预报和更新",
        "symptomsd":"网络质量分析 · 系统网络诊断相关服务",
        "softwareupdatedownloadd":"系统更新下载 · 热点下建议关闭",
        "idleassetsd":"屏保与墙纸下载 · 热点下建议关闭",
        "nsurlsessiond":"系统后台下载 · 多个应用共用",
        "com.apple.WebKit.Networking":"网页网络服务 · Safari 等应用共用",
        "com.apple.Safari.SearchHelper":"Safari 搜索辅助 · 按需开启",
        "softwareupdated":"macOS 系统更新 · 建议使用普通 Wi-Fi",
        "cloudd":"iCloud 云端数据 · 需要同步时开启",
        "bird":"iCloud 云盘同步 · 可能产生大量流量",
        "com.apple.iCloudHelper":"iCloud 辅助服务 · 按需开启",
        "iCloudNotificationAgent":"iCloud 通知 · 按需开启",
        "netbiosd":"局域网设备发现 · 需要共享时开启",
        "transparencyd":"系统透明度服务 · 按需检查",
        "appleaccountd":"Apple 账户服务 · 登录异常时检查",
        "familycircled":"家庭共享服务 · 按需开启",
        "appstoreagent":"App Store 后台服务 · 按需开启",
        "photolibraryd":"照片图库服务 · 注意后台同步",
        "cloudphotod":"iCloud 照片同步 · 可能产生大量流量",
        "analyticsd":"系统分析 · 发送诊断与使用信息，热点下建议关闭",
        "SubmitDiagInfo":"诊断报告提交 · 提交崩溃报告等信息，按需开启",
        "backupd":"时间机器 · 网络备份可能传输大量数据",
        "findmydeviced":"查找设备 · 同步设备位置和查找状态",
        "itunescloudd":"音乐资料库同步 · 可能下载媒体内容",
        "commerce":"商店购买服务 · 验证已购项目和商店交易",
        "maild":"邮件后台服务 · 收取邮件和附件时可能使用",
        "swcd":"关联域名 · 打开应用链接和共享登录信息时可能使用",
        "remindd":"提醒事项 · 在设备间同步列表和提醒",
        "akd":"Apple 账户认证 · 登录和安全验证时可能使用",
        "familycontrolsagent":"屏幕使用时间 · 同步家人共享限制",
        "chronod":"小组件刷新 · 后台更新小组件内容",
        "bookassetd":"图书下载 · 可能同步电子书和有声读物",
        "siriknowledged":"智能建议 · 搜索与建议功能可能使用",
        "studentd":"课堂管理 · 学校设备使用时按需核对",
        "parsecd":"搜索建议 · 在线建议可能使用",
        "clouddocs":"文稿同步 · 同步云端文件时可能使用"
    ]
}

enum ComponentRole {
    case primary, engine, network, render, updater, report, cloud, optional, script, startup, unknown
    var recommended: Bool {
        switch self { case .primary,.engine,.network,.render: return true; default: return false }
    }
    var description: String {
        switch self {
        case .primary: return "主程序"
        case .network: return "联网组件 · 建议随应用放行"
        case .engine: return "应用运行助手"
        case .render: return "网页渲染与图形助手"
        case .updater: return "自动更新 · 热点建议关闭"
        case .report: return "诊断与崩溃上报 · 建议关闭"
        case .cloud: return "云同步或备份 · 热点建议关闭"
        case .optional: return "扩展、通知或小程序 · 按需开启"
        case .script: return "可执行脚本或代理 · 谨慎单独放行"
        case .startup: return "登录或常驻组件 · 按需开启"
        case .unknown: return "其他组件 · 按需单独开启"
        }
    }
    static func guess(_ p:Program) -> Self {
        let path = (p.path as NSString).lastPathComponent.lowercased()
        let part = p.bundle.map { String(p.path.dropFirst($0.count)).lowercased() } ?? path
        if ["update","patcher","sparkle","installer","upgrade","autopatch","更新"].contains(where:part.contains) { return .updater }
        if ["crash","telemetry","diagnostic","metrics","analytics","sentry","reporter","feedback"].contains(where:part.contains) { return .report }
        if ["cloud","sync","backup","wedrive","onedrive","同步"].contains(where:part.contains) { return .cloud }
        if ["node","python","python3","ruby","sh","bash","zsh","java","curl","wget","perl","ssh","osascript"].contains(path) || path.hasPrefix("node_") || path.contains("proxy") { return .script }
        if part.contains("/loginitems/") || part.contains("/launchservices/") { return .startup }
        if NetworkComponents.isNetworkHelper(path) && !["plugin","plug-in","extension"].contains(where:part.contains) { return .network }
        if ["plugin","plug-in","notifications","alerts","wechatappex","mini program","extension","xpcservices"].contains(where:part.contains) { return .optional }
        if path.contains("renderer") || path.hasSuffix("gpu)") { return .render }
        if path.hasSuffix(" helper") || path.hasSuffix(" (aperitif)") || path.hasSuffix(" (service)") ||
            path.hasSuffix("networkservice") || path.hasSuffix(" network helper") { return .engine }
        return .unknown
    }
}

struct Family: Identifiable {
    let id:String
    let main:Program?
    let members:[Program]
    var title:String { main?.ownerName ?? members[0].displayName }
    var hasApp:Bool { main != nil && main?.bundle != nil }
    var ids:Set<String> { Set(members.map(\.path)) }
    func total(_ amounts:[String:Traffic]) -> Traffic {
        members.reduce(Traffic()) { $0 + (amounts[$1.id] ?? Traffic()) }
    }
    func matches(_ search:String, live:[String:[Int32]]) -> Bool {
        if search.isEmpty || title.localizedCaseInsensitiveContains(search) { return true }
        return members.contains { p in
            p.displayName.localizedCaseInsensitiveContains(search) || p.name.localizedCaseInsensitiveContains(search) || p.path.localizedCaseInsensitiveContains(search)
                || p.purpose.localizedCaseInsensitiveContains(search) || (live[p.id] ?? []).contains{String($0)==search}
        }
    }
    static func collect(_ programs:[String:Program], roots:[String:Program]) -> [Family] {
        let groups = Dictionary(grouping:programs.values,by:\.ownerID)
        return groups.map { owner,values in
            let root = roots[owner]
            let sorted = values.sorted { a,b in
                if a.id == root?.id { return b.id != root?.id }
                if b.id == root?.id { return false }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return Family(id:owner,main:root,members:sorted)
        }
    }
    static func rollup(_ values:[String:Traffic]) -> [String:Traffic] {
        var result:[String:Traffic] = [:]
        for (path,v) in values {
            let owner = Program(path:path,name:"").ownerID
            result[owner] = (result[owner] ?? Traffic()) + v
        }
        return result
    }
}

struct FamilyIndex {
    var roots = [String:Program]()
    var programs = [String:Program]()
    static func discover(_ known:[Program], installed:Bool) -> Self {
        var index = Self()
        var sources = known
        if installed { sources.append(contentsOf:Program.catalog()) }
        let owners = Set(sources.compactMap(\.bundle))
        for owner in owners {
            guard let main = Program.resolve(URL(fileURLWithPath:owner)), main.bundle == owner else { continue }
            index.roots[owner] = main
            index.programs[main.id] = main
            for child in main.helpers() where child.bundle == owner { index.programs[child.id] = child }
        }
        return index
    }
}

// A unit is one LuLu signing identity. Multiple helper paths may share it.
struct AccessUnit:Identifiable {
    var id:String
    var items:[Program]
    var role:ComponentRole
    var suggested:Bool
    var key:String?
    var main:Bool
    var samePublisher:Bool
    var program:Program { items[0] }
    var label:String {
        if main { return "主程序" }
        if role.recommended && !samePublisher { return "签名归属未确认 · 单独决定" }
        return role.description
    }
    var hint:String { items.map { $0.path }.joined(separator:"\n") }
    func selected(in ledger:Ledger) -> Bool { items.contains { ledger.allowed[$0.id] != nil } }
}

struct FamilyPlan {
    let paths:Set<String>
    let units:[AccessUnit]
    var suggested:[AccessUnit] { units.filter(\.suggested) }
    static func check(_ family:Family) -> Self {
        guard let main = family.main else { return Self(paths:family.ids,units:[]) }
        var issuer:String?
        let primary = try? Identity.read(main.path,publisher:&issuer)
        var parts:[String:AccessUnit] = [:]
        // First bind candidates to the signed outer app. Same vendor outside that bundle never qualifies.
        for p in family.members {
            let root = p.id == main.id
            var childIssuer:String?
            let identity:Identity?
            if root { identity = primary; childIssuer = issuer }
            else { identity = try? Identity.read(p.path,publisher:&childIssuer) }
            let key = identity?.key
            let token = key ?? p.path
            let role = root ? ComponentRole.primary : ComponentRole.guess(p)
            let underRoot = p.bundle == family.id && p.path.hasPrefix(family.id + "/Contents/") &&
                URL(fileURLWithPath:p.path).resolvingSymlinksInPath().path == p.path
            var verified = underRoot && issuer != nil && childIssuer == issuer && key != nil && primary?.key != nil
            // Only suggest helpers within the signed host namespace.
            if !root {
                let prefix = (primary?.signatureIdentifier ?? "") + "."
                verified = verified && identity?.signatureIdentifier.hasPrefix(prefix) == true
            }
            let include = root || (verified && role.recommended && !Policy.isDefault(p))
            if var existing = parts[token] {
                existing.items.append(p)
                // If a signing identity is shared with a riskier kind, leave it for individual choice.
                if !existing.main {
                    existing.suggested = existing.suggested && include
                    existing.samePublisher = existing.samePublisher && verified
                    if !role.recommended { existing.role = role }
                }
                parts[token] = existing
            } else {
                parts[token] = AccessUnit(id:token,items:[p],role:role,suggested:include,key:key,
                                          main:root,samePublisher:verified)
            }
        }
        for (key,var unit) in parts where !unit.main && unit.items.count > 1 {
            unit.items.sort { a,b in
                let aCore = ComponentRole.guess(a) == .engine
                let bCore = ComponentRole.guess(b) == .engine
                if aCore != bCore { return aCore }
                if a.name.count != b.name.count { return a.name.count < b.name.count }
                return a.path < b.path
            }
            if unit.suggested { unit.role = ComponentRole.guess(unit.program) }
            parts[key] = unit
        }
        let order = parts.values.sorted { a,b in
            if a.main != b.main { return a.main }
            if a.suggested != b.suggested { return a.suggested }
            return a.program.name.localizedStandardCompare(b.program.name) == .orderedAscending
        }
        return Self(paths:family.ids,units:order)
    }
}

extension Ledger {
    var ownerCount:Int { Set(allowed.values.map(\.ownerID)).count }
    mutating func removeSelection(_ path:String) {
        if path == TerminalScope.executable { terminalTree = false }
        allowed[path] = nil; pinnedIdentities?[path] = nil
    }
    mutating func setUnit(_ unit:AccessUnit, on:Bool) {
        for p in unit.items { removeSelection(p.id) }
        if on {
            let p = unit.program
            guard p.identifiable, !Policy.isDefault(p) else { return }
            allowed[p.id] = p
            if pinnedIdentities == nil { pinnedIdentities = [:] }
            pinnedIdentities?[p.id] = unit.key ?? LuLuPath.fallback(p.path)
        }
    }
    mutating func clearOwner(_ owner:String) {
        let keys = allowed.values.filter { $0.ownerID == owner }.map(\.id)
        for k in keys { removeSelection(k) }
    }
    mutating func setSuggested(_ plan:FamilyPlan) {
        for unit in plan.suggested where !unit.selected(in:self) { setUnit(unit,on:true) }
    }
}
