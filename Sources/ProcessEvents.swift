import Foundation
import Darwin

// All monitor state except the published snapshot lives on one serial queue.
// No process arguments, environment, network destinations or disk cache.
final class DependencySampler:@unchecked Sendable {
    private struct Watch {
        let start:UInt64
        let source:DispatchSourceProcess
    }
    private struct Stamp:Equatable {
        let start:UInt64
        let parent:Int32
        let name:String
    }
    private let queue = DispatchQueue(label:"FlowGuard.callers",qos:.utility)
    private var watches = [Int32:Watch]()
    private var inventory = [Int32:Stamp]()
    private var live = [Int32:ObservedCall]()
    private var retired = [ObservedCall]()
    private var rows = [fg_process_name](repeating:fg_process_name(),count:4096)
    private var timer:DispatchSourceTimer?
    private var foreground:String?
    private var names = Set<String>()
    private var following = Set<Int32>()
    private var childIDs = [Int32](repeating:0,count:128)
    private var firstSeen = [Int32:Date]()
    private var lastScan:TimeInterval = 0
    private let lock = NSLock()
    private var published = [ObservedCall]()
    private let launchers:Set<String> = ["sh","zsh","bash","fish","dash","git","xcrun","env","python","python3","Python","node","ruby","perl","make","npm","osascript"]
    private var uptime:TimeInterval { ProcessInfo.processInfo.systemUptime }

    private let overlap:@Sendable () -> Void
    private let startedAt = Date()
    init(overlap:@escaping @Sendable () -> Void = {}) {
        self.overlap = overlap
        let t = DispatchSource.makeTimerSource(queue:queue)
        timer = t
        t.setEventHandler { [weak self] in self?.scan() }
        t.schedule(deadline:.now(),repeating:.milliseconds(600),leeway:.milliseconds(50))
        t.resume()
    }
    deinit {
        timer?.cancel()
        for w in watches.values { w.source.cancel() }
    }
    func configure(_ services:[KnownService],foreground:String?,rapid:Bool) {
        let keys = Set((services.map { $0.program.name } + Array(ExternalTools.tools.keys) +
            ["git","git-remote-https","Python","com.apple.WebKit.Networking","storeaccountd","appstored","cloudphotod","bird"]).map { String($0.prefix(15)) })
        queue.async { [weak self] in
            guard let self else { return }
            let changed = self.names != keys || self.foreground != foreground
            self.foreground = foreground
            self.names = keys
            if changed || rapid { self.scan() }
        }
    }
    func snapshot() -> [ObservedCall] {
        lock.lock(); defer { lock.unlock() }
        return published
    }
    func wake() {
        queue.async { [weak self] in
            guard let self, self.uptime - self.lastScan > 0.20 else { return }
            self.scan()
        }
    }
    private func publish(_ now:Date) {
        retired.removeAll { now.timeIntervalSince($0.ended ?? $0.sampled) > 60 }
        if retired.count > 1024 { retired.removeFirst(retired.count - 1024) }
        let copy = retired + Array(live.values)
        lock.lock(); published = copy; lock.unlock()
    }
    private func retire(_ pid:Int32,at now:Date) {
        if var call = live.removeValue(forKey:pid) {
            call.ended = now
            retired.append(call)
        }
    }
    private func forget(_ pid:Int32,at now:Date) {
        watches.removeValue(forKey:pid)?.source.cancel()
        inventory.removeValue(forKey:pid)
        firstSeen.removeValue(forKey:pid)
        retire(pid,at:now)
    }
    private func arm(_ node:ProcessNode) {
        let pid = node.pid, start = node.start
        guard watches[pid] == nil, watches.count < 256, pid != getpid() else { return }
        let source = DispatchSource.makeProcessSource(identifier:pid,eventMask:[.fork,.exec,.exit],queue:queue)
        source.setEventHandler { [weak self] in
            guard let self, let current = self.watches[pid], current.start == start else { return }
            let events = current.source.data
            if events.contains(.exit) {
                let now = Date()
                self.forget(pid,at:now)
                self.publish(now)
                return
            }
            if events.contains(.exec) {
                self.inventory.removeValue(forKey:pid)
                self.retire(pid,at:Date())
                self.firstSeen[pid] = Date()
                self.inspect(pid,at:Date())
                self.publish(Date())
            }
            if events.contains(.fork) { self.children(of:pid,start:start) }
        }
        watches[pid] = Watch(start:start,source:source)
        source.resume()
    }

    // A fork notification does not identify the child. Check only the
    // notifying parent's children now, then again across the fork/exec gap.
    // A busy parent may have just one outstanding pair of follow-ups.
    private func children(of pid:Int32,start:UInt64) {
        guard watches[pid]?.start == start else { return }
        sampleChildren(pid)
        guard following.count < 32, following.insert(pid).inserted else { return }
        queue.asyncAfter(deadline:.now() + .milliseconds(1)) { [weak self] in
            guard let self, self.watches[pid]?.start == start else { return }
            self.sampleChildren(pid)
        }
        queue.asyncAfter(deadline:.now() + .milliseconds(40)) { [weak self] in
            guard let self else { return }
            self.following.remove(pid)
            if self.watches[pid]?.start == start { self.sampleChildren(pid) }
        }
    }
    private func sampleChildren(_ pid:Int32) {
        let now = Date()
        let n = childIDs.withUnsafeMutableBytes { proc_listchildpids(pid,$0.baseAddress,Int32($0.count)) }
        guard n > 0 else { return }
        var changed = false
        for i in 0..<min(Int(n),childIDs.count) {
            let child = childIDs[i]
            guard child > 1, child != getpid(), inventory[child] == nil else { continue }
            if inspect(child,at:now,expectedParent:pid) { changed = true }
        }
        if changed { publish(now) }
    }

    @discardableResult
    private func inspect(_ pid:Int32,at time:Date,expectedParent:Int32? = nil,stamp:Stamp? = nil) -> Bool {
        guard let node = ProcessNode.read(pid),
              expectedParent == nil || node.parent == expectedParent else { return false }
        if let stamp {
            guard node.start == stamp.start, node.parent == stamp.parent else { return false }
            inventory[pid] = stamp
        }
        if let old = watches[pid], old.start != node.start {
            forget(pid,at:time)
        }
        let name = node.app.name
        let tool = names.contains(String(name.prefix(15))) || KnownService.possibleKind(node.app.id) != nil
        let bundled = node.app.bundle != nil
        // Watch intermediate shells and newly forked processes before exec.
        if tool || launchers.contains(name) || bundled || expectedParent != nil { arm(node) }
        if let old = live[pid] {
            if old.path == node.app.id && old.began == Date(timeIntervalSince1970:Double(node.start)/1_000_000) {
                live[pid]?.sampled = time
                return false
            }
            retire(pid,at:time)
        }
        guard (tool || bundled && !node.app.isMain), live.count < 256 else { return false }
        let caller = node.ancestor(foreground:foreground,lookup:ProcessNode.read)
        guard let current = ProcessNode.read(pid), current.start == node.start, current.app == node.app,
              current.parent == node.parent else { return false }
        let born = Date(timeIntervalSince1970:Double(node.start)/1_000_000)
        // Before exec a forked child still has its parent's executable.
        // That transient copy must not consume the limited PID-hint window
        // for a later, genuinely competing network client.
        if tool, born > startedAt, let caller,
           Self.needsHint(client:node.app, parentPath:live[node.parent]?.path,
                          owner:caller.ownerID, existing:live.values) { overlap() }
        live[pid] = ObservedCall(path:node.app.id,pid:pid,began:max(born,firstSeen[pid] ?? born),sampled:time,caller:caller)
        return true
    }
    static func needsHint<S:Sequence>(client:Program,parentPath:String?,owner:String,existing:S) -> Bool
        where S.Element == ObservedCall {
        guard parentPath != client.path, KnownService.possibleKind(client.path) != nil else { return false }
        return existing.contains { $0.path == client.path && $0.caller?.ownerID != owner }
    }
    private func scan() {
        guard !names.isEmpty else { return }
        lastScan = uptime
        let count = Int(fg_names(&rows,Int32(rows.count)))
        guard count > 0 else { return }
        let now = Date()
        var present = Set<Int32>()
        present.reserveCapacity(count)
        for i in 0..<count {
            let pid = rows[i].pid
            guard pid != getpid() else { continue }
            present.insert(pid)
            let name = withUnsafeBytes(of:&rows[i].name) {
                String(decoding:$0.prefix(15).prefix(while:{$0 != 0}),as:UTF8.self)
            }
            let stamp = Stamp(start:rows[i].start,parent:rows[i].parent,name:name)
            if inventory[pid] == stamp {
                if live[pid] != nil { live[pid]?.sampled = now }
                continue
            }
            if let old = inventory[pid] {
                forget(pid,at:now)
                if old.start == stamp.start { firstSeen[pid] = now }
            }
            inspect(pid,at:now,stamp:stamp)
        }
        for pid in inventory.keys where !present.contains(pid) { forget(pid,at:now) }
        for pid in watches.keys where !present.contains(pid) { forget(pid,at:now) }
        for pid in live.keys where !present.contains(pid) { forget(pid,at:now) }
        publish(now)
    }
}
