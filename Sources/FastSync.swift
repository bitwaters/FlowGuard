import Foundation
import Darwin

// Process-local, bounded cache. Never reuse a path-only identity, a failed
// signature check or a result obtained while an application was updating.
struct ExecutableRevision: Equatable {
    private let resolved:String
    private let metadata:[Int64]
    init?(_ path:String) {
        let url = URL(fileURLWithPath:path).resolvingSymlinksInPath()
        resolved = url.path
        var paths = [resolved]
        if let r = resolved.range(of:".app/Contents/",options:.backwards) {
            let contents = String(resolved[..<r.upperBound])
            paths += [contents + "Info.plist",contents + "_CodeSignature/CodeResources"]
        }
        var serial = [Int64]()
        for file in paths {
            var s = stat()
            guard lstat(file,&s) == 0, (s.st_mode & S_IFMT) == S_IFREG else { return nil }
            serial.append(contentsOf:[Int64(s.st_dev),Int64(bitPattern:s.st_ino),s.st_size,
                Int64(s.st_mtimespec.tv_sec),Int64(s.st_mtimespec.tv_nsec),
                Int64(s.st_ctimespec.tv_sec),Int64(s.st_ctimespec.tv_nsec)])
        }
        metadata = serial
    }
}

final class VerifiedExecutables: @unchecked Sendable {
    static let shared = VerifiedExecutables()
    private let lock = NSCondition()
    private var cache = [String:(ExecutableRevision,Identity,TimeInterval)]()
    private var inFlight = Set<String>()
    private let check:(String)throws->Identity?
    private let clock:() -> TimeInterval
    init(clock:@escaping ()->TimeInterval = { ProcessInfo.processInfo.systemUptime },
         check:@escaping (String)throws->Identity? = Identity.read) {
        self.check = check
        self.clock = clock
    }
    func read(_ path:String) throws -> Identity? { try read(path,lead:0) }

    // A refresh does not extend the lifetime of the previously verified entry.
    // A foreground read can still use it up to its original deadline.
    func refresh(_ path:String) throws -> Identity? { try read(path,lead:22) }

    // Never dispatch unbounded work for a large allowlist. The underlying
    // cache coalesces a foreground and a periodic verification of the same path.
    func inspect(_ selection:RuleSelection, renewing:Bool) -> String? {
        // Start large binaries on different workers first to avoid a
        // single lane serializing all expensive checks after a cold start.
        let paths = selection.apps.keys.map { path -> (String,Int64) in
            var s = stat()
            return (path, lstat(path,&s) == 0 ? s.st_size : 0)
        }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }.map { $0.0 }
        let workers = min(4, paths.count)
        if workers == 0 { return nil }
        let mutex = NSLock()
        var failures = Set<String>()
        DispatchQueue.concurrentPerform(iterations:workers) { start in
            for index in stride(from:start,to:paths.count,by:workers) {
                let path = paths[index]
                do {
                    let info = try self.read(path,lead:renewing ? 22 : 0)
                    if (info?.key ?? LuLuPath.fallback(path)) == selection.pins[path] { continue }
                } catch { /* Report a failed signature check as an identity change. */ }
                mutex.lock(); failures.insert(path); mutex.unlock()
            }
        }
        guard let failed = paths.first(where:failures.contains), let app = selection.apps[failed] else { return nil }
        return "「\(app.name)」的身份已变化或无法核实。请检查应用并重新选择。"
    }

    private func read(_ path:String,lead:TimeInterval) throws -> Identity? {
        while true {
            guard let stamp = ExecutableRevision(path) else {
                lock.lock(); cache[path] = nil; lock.unlock()
                return try check(path)
            }
            lock.lock()
            if let (old,value,expires) = cache[path], old == stamp, clock() + lead < expires {
                lock.unlock()
                return value
            }
            if inFlight.contains(path) {
                lock.wait()
                lock.unlock()
                continue // re-stat after waking, since the app may have been replaced
            }
            inFlight.insert(path)
            lock.unlock()
            var entry:(ExecutableRevision,Identity,TimeInterval)?
            defer {
                lock.lock()
                if cache.count >= 512 && cache[path] == nil { cache.removeAll(keepingCapacity:true) }
                cache[path] = entry  // a negative check also invalidates the old result
                inFlight.remove(path)
                lock.broadcast()
                lock.unlock()
            }
            let verified = try check(path)
            guard ExecutableRevision(path) == stamp else {
                throw FlowError.issue("应用正在更新，请稍后重新核对签名。")
            }
            if let value = verified, value.signatureStatus == 0, value.key != nil {
                entry = (stamp,value,clock() + 45)
            }
            return verified
        }
    }
}

struct ImportTiming {
    let window:TimeInterval
    let selection:TimeInterval
    let readback:TimeInterval
    var summary:String {
        String(format:"窗口 %.2f 秒 · 选取 %.2f 秒 · 提交及回读 %.2f 秒",window,selection,readback)
    }
}

struct SyncTiming {
    var stages:ImportTiming?
    let requested:TimeInterval
    var ready:TimeInterval?
    var confirmed:TimeInterval?
    static var now:TimeInterval { ProcessInfo.processInfo.systemUptime }
    var summary:String {
        guard let a = ready, let b = confirmed else { return "等待回读" }
        return String(format:"合计 %.2f 秒 · 准备 %.2f 秒 · 导入及核对 %.2f 秒", b-requested,a-requested,b-a)
    }
}

extension Policy {
    static func retainingUnchanged(_ fresh:SetOfRules, previous:SetOfRules?) -> SetOfRules {
        guard let old = previous else { return fresh }
        var result = fresh
        for (key,items) in fresh {
            guard let prior = old[key], prior.first?.name == items.first?.name,
                  compare([key:items],[key:prior],sameRevision:false) else { continue }
            result[key] = prior
        }
        return result
    }
}
