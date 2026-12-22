import Foundation
import SwiftUI

struct DiagnosticRequest:Identifiable {
    let id = UUID()
    var program:Program?
}

struct Denial:Identifiable,Equatable {
    let path:String
    var count:Int
    var last:String
    var occurred:Date? = nil
    var attribution:Attribution? = nil
    var candidates:[String] = []
    // Optional LuLu hint, discarded after association. Never a grant identity.
    var sourcePID:Int32? = nil
    var token:EventToken? = nil
    struct EventToken:Hashable {
        let writer:Int
        let thread:UInt64
        let instant:Date
        let path:String
    }
    mutating func associate(_ calls:[ObservedCall]) {
        guard let occurred else { return }
        var found = Attribution.candidates(calls,path:path,at:occurred)
        if let pid = sourcePID {
            found.removeAll { $0.pid != pid }
        }
        sourcePID = nil; token = nil
        attribution = Attribution.resolve(found,at:occurred)
        if attribution == .ambiguous {
            candidates = Array(Set(found.compactMap { $0.caller?.title })).sorted().prefix(5).map { $0 }
        }
    }
    var id:String { path }
    var title:String {
        let file = URL(fileURLWithPath:path)
        if path == KnownService.gitPath { return "Git 仓库传输 · git-remote-http" }
        if matchesWebKit { return "网页网络服务 · WebKit" }
        return file.lastPathComponent
    }
    var matchesWebKit:Bool {
        let name = (path as NSString).lastPathComponent
        return path.hasPrefix("/System/") && (name == NetworkComponents.web || name == NetworkComponents.web + ".xpc")
    }
    func contains(_ p:Program) -> Bool {
        path == p.path || (path.hasSuffix(".app") || path.hasSuffix(".xpc")) && p.path.hasPrefix(path + "/Contents/MacOS/")
    }
    func relates(to p:Program, safari:Bool) -> Bool {
        contains(p) || path == p.ownerID || path.hasPrefix(p.ownerID + "/Contents/") || (safari && matchesWebKit)
    }
}

struct DenialReport {
    var entries:[Denial] = []
    var frequencies = [String:Int]()
    var incomplete = false
    var failure = false
    static let origin = #"process == "com.objective-see.lulu.extension" AND subsystem == "com.objective-see.lulu""#
    static let predicate = origin + #" AND eventMessage BEGINSWITH "blocked ""#
    static let livePredicate = origin + #" AND (eventMessage BEGINSWITH "blocked " OR (eventMessage BEGINSWITH "found matching rule for " AND eventMessage CONTAINS ", action: 0,") OR eventMessage BEGINSWITH "passive mode: action is 'block', so blocking ")"#
    static let maxBytes = 48 * 1024 * 1024
    struct Reader {
        var rows = [String:Denial]()
        // The live reader must preserve individual timestamps until each
        // denial has been attributed. On-demand historical reports aggregate.
        var live = false
        private struct Decision {
            let pid:Int32
            let name:String
            let at:Date
        }
        private struct ThreadKey:Hashable {
            let writer:Int
            let thread:UInt64
        }
        private var decisions = [ThreadKey:Decision]()
        init(live:Bool = false) { self.live = live }
        // LuLu 4.6 can emit a decision before the default "blocked" log.
        // Match on extension instance, thread, order, name and a tight time
        // bound. The outer log PID belongs to LuLu, never the blocked client.
        private mutating func consumeDecision(_ message:String,_ metadata:LogEvent,at time:Date?) -> Decision? {
            guard live, let time, let writer = metadata.processID, writer > 0,
                  let thread = metadata.threadID, thread > 0 else { return nil }
            let key = ThreadKey(writer:writer,thread:thread)
            let prior = decisions.removeValue(forKey:key)
            if message.hasPrefix("blocked ") {
                guard let prior, (0...0.005).contains(time.timeIntervalSince(prior.at)) else { return nil }
                return prior
            }
            let rule = "found matching rule for "
            let passive = "passive mode: action is 'block', so blocking "
            guard let prefix = [rule,passive].first(where:{message.hasPrefix($0)}) else { return nil }
            let tail = message.dropFirst(prefix.count)
            guard let slash = tail.firstIndex(of:"/"), let pid = Int32(tail[..<slash]), pid > 1 else { return nil }
            var name = tail[tail.index(after:slash)...]
            if prefix == rule {
                guard let marker = name.range(of:": RULE: "), name.contains(", action: 0,") else { return nil }
                name = name[..<marker.lowerBound]
            }
            guard !name.isEmpty, name.count <= 255, !name.contains("/") else { return nil }
            if decisions.count >= 64 { decisions.removeAll() }
            decisions[key] = Decision(pid:pid,name:String(name),at:time)
            return nil
        }
        var countsOnly = false
        var counts = [String:Int]()
        var pending = [Denial]()
        mutating func drainLive() -> DenialReport {
            defer { pending.removeAll(keepingCapacity:true); counts.removeAll(keepingCapacity:true); incomplete = false }
            return DenialReport(entries:pending,frequencies:counts,incomplete:incomplete)
        }
        private static let clock:DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier:"en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
            return formatter
        }()
        // DateFormatter is expensive in retry storms and rounds sub-ms
        // fractions. Parse the second once, then restore all six digits.
        private var cachedSecond:String?
        private var baseDate:Date?
        private mutating func timestamp(_ text:String) -> Date? {
            let bytes = text.utf8
            guard bytes.count == 31, bytes[bytes.index(bytes.startIndex,offsetBy:19)] == 46 else {
                return Self.clock.date(from:text)
            }
            let key = String(text.prefix(19)) + ".000000" + text.suffix(5)
            if key != cachedSecond {
                cachedSecond = key
                baseDate = Self.clock.date(from:key)
            }
            var microseconds = 0
            for c in bytes.dropFirst(20).prefix(6) {
                guard c >= 48, c <= 57 else { return nil }
                microseconds = microseconds * 10 + Int(c - 48)
            }
            return baseDate?.addingTimeInterval(Double(microseconds)/1_000_000)
        }
        var incomplete = false
        var skipping = false
        var tail = Data()
        // Decode only the five fields we use, even on machines where LuLu
        // reports hundreds of retries a second.
        private struct LogEvent:Decodable {
            let subsystem:String?
            let eventMessage:String?
            let timestamp:String?
            let processID:Int?
            let threadID:UInt64?
        }
        private let decoder = JSONDecoder()
        mutating func feed(_ data:Data) {
            // Search just the new bytes. Carry only the unfinished line
            // across reads and bound it even if the newline never arrives.
            data.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
                var start = 0
                while start < bytes.count {
                    let p = bytes.baseAddress!.advanced(by:start)
                    let end = memchr(p,10,bytes.count - start)
                    let n = end.map { p.distance(to:$0) } ?? (bytes.count - start)
                    if !skipping {
                        if n + tail.count > 65536 {
                            incomplete = true; skipping = true; tail.removeAll()
                        } else if tail.isEmpty && end != nil {
                            accept(data[(data.startIndex + start)..<(data.startIndex + start + n)])
                        } else {
                            tail.append(p.assumingMemoryBound(to:UInt8.self),count:n)
                            if end != nil { accept(tail); tail.removeAll(keepingCapacity:true) }
                        }
                    }
                    if end != nil { skipping = false }
                    start += n + 1
                }
            }
        }
        mutating func accept(_ line:Data) {
            guard !line.isEmpty, !line.starts(with:"Filtering ".utf8) else { return }
            if line.starts(with:"{\"finished\":".utf8) { return }
            guard let dict = try? decoder.decode(LogEvent.self,from:line) else {
                incomplete = true; return
            }
            guard dict.subsystem == "com.objective-see.lulu",
                  let message = dict.eventMessage else { return }
            let event = countsOnly ? nil : dict.timestamp.flatMap { timestamp($0) }
            let hint = consumeDecision(message,dict,at:event)
            guard message.hasPrefix("blocked ") else { return }
            guard let sep = message.range(of:" -> "), sep.lowerBound >= message.index(message.startIndex,offsetBy:8) else {
                incomplete = true; return
            }
            let path = String(message[..<sep.lowerBound].dropFirst(8))
            guard path.hasPrefix("/"), !path.contains(".."), path.count <= 4096,
                  path.rangeOfCharacter(from:.controlCharacters) == nil,
                  rows.count < 512 || rows[path] != nil else { incomplete = true; return }
            if live {
                if counts.count < 512 || counts[path] != nil {
                    counts[path] = min(1_000_000,(counts[path] ?? 0) + 1)
                } else { incomplete = true }
                if countsOnly { return }
            }
            let time = String((dict.timestamp ?? "").dropFirst(11).prefix(8))
            let old = rows[path]
            if live {
                if pending.count < 1024 {
                    let leaf = (path as NSString).lastPathComponent
                    let name = leaf.hasSuffix(".app") || leaf.hasSuffix(".xpc") ? (leaf as NSString).deletingPathExtension : leaf
                    var denial = Denial(path:path,count:1,last:time,occurred:event,
                                        sourcePID:hint?.name == name ? hint?.pid : nil)
                    if let event, let writer = dict.processID, let thread = dict.threadID {
                        denial.token = Denial.EventToken(writer:writer,thread:thread,instant:event,path:path)
                    }
                    pending.append(denial)
                } else { incomplete = true }
            } else {
                rows[path] = Denial(path:path,count:(old?.count ?? 0)+1,last:time,occurred:event)
            }
        }
        mutating func finish() -> DenialReport {
            if !tail.isEmpty && !skipping { let line = tail; accept(line) }
            return DenialReport(entries:rows.values.sorted { $0.count == $1.count ? $0.path < $1.path : $0.count > $1.count },incomplete:incomplete)
        }
    }
    static func read() -> Self {
        // A busy service can easily generate thousands of denied attempts per minute.
        // Discard each event after aggregating, including all endpoint information.
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/log")
        task.arguments = ["show","--last","1m","--style","ndjson","--predicate",Self.predicate]
        task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
        task.environment = ["LC_ALL":"C", "PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        do { try task.run() } catch { return Self(failure:true) }
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+8,execute:timeout)
        var reader = Reader(), bytes = 0
        while true {
            let data = pipe.fileHandleForReading.availableData
            if data.isEmpty { break }
            bytes += data.count
            if bytes > maxBytes {
                reader.incomplete = true
                if task.isRunning { task.terminate() }
                break
            }
            reader.feed(data)
        }
        try? pipe.fileHandleForReading.close()
        task.waitUntilExit(); timeout.cancel()
        if task.terminationStatus != 0 {
            if reader.rows.isEmpty { return Self(failure:true) }
            reader.incomplete = true
        }
        return reader.finish()
    }
}

struct DiagnosticSheet:View {
    @ObservedObject var m:Model
    let request:DiagnosticRequest
    @State private var report:DenialReport?
    init(m:Model,request:DiagnosticRequest,preview:DenialReport? = nil) {
        self.m = m
        self.request = request
        _report = State(initialValue:preview)
    }
    @State private var scanning = false
    @State private var query = ""
    private var safari:Bool {
        guard let p = request.program else { return true }
        return m.ledger.pinnedIdentities?[p.id] == NetworkComponents.safari ||
            p.bundle == Program.resolve(URL(fileURLWithPath:"/Applications/Safari.app"))?.bundle && p.bundle != nil
    }
    private var rows:[Denial] {
        let isSafari = safari
        return (report?.entries ?? []).filter { row in
            (request.program.map { row.relates(to:$0,safari:isSafari) } ?? true) &&
            (query.isEmpty || row.title.localizedCaseInsensitiveContains(query) || row.path.localizedCaseInsensitiveContains(query))
        }
    }
    private func refresh() {
        guard !scanning else { return }
        scanning = true
        m.inspect()
        Task {
            let result = await Task.detached(priority:.utility) { DenialReport.read() }.value
            report = result; scanning = false
        }
    }
    private func inspect(_ p:Program) {
        m.diagnostics = nil
        m.switchTo(.library)
        m.query = p.ownerName
        if let g = m.groups.first(where:{ $0.id == p.ownerID }), g.hasApp && !m.expanded.contains(g.id) { if m.freeView { m.showDetails(g.id) } else { m.expand(g) } }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("联网诊断",systemImage:"stethoscope").font(.title2.bold()).foregroundStyle(teal)
                Spacer()
                if m.monitoring {
                    Button("按功能排查") { m.diagnostics = nil; m.viewBlock() }
                }
                Button("重新检查") { refresh() }.disabled(scanning)
                Button("完成") { m.diagnostics = nil }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Text(request.program?.ownerName ?? "所有应用").font(.headline).lineLimit(1)
                Spacer()
                Text(m.freeView ? m.freeStatus : m.syncText).chip((m.freeView ? m.freeVerified : m.rulesConfirmed) ? teal : amber)
            }
            if m.freeView {
                if let p = request.program, m.freeSafe {
                    Text(m.freeRule(p,installed:true)?.action == 0 ? "当前规则禁止此程序新建连接。已有连接仍可能传输。" : "未发现此路径的单独禁止规则，请同时检查它使用的组件。").hint()
                }
            } else if !m.rulesConfirmed { Text(m.syncDetail).hint(amber).fixedSize(horizontal:false,vertical:true) }
            if !m.freeView && safari && NetworkComponents.needsWeb(m.ledger) {
                HStack {
                    Label("已选择 Safari，缺少共享网页网络服务。",systemImage:"globe").foregroundStyle(amber)
                    Spacer()
                    Button("查看并放行…") {
                        m.diagnostics = nil
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { m.offerWeb() }
                    }.disabled(m.webService == nil || !m.canEdit)
                }
            }
            if let p = request.program, let group = m.groups.first(where:{ $0.id == p.ownerID }) {
                let missing = m.freeView ? [] : m.plan(for:group)?.suggested.filter { !$0.selected(in:m.ledger) } ?? []
                HStack {
                    Text(missing.isEmpty ? "可检查主程序、联网助手及共享服务。" :
                        "建议检查未勾选的组件 · " + missing.map { $0.program.name }.joined(separator:"、")).hint(missing.isEmpty ? secondaryInk : amber)
                    Spacer()
                    Button("查看组件") { inspect(p) }
                }
            }
            Divider()
            HStack {
                Text("LuLu 最近 1 分钟的拦截记录").font(.headline)
                Spacer()
                TextField("搜索进程",text:$query).frame(width:150)
            }
            Group {
                if scanning { ProgressView("正在本机核对…") }
                else if report?.failure == true {
                    Text("无法读取系统日志或读取超时。可先核对上方规则和应用组件。").hint(amber)
                } else if rows.isEmpty {
                    Text("未读到匹配的记录。日志可能受限，不能据此确认联网成功。").hint()
                } else {
                    ScrollView {
                        LazyVStack(spacing:10) {
                            ForEach(rows) { row in
                                HStack(spacing:12) {
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(row.title).fontWeight(.medium).lineLimit(1)
                                        Text(row.path).hint().lineLimit(1).truncationMode(.middle).help(row.path)
                                    }
                                    Spacer()
                                    Text(row.last).hint()
                                    Text("\(row.count) 次").monospacedDigit().foregroundStyle(amber)
                                    if let known = m.programs.values.first(where:row.contains) {
                                        Button("检查") { inspect(known) }.controlSize(.small)
                                    }
                                }
                                Divider()
                            }
                        }
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            if report?.incomplete == true { Text("记录过多、读取中断或部分内容不可用，仅显示已核实的记录。").hint(amber) }
            Text("拦截次数不代表实际用量。记录可能来自上次同步前或其他配置。共享服务不能唯一定位调用应用。仅在本机按需读取，不保存日志或展示访问地址。")
                .hint().fixedSize(horizontal:false,vertical:true)
        }.padding(24).frame(width:610,height:490).foregroundStyle(ink).background(surface)
        .onAppear {
            guard report == nil else { return }
            if !m.freeView, let p = request.program, let group = m.groups.first(where:{ $0.id == p.ownerID }) { m.prepare(group) }
            refresh()
        }
    }
}
