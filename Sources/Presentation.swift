import Foundation

extension Program {
    var displayName: String {
        if path == KnownService.gitPath { return "Git 仓库传输" }
        if ExternalTools.candidate(path), let tool = ExternalTools.tools[name] { return tool.1 }
        if path == "/usr/bin/ssh" { return "SSH 客户端" }
        if path == "/usr/bin/curl" { return "curl 命令行下载" }
        if bundle != nil { return ownerName }
        guard isSystemTool, let label = Self.services[name] else { return name }
        return label.components(separatedBy:" · ").first ?? name
    }
    var detail: String {
        if path == KnownService.gitPath { return "GitHub 等仓库的 HTTPS 推送与拉取" }
        if ExternalTools.candidate(path) { return ExternalTools.source(path) + " · " + name }
        if path == "/usr/bin/ssh" { return "远程登录及 Git SSH 传输" }
        if path == "/usr/bin/curl" { return "脚本和其他程序均可调用" }
        if isSystemTool, let entry = Self.services[name] {
            let parts = entry.components(separatedBy:" · ")
            return parts.count > 1 ? parts[1] : "macOS 系统服务"
        }
        if isSystemTool { return "用途未核实，请先查看路径和联网诊断。" }
        return purpose
    }
    var symbol:String {
        guard isSystemTool else { return "terminal" }
        switch name {
        case "idleassetsd": return "photo.on.rectangle"
        case "com.apple.WebKit.Networking": return "globe"
        case "softwareupdated","nsurlsessiond": return "arrow.down.circle"
        case "mDNSResponder","netbiosd": return "network"
        case "trustd","ocspd": return "checkmark.shield"
        case "cloudphotod","bird","cloudd": return "icloud"
        case "apsd": return "bell"
        default: return "gearshape.2"
        }
    }
}

extension Ledger {
    static func dates(ending date: Date, count: Int) -> [String] {
        let calendar = Calendar(identifier:.gregorian)
        return (0..<count).reversed().compactMap {
            calendar.date(byAdding:.day,value: -$0,to:date).map { day($0) }
        }
    }
    func week(ending date:Date = Date()) -> [String:Traffic] {
        var result = [String:Traffic]()
        for day in Self.dates(ending:date,count:7) {
            for (key,value) in days[day] ?? [:] { result[key,default:Traffic()] = result[key,default:Traffic()] + value }
        }
        return result
    }
}

enum AccessSource {
    case selected, system, shared, terminal, mixed, closed
    var allowed:Bool { self != .closed }
}

@MainActor extension Model {
    var menuSpeed:String {
        "↓ " + Traffic.show(rate.down).replacingOccurrences(of:" ",with:"") + "/s   ↑ " +
          Traffic.show(rate.up).replacingOccurrences(of:" ",with:"") + "/s"
    }
    var rulesConfirmed:Bool {
        validState && aligned && !syncing && !waiting && syncError.isEmpty && firewall.passiveDeny
    }
    var canShowOK:Bool { rulesConfirmed && (!automatic || authorized) }
    func resolveActiveKeys() {
        let paths = speed.compactMap { path, rate -> String? in
            guard let program = programs[path], program.identifiable,
                  !Policy.isDefault(program), ledger.allowed[path] == nil, observedKeys[path] == nil,
                  !resolving.contains(path) else { return nil }
            return path
        }.prefix(10)
        guard !paths.isEmpty else { return }
        resolving.formUnion(paths)
        Task {
            let result = await Task.detached(priority:.utility) {
                var map = [String:String]()
                for path in paths { map[path] = (try? Identity.read(path))?.key ?? LuLuPath.fallback(path) }
                return map
            }.value
            resolving.subtract(paths)
            observedKeys.merge(result) { _,new in new }
        }
    }
    func fromTerminal(_ p:Program) -> Bool {
        rulesConfirmed && ledger.includeTerminalCommands && terminalChildren.contains(p.path)
            && ledger.allowed[p.id] == nil && !Policy.isDefault(p) && !locked.contains(p.id)
    }
    func sharesAllowance(_ p:Program) -> Bool {
        guard rulesConfirmed, ledger.allowed[p.id] == nil, let key = observedKeys[p.id],
              let rule = firewall.installed?[key]?.first else { return false }
        return rule.action == 1 && rule.isDisabled == 0
    }
    func access(_ p:Program) -> AccessSource {
        if Policy.isDefault(p) { return .system }
        if ledger.allowed[p.id] != nil { return .selected }
        if sharesAllowance(p) { return .shared }
        if fromTerminal(p) { return .terminal }
        if rulesConfirmed && ledger.includeTerminalCommands && terminalPIDs[p.id]?.isEmpty == false {
            return .mixed
        }
        return .closed
    }
    func hasUnexpectedTraffic(_ p:Program) -> Bool {
        guard rulesConfirmed, fault.isEmpty, p.identifiable, !Policy.isDefault(p), !locked.contains(p.id),
              ledger.allowed[p.id] == nil, (speed[p.id]?.total ?? 0) > 0, !resolving.contains(p.id)
        else { return false }
        return access(p) == .closed
    }
    var alerts:[Program] {
        speed.keys.compactMap { programs[$0] }.filter {
            needsAttention($0) && !ignoredTraffic.contains($0.id)
        }.sorted { (speed[$0.id]?.total ?? 0) > (speed[$1.id]?.total ?? 0) }
    }
    var topRates:[(id:String,amount:Traffic)] {
        Family.rollup(speed).filter { $0.value.total > 0 }.map { (id:$0.key,amount:$0.value) }
            .sorted { $0.amount.total > $1.amount.total }
    }
    var usageSeries:[Traffic] {
        if range == 2 { return graph }
        if range == 0 {
            guard ledger.hourlyDay == Ledger.day() else { return [] }
            return (0...Calendar(identifier:.gregorian).component(.hour,from:Date())).map { ledger.hours?[String($0)] ?? Traffic() }
        }
        let n = range == 1 ? Calendar(identifier:.gregorian).component(.day,from:Date()) : 7
        return Ledger.dates(ending:Date(),count:n).map { day in
            ledger.days[day]?.values.reduce(Traffic(),+) ?? Traffic()
        }
    }
}

struct ProgramSort:Equatable {
    enum Column:String {
        case name = "应用与服务", cpu = "CPU", download = "下载", upload = "上传", today = "今日用量"
    }
    var column:Column
    var ascending:Bool
    init(column:Column) { self.column = column; ascending = column == .name }
    mutating func select(_ key:Column) {
        if column == key { ascending.toggle() } else { self = ProgramSort(column:key) }
    }
    func value(_ family:Family,rates:[String:Traffic],today:[String:Traffic],cpu:[String:Double] = [:]) -> Int64 {
        switch column {
        case .name: return 0
        case .cpu: return Int64(family.members.reduce(0.0) { $0 + (cpu[$1.id] ?? 0) }*10)
        case .download: return family.total(rates).down
        case .upload: return family.total(rates).up
        case .today: return family.total(today).total
        }
    }
}

@MainActor extension Model {
    var protectionLabel:String {
        if !validState { return "只读模式" }
        if !managing { return "轻量监控" }
        if syncing { return "同步中" }
        if pausedForFocus { return "同步暂停" }
        if waiting || (automatic && !offline && dirty && syncError.isEmpty) { return "更改待同步" }
        if rulesConfirmed { return "保护已开启" }
        if firewall.profile.isEmpty { return "待核对" }
        return offline ? "保护未开启" : "请检查保护状态"
    }
}
