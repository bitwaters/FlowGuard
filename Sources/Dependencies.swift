import AppKit
import Foundation

struct CallerEvidence:Equatable {
    let ownerID:String
    let chain:[String]
    var foreground:Bool
    var terminal:Bool
    var title:String { chain.first ?? "未知应用" }
    var detail:String { chain.joined(separator:" → ") }
}

struct ObservedCall {
    let path:String
    let pid:Int32
    let began:Date
    var sampled:Date
    let caller:CallerEvidence?
    var ended:Date? = nil
    var appRoot:String? {
        guard let range = path.range(of:"/Contents/MacOS/",options:.backwards) else { return nil }
        let root = String(path[..<range.lowerBound])
        return root.hasSuffix(".app") || root.hasSuffix(".xpc") ? root : nil
    }
    func covers(_ time:Date) -> Bool {
        // Retention is independent of the lifetime of the process. A late
        // log may match an old lifetime, never a new use of the PID.
        guard began <= time, time <= sampled + 1.6 else { return false }
        if let ended { return time <= ended }
        return true
    }
}

enum Attribution:Equatable {
    case linked(CallerEvidence), ambiguous
    var caller:CallerEvidence? { if case .linked(let c) = self { return c }; return nil }
    static func candidates(_ list:[ObservedCall],path:String,at when:Date) -> [ObservedCall] {
        let bundle = path.hasSuffix(".app") || path.hasSuffix(".xpc")
        return list.filter {
            guard $0.covers(when) else { return false }
            return $0.path == path || (bundle && ($0.path as NSString).deletingLastPathComponent == path + "/Contents/MacOS")
        }
    }
    static func match(_ list:[ObservedCall],path:String,at when:Date) -> Attribution? {
        resolve(candidates(list,path:path,at:when),at:when)
    }
    static func resolve(_ matches:[ObservedCall],at when:Date) -> Attribution? {
        let owners = Set(matches.compactMap { $0.caller?.ownerID })
        guard !owners.isEmpty else { return nil }
        guard owners.count == 1, !matches.contains(where: { $0.caller == nil }),
              let best = matches.min(by:{ abs($0.sampled.timeIntervalSince(when)) < abs($1.sampled.timeIntervalSince(when)) })?.caller
        else { return .ambiguous }
        return .linked(best)
    }
}

struct ProcessNode {
    let pid:Int32
    let start:UInt64
    let parent:Int32
    let app:Program
    static func read(_ pid:Int32) -> Self? {
        guard pid > 1 else { return nil }
        let (app,start) = NetReader.path(pid,"")
        var uid:UInt32 = 0, parent:Int32 = 0
        guard app.identifiable, start != 0, fg_owner(pid,start,&uid,&parent) != 0, uid == getuid() else { return nil }
        return Self(pid:pid,start:start,parent:parent,app:app)
    }
    func ancestor(foreground:String?,lookup:(Int32)->ProcessNode?) -> CallerEvidence? {
        var cursor = self
        var seen = Set([pid])
        var hops = [app.name]
        for _ in 0..<10 {
            guard cursor.parent > 1, seen.insert(cursor.parent).inserted,
                  let parent = lookup(cursor.parent), parent.pid == cursor.parent,
                  parent.start <= cursor.start, parent.start != 0 else { return nil }
            if let bundle = parent.app.bundle {
                let owner = parent.app.ownerName
                if parent.app.name != owner && !parent.app.isMain { hops.append(parent.app.name) }
                hops.append(owner)
                return CallerEvidence(ownerID:bundle,chain:Array(hops.reversed()),
                                      foreground:bundle == foreground,terminal:parent.app.path == TerminalScope.executable)
            }
            hops.append(parent.app.name)
            cursor = parent
        }
        return nil
    }
}

extension BlockTimeline {
    func peers(for row:BlockEntry, traceOnly:Bool) -> [BlockEntry] {
        guard let owner = row.attribution?.caller?.ownerID else { return [] }
        return (traceOnly ? (trace?.rows ?? [:]) : groups).values.filter {
            $0.path != row.path && $0.attribution?.caller?.ownerID == owner &&
                abs(row.time.timeIntervalSince($0.time)) <= 12
        }.sorted { $0.time > $1.time }
    }
}

@MainActor extension Model {
    func originSummary(_ item:KnownService) -> String? {
        guard let caller = assistant.rows.values.first(where:{item.recognizes($0.path)})?.attribution?.caller else { return nil }
        return "可能来自 " + caller.title + " · " + item.impact
    }
    func sampleCallers() {
        guard startServices, monitoring, stream != nil else { return }
        if correlation == nil {
            correlation = DependencySampler { [weak stream] in stream?.requestHints() }
        }
        correlation?.configure(services,foreground:NSWorkspace.shared.frontmostApplication?.bundleURL?.path,
                               rapid:false)
    }
}
