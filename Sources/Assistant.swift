import Foundation

// The stream has one bounded accumulator. Nothing from the log is persisted.
// Only blocked events and matching denial decisions are requested. Drop the endpoint in
// Reader.accept before crossing to the UI thread. No command lines are read.
final class LogReader: @unchecked Sendable {
    private let lock = NSLock()
    private var reader = DenialReport.Reader(live:true)
    private let task = Process()
    private let pipe = Pipe()
    private var dead = false
    func start(hints:Bool,countsOnly:Bool = false) throws {
        reader.countsOnly = countsOnly
        task.executableURL = URL(fileURLWithPath:"/usr/bin/log")
        task.arguments = ["stream","--style","ndjson"] + (hints ? ["--level","debug"] : []) +
            ["--predicate",hints ? DenialReport.livePredicate : DenialReport.predicate]
        task.environment = ["LC_ALL":"C","PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        DispatchQueue.global(qos:.utility).async { [weak self,pipe] in
            while true {
                let data = pipe.fileHandleForReading.availableData
                guard !data.isEmpty, let self else { break }
                self.receive(data)
            }
            self?.finish()
        }
    }
    private func receive(_ data:Data) {
        lock.lock(); defer { lock.unlock() }
        reader.feed(data)
    }
    private func finish() {
        lock.lock(); defer { lock.unlock() }
        dead = true
    }
    func drain() -> DenialReport {
        lock.lock(); defer { lock.unlock() }
        var report = reader.drainLive()
        report.failure = dead
        return report
    }
    func stop() { if task.isRunning { task.terminate() } }
    deinit { stop() }
}

// Default events stay connected. A brief secondary reader can supply PID
// hints only for events also present in the primary stream. Never count twice.
final class BlockStream:@unchecked Sendable {
    private let primary = LogReader()
    private let queue = DispatchQueue(label:"FlowGuard.decisions",qos:.utility)
    private var detail:LogReader?
    private var nextWindow:TimeInterval = 0
    private var closed = false
    private var hints = [Denial.EventToken:Int32]()
    private var waiting = [Denial]()
    func start(countsOnly:Bool = false) throws { try primary.start(hints:false,countsOnly:countsOnly) }
    func requestHints() {
        queue.async { [weak self] in
            guard let self, !self.closed, self.detail == nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= self.nextWindow else { return }
            self.nextWindow = now + 15
            let tap = LogReader()
            guard (try? tap.start(hints:true)) != nil else { return }
            self.detail = tap
            self.queue.asyncAfter(deadline:.now() + .seconds(2)) { [weak self] in
                self?.collect()
                self?.detail?.stop()
                self?.detail = nil
            }
        }
    }
    private func collect() {
        guard let data = detail?.drain() else { return }
        for event in data.entries {
            guard let key = event.token, let pid = event.sourcePID else { continue }
            if hints.count >= 2048 { hints.removeAll(keepingCapacity:true) }
            hints[key] = pid
        }
    }
    func drain() -> DenialReport {
        var batch = primary.drain()
        return queue.sync {
            guard !closed else { return DenialReport() }
            collect()
            if detail == nil && hints.isEmpty && waiting.isEmpty { return batch }
            let now = Date()
            let all = waiting + batch.entries
            waiting.removeAll(keepingCapacity:true)
            batch.entries.removeAll(keepingCapacity:true)
            for var d in all {
                if let token = d.token, let pid = hints.removeValue(forKey:token) {
                    d.sourcePID = pid
                } else if detail != nil, !batch.failure, let t = d.occurred, t <= now,
                          now.timeIntervalSince(t) < 0.08, waiting.count < 512 {
                    waiting.append(d)
                    continue
                }
                batch.entries.append(d)
            }
            hints = hints.filter { abs(now.timeIntervalSince($0.key.instant)) < 2 }
            return batch
        }
    }
    func stop() {
        primary.stop()
        queue.sync {
            closed = true
            detail?.stop(); detail = nil
            waiting.removeAll(); hints.removeAll()
        }
    }
}

struct BlockEntry:Identifiable {
    let path:String
    var attribution:Attribution? = nil
    var time:Date
    var count:Int
    var candidates:[String] = []
    var id:String {
        if let owner = attribution?.caller?.ownerID { return path + "\u{0}" + owner }
        return attribution == .ambiguous ? path + "\u{0}?" : path
    }
    var origin:String {
        if let c = attribution?.caller { return "高可信 · " + c.title }
        if attribution == .ambiguous { return candidates.count > 1 ? "多个可能来源" : "来源有冲突" }
        if let app = owner { return "可能关联 · " + app }
        return "来源未知"
    }
    var name:String { (path as NSString).lastPathComponent }
    var owner:String? { Program(path:path,name:name).bundle.map { URL(fileURLWithPath:$0).deletingPathExtension().lastPathComponent } }
}

struct BlockTrace {
    var kind:ActivityKind?
    var started:Date
    var end:Date
    var rows = [String:BlockEntry]()
    var retry:KnownService? = nil
    var transferred = false
    var partial = false
    var active:Bool { end > Date() }
}

struct BlockTimeline {
    var rows = [String:BlockEntry]()
    // Keep a separate bounded history for each (executable, caller).
    // rows always points to the most recent evidence for a grant dialog.
    var groups = [String:BlockEntry]()
    var dismissed = Set<String>()
    var lastNotice = [String:Date]()
    var highlight:String?
    var trace:BlockTrace?
    var partial = false
    static let capacity = 160
    static func add(_ denial:Denial, to entries:inout [String:BlockEntry], now:Date, grouped:Bool = false) {
        let path = denial.path
        var entry = BlockEntry(path:path,attribution:denial.attribution,time:denial.occurred ?? now,count:denial.count,candidates:denial.candidates)
        let key = grouped ? entry.id : path
        if let old = entries[key] {
            let count = entry.count + old.count
            if entry.time < old.time { entry = old }
            entry.count = count
        } else if entries.count >= capacity, let oldest = entries.min(by:{$0.value.time < $1.value.time}) {
            entries.removeValue(forKey:oldest.key)
        }
        entries[key] = entry
    }
    mutating func ingest(_ batch:DenialReport,now:Date) {
        partial = partial || batch.incomplete
        if let t = trace, t.end >= now && (batch.incomplete || batch.failure) { trace?.partial = true }
        for d in batch.entries {
            if rows.count >= Self.capacity && rows[d.path] == nil { partial = true }
            Self.add(d,to:&rows,now:now)
            if groups.count >= Self.capacity && groups[rows[d.path]?.id ?? ""] == nil { partial = true }
            Self.add(d,to:&groups,now:now,grouped:true)
            if var t = trace, t.started <= (d.occurred ?? now), t.end >= (d.occurred ?? now) {
                if t.rows.count >= Self.capacity && t.rows[d.path] == nil { t.partial = true }
                Self.add(d,to:&t.rows,now:now)
                trace = t
            }
        }
    }
    mutating func dismiss(_ path:String) {
        dismissed.insert(path)
        if highlight == path { highlight = nil }
    }
    // Coalesce repeated attempts. Immediate retries cannot repeatedly interrupt the user.
    mutating func next(_ services:[KnownService], allowed:Set<String>,now:Date) -> KnownService? {
        func weight(_ s:KnownService) -> Int {
            let active = rows.values.contains { s.recognizes($0.path) && $0.attribution?.caller?.foreground == true }
            return s.kind.priority + (active ? 5 : 0)
        }
        let candidates = services.filter { service in
            guard !service.builtin, service.kind.priority > 0,
                  !allowed.contains(service.key),!dismissed.contains(service.id),
                  now.timeIntervalSince(lastNotice[service.id] ?? .distantPast) >= 300,
                  let event = rows.values.first(where:{service.recognizes($0.path)}) else { return false }
            return now.timeIntervalSince(event.time) <= 15 && event.time > (lastNotice[service.id] ?? .distantPast)
        }.sorted { weight($0) > weight($1) }
        guard let item = candidates.first else { return nil }
        if let owner = rows[item.id]?.attribution?.caller?.ownerID,
           let showing = highlight, let previous = rows[showing],
           previous.attribution?.caller?.ownerID == owner,
           now.timeIntervalSince(lastNotice[showing] ?? .distantPast) < 12 {
            lastNotice[item.id] = now
            return nil
        }
        if let current = highlight, let showing = services.first(where:{$0.id == current}),
           now.timeIntervalSince(lastNotice[current] ?? .distantPast) < 12,
           weight(showing) >= weight(item) { return nil }
        lastNotice[item.id] = now; highlight = item.id
        return item
    }
}

@MainActor extension Model {
    var monitoring:Bool { managing && !offline && firewall.enabled && firewall.passiveDeny }
    var featuredService:KnownService? {
        guard alertsOn, monitoring, let id = assistant.highlight, let item = services.first(where:{$0.id == id}), !serviceOn(item) else { return nil }
        return item
    }
    func announceIfNeeded() {
        guard alertsOn, monitoring, !wizard, !syncing, !setupDialog else { return }
        var next = assistant
        let service = next.next(services,allowed:Set(ledger.pinnedIdentities?.values.map{$0} ?? []),now:Date())
        if next.lastNotice != assistant.lastNotice { assistant = next }
        guard let service else { return }
        if tab == .blocks && editorInFront() {
            if focusBlock == nil { focusBlock = assistant.rows.values.first(where:{service.recognizes($0.path)})?.id }
        } else if !editorInFront() { assistantPopup?(service) }
        statusUpdate?(menuSpeed)
    }
    func stopAssistant(clear:Bool = true) {
        stream?.stop(); stream = nil
        correlation = nil; retest = nil; checks = NetworkChecks(); dnsRequest = nil
        assistantPopup?(nil)
        if clear { assistant = BlockTimeline(); focusBlock = nil; streamFailed = false; restartStreamAt = .distantPast }
    }
    func assistantTick() {
        guard startServices else { return }
        let onlyCounts = freeActive && firewall.enabled && firewall.passiveAllow
        guard monitoring || onlyCounts else {
            if stream != nil || streamFailed || !assistant.rows.isEmpty || assistant.trace != nil || retest != nil { stopAssistant() }
            return
        }
        let now = Date()
        if stream == nil && now >= restartStreamAt {
            let incoming = BlockStream()
            do {
                try incoming.start(countsOnly:onlyCounts)
                stream = incoming
                if streamFailed { streamFailed = false }
            } catch { streamFailed = true; restartStreamAt = now.addingTimeInterval(20) }
        }
        if onlyCounts {
            if let batch = stream?.drain() {
                acceptBlocks(batch,at:now)
                if batch.failure {
                    stopAssistant(clear:false); streamFailed = true
                    restartStreamAt = now.addingTimeInterval(20)
                }
            }
            return
        }
        sampleCallers()
        if now >= nextToolScan && !syncing { scanServices() }
        if var batch = stream?.drain(), !batch.entries.isEmpty || !batch.frequencies.isEmpty || batch.failure || batch.incomplete {
            acceptBlocks(batch,at:now)
            var calls = [String:[ObservedCall]]()
            for call in correlation?.snapshot() ?? [] {
                calls[call.path,default:[]].append(call)
                if let root = call.appRoot { calls[root,default:[]].append(call) }
            }
            for i in batch.entries.indices {
                let path = batch.entries[i].path
                batch.entries[i].associate(calls[path] ?? [])
            }
            if batch.entries.contains(where:{$0.attribution == .ambiguous}) { stream?.requestHints() }
            var updated = assistant
            updated.ingest(batch,now:now)
            receiveTimeline(updated)
            if now >= nextNewToolCheck && batch.entries.contains(where:{ d in
                ExternalTools.candidate(d.path) && !services.contains(where:{$0.recognizes(d.path)})
            }) {
                nextNewToolCheck = now.addingTimeInterval(10)
                scanServices()
            }
            if batch.failure {
                stopAssistant(clear:false); streamFailed = true
                restartStreamAt = now.addingTimeInterval(20)
            } else { announceIfNeeded() }
        }
        if let target = retest {
            if target.expires <= now || target.expected != ledger.selection || !syncError.isEmpty { retest = nil }
            else if rulesConfirmed, serviceOn(target.service), stream != nil {
                retest = nil
                assistant.trace = BlockTrace(kind:target.service.kind,started:now,end:now.addingTimeInterval(30),retry:target.service)
                refreshChecks()
                sampleCallers()
            }
        }
        if let t = assistant.trace, now.timeIntervalSince(t.end) < 2 { objectWillChange.send() }
        if let item = assistant.trace?.retry, !serviceOn(item) {
            assistant.trace = nil
        }
        if let id = assistant.highlight, featuredService == nil || now.timeIntervalSince(assistant.lastNotice[id] ?? .distantPast) > 120 {
            assistant.highlight = nil; assistantPopup?(nil)
        }
    }
    func startTrace(_ kind:ActivityKind?) {
        guard monitoring, stream != nil, !streamFailed else { return }
        assistantTick() // don't attribute already queued attempts to this test
        let now = Date()
        assistant.trace = BlockTrace(kind:kind,started:now,end:now.addingTimeInterval(30))
        refreshChecks()
        sampleCallers()
        scanServices()
        inspect()
    }
    func viewBlock(_ service:KnownService? = nil) {
        guard managing else { return }
        if let target = service ?? featuredService {
            focusBlock = assistant.rows.values.first(where:{target.recognizes($0.path)})?.id
            assistant.highlight = nil
        }
        assistantPopup?(nil)
        switchTo(.blocks); diagnosticPane = 1
    }
    func dismissReminder(_ service:KnownService) {
        assistant.dismiss(service.id); assistantPopup?(nil); statusUpdate?(menuSpeed)
    }
}
