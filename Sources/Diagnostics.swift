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
    var id:String { path }
    var title:String {
        let file = URL(fileURLWithPath:path)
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
    var incomplete = false
    var failure = false
    static let maxBytes = 48 * 1024 * 1024
    struct Reader {
        var rows = [String:Denial]()
        var incomplete = false
        var tail = Data()
        mutating func feed(_ data:Data) {
            tail.append(data)
            while let eol = tail.firstIndex(of:10) {
                let raw = tail[..<eol]
                if raw.count <= 65536 { accept(raw) } else { incomplete = true }
                tail = tail[tail.index(after:eol)...]
            }
            if tail.count > 65536 { tail.removeAll(); incomplete = true }
        }
        mutating func accept(_ line:Data) {
            guard !line.isEmpty else { return }
            guard let dict = try? JSONSerialization.jsonObject(with:line) as? [String:Any] else {
                incomplete = true; return
            }
            guard dict["subsystem"] as? String == "com.objective-see.lulu",
                  let message = dict["eventMessage"] as? String, message.hasPrefix("blocked ") else { return }
            guard let sep = message.range(of:" -> "), sep.lowerBound >= message.index(message.startIndex,offsetBy:8) else {
                incomplete = true; return
            }
            let path = String(message[..<sep.lowerBound].dropFirst(8))
            guard path.hasPrefix("/"), !path.contains(".."), path.count <= 4096,
                  path.rangeOfCharacter(from:.controlCharacters) == nil,
                  rows.count < 512 || rows[path] != nil else { incomplete = true; return }
            let time = String((dict["timestamp"] as? String ?? "").dropFirst(11).prefix(8))
            let old = rows[path]
            rows[path] = Denial(path:path,count:(old?.count ?? 0)+1,last:time)
        }
        mutating func finish() -> DenialReport {
            if !tail.isEmpty { let line = tail; accept(line) }
            return DenialReport(entries:rows.values.sorted { $0.count == $1.count ? $0.path < $1.path : $0.count > $1.count },incomplete:incomplete)
        }
    }
    static func read() -> Self {
        // A busy service can easily generate thousands of denied attempts per minute.
        // Discard each event after aggregating, including all endpoint information.
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/log")
        task.arguments = ["show","--last","1m","--style","ndjson","--predicate",
            "process == \"com.objective-see.lulu.extension\" AND subsystem == \"com.objective-see.lulu\" AND eventMessage BEGINSWITH \"blocked \""]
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
        if let g = m.groups.first(where:{ $0.id == p.ownerID }), g.hasApp && !m.expanded.contains(g.id) { m.expand(g) }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("联网诊断",systemImage:"stethoscope").font(.title2.bold()).foregroundStyle(teal)
                Spacer()
                Button("重新检查") { refresh() }.disabled(scanning)
                Button("完成") { m.diagnostics = nil }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Text(request.program?.ownerName ?? "所有应用").font(.headline).lineLimit(1)
                Spacer()
                Text(m.syncText).chip(m.rulesConfirmed ? teal : amber)
            }
            if !m.rulesConfirmed { Text(m.syncDetail).hint(amber).fixedSize(horizontal:false,vertical:true) }
            if safari && NetworkComponents.needsWeb(m.ledger) {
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
                let missing = m.plan(for:group)?.suggested.filter { !$0.selected(in:m.ledger) } ?? []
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
            if let p = request.program, let group = m.groups.first(where:{ $0.id == p.ownerID }) { m.prepare(group) }
            refresh()
        }
    }
}
