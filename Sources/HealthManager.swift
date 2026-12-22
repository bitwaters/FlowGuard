import AppKit

@MainActor extension Model {
    var healthScope:String { managing ? firewall.profile : "" }
    var displaysCPU:Bool { tab == .live && ledger.showCPU != false }
    // Both the badge and rows use this snapshot, independently of the catalog.
    var healthRows:[HealthRecord] {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        var rows = incidents.filter { record in
            guard !text.isEmpty else { return true }
            let item = programs[record.id] ?? record.program
            return [record.id,item.name,item.displayName,item.ownerName].contains { $0.localizedCaseInsensitiveContains(text) }
                || (!record.exited && live[record.id]?.contains(where:{ String($0).contains(text) }) == true)
        }
        if let id = healthDetail, let index = rows.firstIndex(where:{ $0.id == id }), index > 0 {
            let selected = rows.remove(at:index)
            rows.insert(selected,at:0)
        }
        return rows
    }
    var featuredIncident:HealthRecord? {
        guard ledger.healthAlerts != false else { return nil }
        let now = Date().timeIntervalSince1970
        return incidents.first { $0.active && $0.related && (health.muted[$0.id] ?? 0) <= now }
    }
    private func resetHealthIfNeeded() {
        guard healthScope != healthProfile else { return }
        healthEpoch = UUID()
        healthProfile = healthScope; health = HealthMonitor()
        healthDetail = nil; incidents = []; cpuValues = [:]
        if filter == 7 { filter = 0 }
        nextVitals = .distantPast; incompleteUntil = .distantPast
    }
    func acceptBlocks(_ batch:DenialReport,at now:Date) {
        resetHealthIfNeeded()
        if batch.incomplete { incompleteUntil = now.addingTimeInterval(30) }
        guard !batch.frequencies.isEmpty else { return }
        var counts = [String:Int]()
        // Accept bundle aliases only for local executables. Never infer another
        // helper's permissions from its parent or retain remote addresses.
        for (raw,n) in batch.frequencies {
            let path = LuLuPath.executable(raw)
            counts[path,default:0] += n
        }
        health.ingest(counts,at:now.timeIntervalSince1970)
    }
    func healthTick(validRates:Bool) {
        resetHealthIfNeeded()
        let now = Date(), t = now.timeIntervalSince1970
        var restricted = Set<String>()
        let livePaths = Set(live.keys.filter { $0.hasPrefix("/") })
        let allowFree = freeActive && !syncing && freeSafe
        let strict = !freeActive && rulesConfirmed && !syncing
        if allowFree, let installed = ledger.freeBook?.installed {
            for row in installed.values where row.first?.action == 0 {
                if let path = row.first?.path { restricted.insert(LuLuPath.executable(path)) }
            }
        }
        for path in livePaths {
            guard let p = programs[path] else { continue }
            if allowFree && freeRule(p,installed:true)?.action == 0 ||
               strict && !resolving.contains(path) && access(p) == .closed && p.identifiable {
                restricted.insert(path)
            }
        }
        // Keep watching a recently networked process even after it drops
        // its last socket. Do not include those historical rows in byte totals.
        for path in livePaths where health.seen.count < 512 || health.seen[path] != nil { health.seen[path] = t }
        for path in restricted {
            health.windows[path,default:HealthWindow()].traffic(validRates && (speed[path]?.total ?? 0) > 0,at:t)
        }
        guard !healthChecking, now >= nextVitals else { return }
        let paths = restricted.union(livePaths).union(health.seen.keys).union(health.records.keys)
        let scope = healthScope, epoch = healthEpoch
        healthChecking = true
        nextVitals = now.addingTimeInterval(health.intensive ? 1.5 : 3.5)
        Task {
            defer { healthChecking = false }
            let result = await Task.detached(priority:.utility) { VitalSampler.read(paths) }.value
            guard scope == healthScope, epoch == healthEpoch else { return }
            let values = (result ?? [:]).compactMapValues { instances -> Double? in
                let numbers = instances.compactMap(\.cpu)
                return numbers.isEmpty ? nil : numbers.reduce(0,+)
            }
            let issue = result == nil ? "进程采样暂不可用" :
                (result?.isEmpty == false && values.isEmpty ? "CPU 暂不可读" :
                    (streamFailed ? "LuLu 拦截记录暂不可用" : incompleteUntil > now ? "拦截记录不完整，次数为下限" : ""))
            if issue != healthIssue { healthIssue = issue }
            if cpuValues != values { cpuValues = values }
            health.refresh(result,paths:paths,restricted:restricted,at:Date().timeIntervalSince1970)
            publishHealth()
        }
    }
    func publishHealth() {
        let list = health.records.values.sorted {
            if $0.active != $1.active { return $0.active }
            if $0.peak.priority != $1.peak.priority { return $0.peak.priority > $1.peak.priority }
            return $0.id < $1.id
        }
        if list != incidents { incidents = list }
    }
    func confirmedExit(_ paths:Set<String>) {
        guard !paths.isEmpty else { return }
        healthEpoch = UUID()
        for path in paths { health.markExit(path); cpuValues[path] = nil }
        publishHealth()
    }

    func revealHealth(_ item:HealthRecord) {
        switchTo(.blocks)
        diagnosticPane = 0
        healthDetail = item.id
    }
    func recheckHealth(_ path:String) {
        healthEpoch = UUID()
        health.reset(path,at:Date().timeIntervalSince1970)
        incidents.removeAll { $0.id == path }
        healthDetail = nil; nextVitals = .distantPast
        if incidents.isEmpty { filter = 0 }
        notice = "已开始重新观察。持续异常会再次提示，联网规则未变。"
    }
    func muteHealth(_ path:String) {
        health.muted[path] = Date().timeIntervalSince1970 + 3600
        notice = "1 小时内不再提醒，仍可在「异常」查看记录。"
    }
}
