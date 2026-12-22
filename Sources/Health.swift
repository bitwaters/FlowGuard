import Foundation
import Darwin

// Identity is per process lifetime. Counts are per executable, never per bundle.
struct Lifetime:Hashable {
    let pid:Int32
    let birth:UInt64
    var gone:Bool {
        var uid:UInt32 = 0, real:UInt32 = 0, parent:Int32 = 0
        let current = fg_birth(pid,&uid,&real,&parent)
        return current == 0 ? fg_gone(pid) == 1 : current != birth
    }
}
struct Vital {
    let lifetime:Lifetime
    let cpu:Double?
}

enum VitalSampler {
    static func usage(_ output:String) -> [Int32:Double] {
        var result = [Int32:Double]()
        for line in output.split(separator:"\n") {
            let parts = line.split(whereSeparator:\.isWhitespace)
            guard parts.count == 2, let pid = Int32(parts[0]), pid > 1,
                  let n = Double(parts[1]), n.isFinite, n >= 0 else { continue }
            result[pid] = n
        }
        return result
    }

    // No arguments or environment. ps gives a numeric CPU estimate even for
    // services where PROC_PIDTASKINFO is restricted. Never use ps to authorize.
    static func read(_ paths:Set<String>, cpu:Bool = true) -> [String:[Vital]]? {
        guard !paths.isEmpty else { return [:] }
        let names = Set(paths.compactMap { $0.split(separator:"/").last.map { String(decoding:$0.utf8.prefix(15),as:UTF8.self) } })
        var rows = [fg_process_name](repeating:fg_process_name(),count:4096)
        let count = Int(fg_snapshot(&rows,Int32(rows.count),1))
        guard count > 0 && count < rows.count else { return nil }
        var ids = [(Int32,UInt64)]()
        for i in 0..<count {
            let name = withUnsafeBytes(of:&rows[i].name) {
                String(decoding:$0.prefix(15).prefix(while:{$0 != 0}),as:UTF8.self)
            }
            if names.contains(name) {
                ids.append((rows[i].pid,rows[i].start))
            }
        }
        let options = ids.count > 512 ? ["-A"] : ["-p",ids.map { String($0.0) }.joined(separator:",")]
        let values = cpu && !ids.isEmpty ?
            (try? NetReader.run("/bin/ps",options + ["-o","pid=,pcpu="])).map(usage) ?? [:] : [:]
        var result = [String:[Vital]]()
        for (pid,birth) in ids where birth > 0 {
            let (p,current) = NetReader.path(pid,"")
            guard current == birth, paths.contains(p.path) else { continue }
            result[p.path,default:[]].append(Vital(lifetime:Lifetime(pid:pid,birth:birth),cpu:values[pid]))
        }
        return result
    }
}

struct Incident:Equatable,Identifiable {
    let id:String
    var retries = 0
    var restarts = 0
    var cpu = 0
    var seconds = 0
    var transfer = 0
    var tags:[String] {
        var result = [String]()
        if retries >= 100 { result.append("高频重试 · 30 秒内拦截 \(retries) 次") }
        if cpu > 0 { result.append("CPU \(cpu)% · 持续 \(seconds) 秒") }
        if restarts >= 3 { result.append("反复重启 · 2 分钟内 \(restarts) 次") }
        if transfer >= 10 { result.append("受限后仍传输 \(transfer) 秒") }
        return result
    }
    var priority:Int { tags.count*10 + (retries >= 100 ? 4 : restarts >= 3 ? 3 : transfer >= 10 ? 2 : 1) }
}

struct HealthWindow {
    struct Sustained {
        var since:TimeInterval?
        mutating func sample(_ active:Bool,_ time:TimeInterval) -> Int {
            guard active else { since = nil; return 0 }
            if since == nil { since = time }
            return max(0,Int(time - (since ?? time)))
        }
    }
    private var buckets = [Int:Int]()
    private var replaced = [TimeInterval]()
    private var previous:Lifetime?
    // A missing socket, a failed sample or a permission error is not an exit.
    private var observed = Set<Lifetime>()
    mutating func recordExit() {
        observed.removeAll()
        buckets.removeAll(); flowing = Sustained(); lastRate = nil
        high = Sustained(); hot = Sustained(); lastCPU = nil
        // Keep the singleton birth and rolling restart history for respawns.
    }
    mutating func exited(_ samples:[Vital]?,gone:(Lifetime)->Bool) -> Bool {
        guard let samples else { return false }
        if !samples.isEmpty {
            observed = Set(samples.map(\.lifetime))
            return false
        }
        guard !observed.isEmpty, observed.allSatisfy(gone) else { return false }
        return true
    }
    private var lastSeen:TimeInterval?
    private var lastCPU:TimeInterval?
    private var high = Sustained(), hot = Sustained(), flowing = Sustained()
    private var lastRate:TimeInterval?
    var count:Int { buckets.values.reduce(0,+) }
    var interested:Bool { !buckets.isEmpty || !replaced.isEmpty || high.since != nil || flowing.since != nil }
    mutating func add(_ number:Int,at time:TimeInterval) {
        guard number > 0 else { return }
        let tick = Int(time*2)
        buckets = buckets.filter { $0.key > tick-60 && $0.key <= tick }
        buckets[tick] = min(1_000_000,(buckets[tick] ?? 0) + min(number,1_000_000))
    }
    mutating func traffic(_ active:Bool,at time:TimeInterval) {
        if let lastRate, !(0...5).contains(time-lastRate) { flowing = Sustained() }
        _ = flowing.sample(active,time)
        lastRate = time
    }
    mutating func evaluate(_ path:String,at time:TimeInterval,instances:[Vital]?,restricted:Bool) -> Incident {
        let tick = Int(time*2)
        buckets = buckets.filter { $0.key > tick-60 && $0.key <= tick }
        replaced = replaced.filter { (0..<120).contains(time-$0) }
        var event = Incident(id:path)
        event.retries = count
        if let lastRate, time-lastRate > 5 || !restricted { flowing = Sustained() }
        if let start = flowing.since, let end = lastRate { event.transfer = max(0,Int(end-start)) }

        // A worker pool growing or shrinking isn't a restart. Only compare
        // consecutive, independently verified singletons with distinct births.
        if let instances, instances.count == 1, let life = instances.first?.lifetime {
            if let previous, life != previous, life.birth > previous.birth,
               let lastSeen, (0..<120).contains(time-lastSeen) {
                replaced.append(time)
            }
            if previous != life { lastCPU = nil }
            previous = life; lastSeen = time
        } else if let instances, instances.count > 1 {
            previous = nil; lastSeen = nil; replaced.removeAll()
        }
        if lastCPU == nil || !(0...7).contains(time-(lastCPU ?? time)) {
            high = Sustained(); hot = Sustained()
        }
        let value = instances?.count == 1 ? instances?.first?.cpu : nil
        let regular = high.sample((value ?? 0) >= 50,time)
        let severe = hot.sample((value ?? 0) >= 90,time)
        lastCPU = value == nil ? nil : time
        if regular >= 30 || severe >= 15 {
            event.cpu = Int((value ?? 0).rounded())
            event.seconds = regular >= 30 ? regular : severe
        }
        event.restarts = replaced.count
        return event
    }
}

// In-memory only. An incident keeps its strongest observations so the user
// can understand a spike after it subsides. Active flags are always current.
struct HealthRecord:Identifiable,Equatable {
    var id:String { peak.id }
    var current:Incident? = nil
    var exited = false
    var peak:Incident
    var active:Bool
    var last:TimeInterval
    var related:Bool
    var program:Program { Program(path:id,name:(id as NSString).lastPathComponent) }
    mutating func merge(_ e:Incident,at t:TimeInterval,related:Bool) {
        exited = false
        current = e
        peak.retries = max(peak.retries,e.retries)
        peak.restarts = max(peak.restarts,e.restarts)
        peak.transfer = max(peak.transfer,e.transfer)
        if e.cpu > peak.cpu || (e.cpu == peak.cpu && e.seconds > peak.seconds) {
            peak.cpu = e.cpu; peak.seconds = e.seconds
        }
        self.related = self.related || related
        active = true; last = t
    }
}

struct HealthMonitor {
    var windows = [String:HealthWindow]()
    var records = [String:HealthRecord]()
    var seen = [String:TimeInterval]()
    var muted = [String:TimeInterval]()
    var previousTime:TimeInterval?
    var intensive:Bool { windows.values.contains(where:\.interested) }
    mutating func ingest(_ counts:[String:Int],at t:TimeInterval) {
        for (path,n) in counts where n > 0 && (windows[path] != nil || windows.count < 512) {
            windows[path,default:HealthWindow()].add(n,at:t)
            seen[path] = t
        }
    }
    mutating func reset(_ path:String,at t:TimeInterval) {
        windows[path] = nil; records[path] = nil; muted[path] = nil; seen[path] = t
    }
    mutating func markExit(_ path:String,at t:TimeInterval = Date().timeIntervalSince1970) {
        if let e = windows[path]?.evaluate(path,at:t,instances:[],restricted:true),e.retries>=100 {
            var record=records[path] ?? HealthRecord(peak:e,active:true,last:t,related:true)
            record.merge(e,at:t,related:true)
            records[path]=record
        }
        windows[path]?.recordExit()
        records[path]?.current = nil
        records[path]?.active = false
        records[path]?.exited = true
    }
    mutating func refresh(_ snapshot:[String:[Vital]]?,paths:Set<String>,restricted:Set<String>,at t:TimeInterval,
                          gone:(Lifetime)->Bool = { $0.gone }) {
        if let previousTime, t < previousTime {
            windows.removeAll(); records.removeAll(); muted.removeAll()
        }
        previousTime = t
        seen = seen.filter { (0..<125).contains(t-$0.value) }
        muted = muted.filter { $0.value > t }
        for path in paths.union(windows.keys) {
            var window = windows[path] ?? HealthWindow()
            let samples = snapshot.map { $0[path] ?? [] }
            let didExit = window.exited(samples,gone:gone)
            var event = window.evaluate(path,at:t,instances:samples,restricted:restricted.contains(path))
            if didExit { window.recordExit() }
            if samples?.isEmpty == false { records[path]?.exited = false }
            if didExit || records[path]?.exited == true {
                // Old restarts alone must not resurrect an incident after exit.
                event.restarts = 0
            }
            if !event.tags.isEmpty {
                let related = restricted.contains(path) || event.retries > 0
                var record = records[path] ?? HealthRecord(peak:event,active:true,last:t,related:related)
                record.merge(event,at:t,related:related)
                records[path] = record
            } else { records[path]?.active = false; records[path]?.current = nil }
            if didExit {
                records[path]?.current = nil
                records[path]?.active = false
                records[path]?.exited = true
            }
            if paths.contains(path) || window.interested || records[path] != nil { windows[path] = window } else { windows[path] = nil }
        }
        records = records.filter { (0..<600).contains(t-$0.value.last) }
        if records.count > 64 {
            for old in records.values.sorted(by:{$0.last > $1.last}).dropFirst(64) { records[old.id] = nil }
        }
    }
}
