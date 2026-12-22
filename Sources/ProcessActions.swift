import AppKit
import SwiftUI
import Darwin

struct StopTarget:Identifiable {
    let sample:ProcessSample
    var id:Int32 { sample.pid }
    var program:Program { sample.program }
    static let assets = "/System/Library/PrivateFrameworks/TVIdleServices.framework/idleassetsd"
    var wallpaper:Bool { program.path == Self.assets }
    enum State { case running, gone, changed, unknown }
    var state:State {
        guard id > 1, id != getpid(), sample.started > 0 else { return .unknown }
        let (item,start) = NetReader.path(id,"")
        if start == 0 { return fg_gone(id) == 1 ? .gone : .unknown }
        guard item.identifiable else { return .unknown }
        return item.path == program.path && start == sample.started ? .running : .changed
    }
    var current:Bool { state == .running }
    static func protected(_ p:Program,locks:Set<String>) -> Bool {
        let owner = p.ownerID
        let systemService = p.path != assets && !p.isMain &&
            ["/System/","/bin/","/usr/","/sbin/","/Library/"].contains(where:p.path.hasPrefix)
        return systemService || !p.identifiable || Policy.isDefault(p) || locks.contains(p.id) ||
            locks.contains { $0.hasPrefix(owner+"/") } ||
            owner == TerminalScope.bundle || owner == Bundle.main.bundlePath ||
            owner == "/Applications/LuLu.app" || p.path.contains("/Library/SystemExtensions/") ||
            p.path.contains("/Library/Objective-See/") || p.name == "FlowGuardPreview"
    }
    @MainActor func validate(locks:Set<String>) throws {
        guard !Self.protected(program,locks:locks), id > 1, id != getpid() else {
            throw FlowError.issue("该进程受保护，未发送退出请求。")
        }
        switch state {
        case .running: break
        case .gone: throw FlowError.issue("原进程已退出，无需再次操作。")
        case .changed: throw FlowError.issue("进程身份已变化。请重新选择，未操作新进程。")
        case .unknown: throw FlowError.issue("无法核实进程路径或启动时间，未发送退出请求。")
        }
        var uid:UInt32 = 0, parent:Int32 = 0
        guard fg_owner(id,sample.started,&uid,&parent) == 1 else { throw FlowError.issue("无法确认进程所有者。") }
        if wallpaper {
            guard uid == 0, parent == 1, let identity = try Identity.read(Self.assets),
                  identity.signatureSigner == 1, identity.key == "com.apple.idleassetsd" else {
                throw FlowError.issue("无法验证 Apple 屏保下载服务。")
            }
            return
        }
        let system = ["/System/","/bin/","/usr/","/sbin/","/Library/"].contains(where:program.path.hasPrefix)
        let gui = NSRunningApplication(processIdentifier:id)
        let regular = gui?.activationPolicy == .regular && program.isMain &&
            gui?.executableURL?.resolvingSymlinksInPath().path == program.path
        guard uid != 0, uid == getuid(), (!system || regular),
              !["com.objective-see.lulu.app",Bundle.main.bundleIdentifier].contains(gui?.bundleIdentifier ?? "") else {
            throw FlowError.issue("系统服务或其他账户的进程受到保护。")
        }
        // A locked tool may also run a child outside its bundle.
        for _ in 0..<48 {
            if parent == 1 { return }
            let (p,t) = NetReader.path(parent,"")
            let pid = parent
            guard pid > 1, pid != getpid(), !Self.protected(p,locks:locks),
                  fg_owner(pid,t,&uid,&parent) == 1 else { break }
        }
        throw FlowError.issue("上级进程受保护或无法核实，操作已取消。")
    }
    @MainActor func request(locks:Set<String>) async throws {
        try validate(locks:locks)
        if wallpaper {
            // The elevated action is restricted to one fixed launchd service. The
            // only interpolated field is a validated positive Int32, never a path.
            let pid = id, seconds = sample.started / 1_000_000
            try await Task.detached(priority:.userInitiated) {
                let command = """
                set -e
                export LC_ALL=C
                /usr/bin/codesign --verify --strict -R='anchor apple and identifier "com.apple.idleassetsd"' \(Self.assets)
                test "$(/bin/launchctl print system/com.apple.idleassetsd | /usr/bin/awk '$1 == "pid" {print $3;exit}')" = "\(pid)"
                test "$(/bin/ps -p \(pid) -o lstart= | /usr/bin/awk '{$1=$1; print}')" = "$(/bin/date -r \(seconds) '+%a %b %e %T %Y' | /usr/bin/awk '{$1=$1; print}')"
                /bin/launchctl kill SIGTERM system/com.apple.idleassetsd
                """
                let script = "do shell script " + String(reflecting:command.replacingOccurrences(of:"\n",with:"; ")) +
                    " with administrator privileges with prompt \"仅请求 Apple 屏保下载服务正常退出一次\""
                let action = Process()
                action.executableURL = URL(fileURLWithPath:"/usr/bin/osascript")
                action.arguments = ["-e",script]
                action.standardOutput = FileHandle.nullDevice
                let errorPipe = Pipe()
                action.standardError = errorPipe
                try action.run()
                let reason = String(decoding:errorPipe.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
                action.waitUntilExit()
                if action.terminationStatus != 0 {
                    if reason.contains("(-128)") { throw FlowError.issue("已取消管理员授权，未请求退出。") }
                    if !self.current { throw FlowError.issue("授权期间原进程已变化，请重新检查。") }
                    throw FlowError.issue("系统未允许退出或服务身份未通过核验。请改用本地静态墙纸。")
                }
            }.value
        } else if let app = NSRunningApplication(processIdentifier:id), app.activationPolicy == .regular {
            guard current, app.terminate() else { throw FlowError.issue("应用没有接受退出请求。") }
        } else {
            guard current, Darwin.kill(id,SIGTERM) == 0 else { throw FlowError.issue("进程已变化或系统拒绝退出。") }
        }
    }
}

struct StopRequest:Identifiable {
    let id = UUID()
    let targets:[StopTarget]
    let paths:Set<String>
    let selection:RuleSelection
    let title:String
    let block:Bool
    let family:Bool
    var free:FreeBook? = nil
    var removed:Set<String> { paths.intersection(selection.apps.keys) }
    var action:String { block ? "禁止联网并结束进程" : "结束进程" }
    func plan(_ rules:Policy.SetOfRules, keys:Set<String>) throws -> SyncReview {
        try ManagedProfile.validate(rules)
        let removeKeys = Set(removed.compactMap { selection.pins[$0] })
        let keep = Set(selection.pins.filter { !removed.contains($0.key) }.values)
        guard selection.matches(rules), selection.locks.isDisjoint(with:paths),
              !paths.contains(TerminalScope.executable), removeKeys.isDisjoint(with:keep),
              keys.isDisjoint(with:keep.union(Policy.identifiers)), !keys.contains("*") else {
            throw FlowError.issue("规则受保护或由其他程序共享，无法单独禁止。")
        }
        let result = rules.filter { !removeKeys.contains($0.key) }
        try ManagedProfile.validate(result)
        return SyncReview(installed:rules,proposed:result)
    }
}

@MainActor extension Model {
    func presentStop(_ p:Program, group:Family?, block:Bool) {
        guard canEdit, !blocksQuit else { return }
        var paths = group?.ids ?? [p.id]
        if let group { paths.formUnion(ledger.allowed.values.filter { $0.ownerID == group.id }.map(\.id)) }
        // Blocked services can disappear from nettop while still running.
        var records = samples.filter { paths.contains($0.value.program.id) && StopTarget(sample:$0.value).current }
        let snapshot = VitalSampler.read(paths,cpu:false)
        for (path,items) in snapshot ?? [:] {
            for item in items {
                let pid = item.lifetime.pid
                let (program,start) = NetReader.path(pid,"")
                guard program.id == path, start == item.lifetime.birth else { continue }
                records[pid] = ProcessSample(pid:pid,started:start,program:program,bytes:Traffic())
            }
        }
        if let bundle = p.bundle {
            for app in NSWorkspace.shared.runningApplications where app.bundleURL?.resolvingSymlinksInPath().path == bundle {
                let pid = app.processIdentifier
                let (item,start) = NetReader.path(pid,"")
                if item.path == p.path, start > 0, records[pid] == nil {
                    records[pid] = ProcessSample(pid:pid,started:start,program:item,bytes:Traffic())
                }
            }
        }
        let targets = records.values.map(StopTarget.init).sorted { $0.id < $1.id }
        guard !targets.isEmpty else {
            error = snapshot == nil ? "当前无法读取进程列表，未发送退出请求。" : "没有找到仍在运行且身份可核实的进程。"
            return
        }
        if block && (freeView ? (!freeSafe || ledger.freeBook?.draft != nil) : !rulesConfirmed) { error = "请先同步并核对专用配置。"; return }
        stopRequest = StopRequest(targets:targets,paths:paths,selection:ledger.selection,
            title:group?.title ?? p.name,block:block,family:group != nil,free:freeView ? ledger.freeBook : nil)
    }

    func runStop(_ request:StopRequest, picked:Set<Int32>) async {
        let targets = request.targets.filter { picked.contains($0.id) }
        guard canEdit, !blocksQuit, !targets.isEmpty, request.selection == ledger.selection,
              targets.allSatisfy({ request.paths.contains($0.program.id) }) else {
            notice = "选择已变化，未执行。"; return
        }
        handlingStop = true
        notice = request.block ? "正在核对本次限制，确认后才会请求退出…" : "正在请求正常退出…"
        defer { handlingStop = false }
        var revoked = false
        do {
            for target in targets { try target.validate(locks:locked) }
            if request.block, let book = request.free {
                guard freeView, freeSafe, client.trusted(), ledger.freeBook == book, book.draft == nil,
                      targets.allSatisfy({ !freeLocked($0.program) && $0.current &&
                        fg_terminal_child($0.id,TerminalScope.executable) == 0 }) else { throw FreePolicy.changed }
                let chosen = targets.map(\.program)
                let plan = try await Task.detached {
                    try FreePolicy.edit(book.installed,programs:chosen,allow:false,locks:request.selection)
                }.value
                guard freeView, book == ledger.freeBook, request.selection == ledger.selection else { throw FreePolicy.changed }
                if plan != book.installed {
                    ledger.freeBook?.draft = plan
                    guard save() else { ledger.freeBook = book; throw FreePolicy.changed }
                    inspectionToken = UUID(); reviewing = false
                    freeBusy = true; syncing = true; setupPhase = "正在禁止联网"
                    defer { freeBusy = false; syncing = false; setupPhase = ""; inspect() }
                    try await applyFree(FreeTransfer(before:book.installed,after:plan))
                }
                let state = await Task.detached { Firewall.inspect(plan) }.value
                try FreeTransfer(before:plan,after:plan).check(state,expected:plan)
                guard targets.allSatisfy({ $0.current && fg_terminal_child($0.id,TerminalScope.executable) == 0 }) else { throw FreePolicy.changed }
                revoked = true
            } else if request.block {
                guard !freeActive, rulesConfirmed, let last = ledger.lastRules else { throw FlowError.issue("当前规则未核对。") }
                let service = client
                let keys = try await Task.detached(priority:.userInitiated) {
                    try Set(targets.map { try service.identity($0.program.path)?.key ?? $0.program.path })
                }.value
                let proposal = try request.plan(last,keys:keys)
                let before = await Task.detached { service.inspect(last) }.value
                try SyncGuard.verify(before,last)
                guard request.selection == ledger.selection, rulesConfirmed,
                      targets.allSatisfy({ $0.current && (!ledger.includeTerminalCommands ||
                        fg_terminal_child($0.id,TerminalScope.executable) == 0) }) else {
                    throw FlowError.issue("进程、权限或终端继承状态有冲突。")
                }
                if !request.removed.isEmpty {
                    guard automatic, service.trusted() else { throw FlowError.issue("请先授权并开启「通过 LuLu 同步」。") }
                    var next = ledger
                    for path in request.removed { next.removeSelection(path) }
                    try next.validateSelection(proposal.proposed)
                    try next.save(url)
                    ledger = next
                    await syncNow(revocation:proposal)
                    guard rulesConfirmed, syncError.isEmpty else {
                        // Revert only an unsubmitted draft. Once an import was attempted
                        // a late readback is possible, so keep the recovery journal intact.
                        if ledger.pendingImport == nil, ledger.lastRules == last {
                            request.selection.apply(to:&ledger)
                            ledger.requiresApproval = false
                            verifiedSelection = nil
                            save()
                            inspect()
                        }
                        throw FlowError.issue("撤销未确认，未结束进程。请检查同步状态和本地选择。")
                    }
                }
                let expected = proposal.proposed
                let check = await Task.detached { service.inspect(expected) }.value
                try SyncGuard.verify(check,expected)
                guard rulesConfirmed, ledger.selection.matches(expected) else {
                    throw FlowError.issue("白名单核对失败，操作已停止。")
                }
                revoked = true
            }
            let requestedAt = UInt64(Date().timeIntervalSince1970 * 1_000_000)
            var errors = [String]()
            for target in targets {
                do { try await target.request(locks:locked) }
                catch { errors.append(error.localizedDescription) }
            }
            for _ in 0..<20 {
                if !targets.contains(where:{ $0.current }) { break }
                try? await Task.sleep(nanoseconds:150_000_000)
            }
            let states = targets.map(\.state)
            let left = states.filter { $0 == .running }.count
            let unknown = states.filter { $0 == .unknown }.count
            let old = Set(targets.map { Lifetime(pid:$0.id,birth:$0.sample.started) })
            let chosenPaths = Set(targets.map { $0.program.path })
            var status = ""
            if unknown > 0 { status += "\(unknown) 个进程的退出状态无法核实。" }
            if left > 0 { status += "仍有 \(left) 个进程未退出，未强制结束。" }
            if left == 0 && unknown == 0 {
                try? await Task.sleep(nanoseconds:900_000_000)
                let snapshot = VitalSampler.read(chosenPaths,cpu:false)
                if let snapshot { confirmedExit(chosenPaths.subtracting(snapshot.keys)) }
                let new = snapshot?.values.flatMap { $0 }.filter {
                    !old.contains($0.lifetime) && $0.lifetime.birth >= requestedAt
                }
                status = states.contains(.changed) ? "原进程身份已变化。" : "所选进程已退出。"
                if new?.isEmpty == false { status += "检测到同一程序重新启动，未再次结束。" }
                else if new == nil { status += "暂时无法核实是否重启。" }
            }
            notice = (revoked ? "已核对联网限制。 " : "联网规则未更改。 ") + status + (errors.first ?? "")
            nextVitals = .distantPast
            if startServices { sample() }
        } catch {
            notice = ""
            self.error = error.localizedDescription
        }
    }
}

struct StopSheet:View {
    @ObservedObject var m:Model
    let request:StopRequest
    @State private var picked = Set<Int32>()
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Label(request.action,systemImage:"stop.circle").font(.title2.bold()).foregroundStyle(danger)
            Text(request.title).font(.headline)
            Text(request.block && request.free != nil ? "仅禁止下方选中的进程对应程序，再核对规则并请求正常退出。同一签名或路径的其他调用也会受限，退出失败仍保留限制。" : request.block
                 ? "先撤销\(request.family ? "整组" : "此程序的")放行（\(request.removed.count) 项），核对 LuLu 后再请求退出。退出失败仍保留已生效的限制。"
                 : "只请求正常退出，不修改联网权限。请先保存工作，退出主程序可能一并关闭其助手。")
                .fixedSize(horizontal:false,vertical:true)
            if request.block && request.paths.contains(where:{ request.selection.pins[$0] == NetworkComponents.safari }) &&
                request.selection.pins.values.contains(NetworkComponents.web) {
                Text("网页网络服务由多个应用共享，将保留其规则。").hint(amber)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    ForEach(request.targets) { t in
                        Toggle(isOn:Binding(get:{ picked.contains(t.id) },set:{ if $0 { picked.insert(t.id) } else { picked.remove(t.id) } })) {
                            VStack(alignment:.leading,spacing:3) {
                                Text(t.program.name + " · PID " + String(t.id)).fontWeight(.medium)
                                Text(t.program.path).font(.caption).foregroundStyle(secondaryInk).textSelection(.enabled)
                            }
                        }.toggleStyle(.checkbox)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:min(220,CGFloat(request.targets.count)*76+30))
            Text(request.targets.contains(where:\.wallpaper) ? "需要管理员授权。仅请求屏保下载服务退出一次，系统可能重启它。" :
                "系统核心服务、终端和已锁定应用受到保护。后台任务可能中断，请先保存工作。").hint(amber)
            HStack {
                Button("取消") { m.stopRequest = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(request.action,role:.destructive) {
                    let ids = picked
                    m.stopRequest = nil
                    Task { await m.runStop(request,picked:ids) }
                }.disabled(picked.isEmpty)
            }
        }.padding(24).frame(width:510).foregroundStyle(ink).background(surface).onAppear {
            if request.targets.count == 1 { picked = [request.targets[0].id] }
        }
    }
}
