import Foundation
import Darwin

struct Traffic: Codable, Equatable {
    var down: Int64 = 0
    var up: Int64 = 0
    var total: Int64 { down + up }
    static func + (a: Self, b: Self) -> Self { Traffic(down: a.down + b.down, up: a.up + b.up) }
    func perSecond(_ elapsed: Double) -> Self {
        let t = max(elapsed, 0.2)
        return Traffic(down: Int64(Double(down) / t), up: Int64(Double(up) / t))
    }
    func delta(_ old: Self) -> Self {
        Traffic(down: max(0, down - old.down), up: max(0, up - old.up))
    }
    static func show(_ value: Int64) -> String {
        var n = Double(value), i = 0
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        while n >= 1000, i < units.count-1 { n /= 1000; i += 1 }
        return String(format: i == 0 || n >= 100 ? "%.0f " : "%.1f ", n) + units[i]
    }
}

struct Program: Identifiable, Hashable, Codable {
    let path: String
    let name: String
    var id: String { path }
    var identifiable: Bool { path.hasPrefix("/") }
    var bundle: String? {
        guard let r = path.range(of: ".app/Contents/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }
    var isMain: Bool {
        guard let bundle else { return false }
        return (path as NSString).deletingLastPathComponent == bundle + "/Contents/MacOS"
    }
    var label: String {
        if !identifiable { return "无法确认路径 · 仅统计" }
        if let app = bundle {
            let owner = URL(fileURLWithPath: app).deletingPathExtension().lastPathComponent
            return isMain ? "应用程序" : owner + " · 子进程"
        }
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/") { return "系统进程" }
        return "后台进程"
    }
    static func resolve(_ url: URL) -> Self? {
        let isApp = url.pathExtension.lowercased() == "app"
        guard let executable = isApp ? Bundle(url: url)?.executableURL : url else { return nil }
        var isDir: ObjCBool = false
        let path = executable.resolvingSymlinksInPath().path
        guard FileManager.default.fileExists(atPath:path,isDirectory:&isDir), !isDir.boolValue,
              FileManager.default.isExecutableFile(atPath:path) else { return nil }
        let name = isApp ? url.deletingPathExtension().lastPathComponent : executable.lastPathComponent
        return Program(path:path, name:name)
    }
    // Enumerate known bundle locations. Never follow a helper outside the enclosing app.
    func helpers() -> [Self] {
        guard let app = bundle else { return [] }
        let fm = FileManager.default
        let base = URL(fileURLWithPath:app).appendingPathComponent("Contents")
        var roots = ["Helpers","Frameworks","Library/LoginItems","XPCServices","MacOS","SharedSupport","Library/LaunchServices"].map { base.appendingPathComponent($0) }
        let frameworks = (try? fm.contentsOfDirectory(at: roots[1], includingPropertiesForKeys: nil)) ?? []
        for item in frameworks where item.pathExtension == "framework" {
            roots.append(item.appendingPathComponent("Helpers"))
            roots.append(item.appendingPathComponent("XPCServices"))
        }
        var result = [String:Self]()
        for source in roots {
            let root = source.resolvingSymlinksInPath()
            guard root.path.hasPrefix(app+"/") else { continue }
            for item in (try? fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])) ?? [] {
                if ["framework","dylib","so","bundle","plugin","dat","metallib","pak","sh","js","py"].contains(item.pathExtension.lowercased()) { continue }
                var url = item
                if item.pathExtension == "xpc" { guard let bin = Bundle(url:item)?.executableURL else { continue }; url = bin }
                if let p = Program.resolve(url), p.path.hasPrefix(app+"/"), p.id != id { result[p.id] = p }
            }
        }
        return result.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct ProcessSample {
    let pid: Int32
    let started: UInt64
    let program: Program
    let bytes: Traffic
    var terminalChild = false
    var token: String { "\(pid):\(started):\(program.path)" }
}

enum FlowError: LocalizedError {
    case issue(String)
    var errorDescription: String? { if case .issue(let s) = self { return s }; return nil }
}

enum NetReader {
    static func parse(_ output:String, lookup:(Int32,String) -> (Program,UInt64)) throws -> [ProcessSample] {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let header = lines.first, header.hasPrefix(",bytes_in,bytes_out") else {
            throw FlowError.issue("无法读取进程流量。请在本机直接打开应用，检查 nettop 是否可用。")
        }
        var result = [ProcessSample]()
        for line in lines.dropFirst() {
            // PID is the final dot-separated suffix. A name can itself contain dots or commas.
            let clean = line.last == "," ? line.dropLast() : line[...]
            guard let i = clean.lastIndex(of:","), let j = clean[..<i].lastIndex(of:","),
                  let down = Int64(clean[clean.index(after:j)..<i]), let up = Int64(clean[clean.index(after:i)...]),
                  down >= 0, up >= 0, let k = clean[..<j].lastIndex(of:"."),
                  let pid = Int32(clean[clean.index(after:k)..<j]), pid > 0 else { continue }
            let (p,s) = lookup(pid,String(clean[..<k]))
            result.append(ProcessSample(pid:pid,started:s,program:p,bytes:Traffic(down:down,up:up)))
        }
        return result
    }
    static func path(_ pid:Int32, _ short:String) -> (Program,UInt64) {
        var b = [CChar](repeating:0,count:4096)
        let start = fg_process(pid,&b,4096)
        var path = String(cString:b)
        if !path.hasPrefix("/") {
            return (Program(path:"?\(short).\(pid)", name:short), start)
        }
        if path.hasPrefix("/System/Volumes/Data/") { path.removeFirst("/System/Volumes/Data".count) }
        let url = URL(fileURLWithPath:path)
        let resolved = url.resolvingSymlinksInPath()
        return (Program(path:resolved.path, name:resolved.lastPathComponent), start)
    }
    static func run(_ tool:String, _ args:[String]) throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath:tool)
        p.arguments = args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        p.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL":"C"]
        try p.run()
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+6, execute:timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); timeout.cancel()
        guard p.terminationStatus == 0 else { throw FlowError.issue("系统拒绝读取 \(p.executableURL!.lastPathComponent) 数据。") }
        return String(decoding:data,as:UTF8.self)
    }
    static func sample(checkTerminal:Bool) throws -> [ProcessSample] {
        let csv = try run("/usr/bin/nettop",["-n","-x","-P","-t","external","-L","1","-J","bytes_in,bytes_out"])
        var rows = try parse(csv,lookup:path)
        guard checkTerminal else { return rows }
        for i in rows.indices where rows[i].started != 0 {
            rows[i].terminalChild = fg_terminal_child(rows[i].pid,TerminalScope.executable) == 1
        }
        return rows
    }
}

struct DeltaMeter {
    private var previous = [String:Traffic]()
    private var last:TimeInterval?
    private var lastWall:TimeInterval?
    mutating func consume(_ rows:[ProcessSample], now:TimeInterval, wall:TimeInterval = Date().timeIntervalSince1970) -> ([String:Traffic],Double) {
        let elapsed = max(0.2,now - (last ?? now-2))
        // proc_bsdinfo gives Unix microseconds. Uptime is used only for rates
        // and to detect sleep or wall-clock changes between observations.
        let continuous = last != nil && lastWall.map {
            wall > $0 && abs((wall - $0) - elapsed) < 1.0
        } == true
        var next = [String:Traffic](), delta = [String:Traffic]()
        for row in rows {
            let old = previous[row.token]
            let start = Double(row.started)/1_000_000
            let bornBetween = continuous && start > (lastWall ?? wall) && start <= wall
            let change = old.map { row.bytes.delta($0) } ?? (bornBetween ? row.bytes : Traffic())
            next[row.token] = row.bytes
            delta[row.program.id] = (delta[row.program.id] ?? Traffic()) + change
        }
        previous = next; last = now; lastWall = wall
        return (delta,elapsed)
    }
}

struct Ledger: Codable {
    // Kept apart from strict revisions. A missing field preserves the legacy mode.
    var switchJournal:PendingSwitch?
    var freeBook:FreeBook?
    var preferFree:Bool?
    var returnProfile:String?
    var managedByThisInstallation:Bool?
    var allowed = [String:Program]()
    var added = [String:Program]()
    // Hourly totals only exist for the current local day, starting at upgrade.
    var hourlyDay:String?
    var hours:[String:Traffic]?
    var days = [String:[String:Traffic]]()
    var names = [String:String]()
    var lastRules: [String: [LuRule]]?
    var lastSelected: [String]?
    var pinnedIdentities: [String:String]?
    var smartProtection:Bool?
    var assistantAlerts:Bool?
    var healthAlerts:Bool?
    var showCPU:Bool?
    var autoSync: Bool?
    var syncMode:SyncMode?
    var terminalTree: Bool?
    var mode: UsageMode?
    var protectedPaths: Set<String>?
    // lastRules is promoted only on readback. previousRules supports 2.1.0 migration.
    var confirmedSelection:RuleSelection?
    var pendingImport:RuleRevision?
    var manualExport:RuleRevision?
    var requiresApproval:Bool?
    var previousRules: Policy.SetOfRules?
    static func day(_ date:Date = Date()) -> String {
        let parts = Calendar(identifier:.gregorian).dateComponents([.year,.month,.day], from:date)
        return String(format:"%04d-%02d-%02d",parts.year!,parts.month!,parts.day!)
    }
    mutating func record(_ values:[String:Traffic], date:Date = Date()) {
        let today = Self.day(date)
        if hourlyDay != today { hourlyDay = today; hours = [:] }
        let hour = String(Calendar(identifier:.gregorian).component(.hour,from:date))
        let sum = (hours?[hour] ?? Traffic()) + values.values.reduce(Traffic(),+)
        hours?[hour] = sum
        for (id,v) in values where v.total > 0 {
            days[today,default:[:]][id] = (days[today]?[id] ?? Traffic()) + v
        }
        prune(at:date)
    }
    mutating func prune(at date:Date = Date()) {
        let cal = Calendar(identifier:.gregorian)
        guard let cutoff = cal.date(byAdding:.day,value:-34,to:cal.startOfDay(for:date)) else { return }
        let first = Self.day(cutoff), today = Self.day(date)
        guard days.keys.contains(where:{ $0 < first || $0 > today }) else { return }
        days = days.filter { $0.key >= first && $0.key <= today }
        let known = Set(days.values.flatMap(\.keys))
        names = names.filter { known.contains($0.key) }
    }
    func totals(prefix:String) -> [String:Traffic] {
        var result = [String:Traffic]()
        for (day,values) in days where day.hasPrefix(prefix) {
            for (id,v) in values { result[id] = (result[id] ?? Traffic()) + v }
        }
        return result
    }
    func save(_ url:URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let data = try JSONEncoder().encode(self)
        try data.write(to:url,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
}
