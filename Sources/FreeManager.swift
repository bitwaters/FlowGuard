import AppKit

@MainActor extension Model {
    var freeActive:Bool { managing && firewall.profile == FreePolicy.name }
    var freeView:Bool { freeActive && !freeDraftStrict }
    var freePreparing:Bool { managing && offline && !freeActive && ledger.freeBook == nil && ledger.preferFree == true && !freeDraftStrict }
    var freeSafe:Bool {
        guard freeActive, ledger.switchJournal == nil, !inspectionExpired, let book = ledger.freeBook, let profile = activeProfile,
              FreePolicy.options(profile), profile.issue(ledger.selection) == nil,
              let saved = firewall.installed, Policy.compare(profile.rules,saved),
              !firewall.extensionUnknown,!firewall.pendingRemoval,firewall.enabled,firewall.version == LuLuRelease.version,firewall.warnings.isEmpty,firewall.passiveAllow,
              Policy.compare(saved,book.installed) else { return false }
        return true
    }
    var freeStatus:String {
        if freeReviewRequired && ledger.freeBook?.draft != nil { return "草稿待确认" }
        if freeBusy { return setupPhase.isEmpty ? "正在核对规则" : setupPhase }
        if !freeSafe { return "暂停 · 规则待核对" }
        if !authorized { return "需要辅助功能权限" }
        if !freeError.isEmpty { return "同步未确认" }
        if freeNeedsFocus { return ledger.freeBook?.mode == .manual ? "请返回窗口应用" : quietPolicy.waitingText }
        if ledger.freeBook?.draft != nil { return "更改待同步" }
        return "已同步"
    }
    func freeRule(_ p:Program, installed:Bool = false) -> LuRule? {
        guard let book = ledger.freeBook else { return nil }
        let rules = installed ? book.installed : book.effective
        if let key = observedKeys[p.path] ?? ledger.pinnedIdentities?[p.id], let r = rules[key]?.first { return r }
        return rules.values.lazy.compactMap(\.first).first { LuLuPath.matches($0,executable:p.path) }
    }
    func freeBlocked(_ p:Program) -> Bool { freeRule(p)?.action == 0 }
    func deniedNow(_ p:Program) -> Bool { freeRule(p,installed:true)?.action == 0 }
    func freeBlocked(_ g:Family) -> Bool { g.members.contains(where:deniedNow) }
    func freeLocked(_ p:Program) -> Bool {
        Policy.isDefault(p) || locked.contains(p.path) || freeRule(p)?.action == 1 ||
        p.ownerID == Bundle.main.bundlePath || p.ownerID == "/Applications/LuLu.app"
    }
    func recoverFreeReceipt(_ snapshot:Firewall) {
        guard var book = ledger.freeBook, let actual = snapshot.installed, snapshot.passiveAllow,
              snapshot.warnings.isEmpty, book.draft != nil else { return }
        do {
            try book.reconcile(actual)
            if book.draft == nil {
                ledger.freeBook = book
                if save() { freeError = ""; freeNeedsFocus = false; freeReviewRequired = false }
            }
        } catch { freeError = error.localizedDescription }
    }
    func chooseStrategy(free:Bool) {
        guard !blocksQuit else { error = "请等待当前操作完成。"; return }
        if !managing {
            ledger.preferFree = free
            chooseMode(.manage,smart:true)
            if managing { resumeChoice = free }
            return
        }
        wizard = false
        if free && freeActive {
            freeDraftStrict=false; switchTo(.live)
            if ledger.freeBook?.draft != nil { _ = needsDecision(.stay) }
            return
        }
        if needsDecision(.strategy(free)) { return }
        if free {
            freeDraftStrict = false
            if activeProfile == nil {
                ledger.preferFree = true; save(); settings(.protection); inspect(); return
            }
            offerFree()
        } else {
            if let target = profiles.items.first(where:{$0.dedicated}), offline {
                requestProfile(target)
            } else {
                if !freeActive { ledger.preferFree = false; save() }
                freeDraftStrict = freeActive; switchTo(.library)
            }
        }
    }
    func offerFree() {
        guard managing,!freeActive,!blocksQuit,!syncing,pendingReview == nil,ledger.pendingImport == nil,
              !dirty || offline else { error = "请先完成当前白名单的同步或撤销。"; return }
        let found = profiles.items.first(where:{$0.name == FreePolicy.name})
        let retry = found.flatMap { saved -> SavedProfile? in
            guard let book = ledger.freeBook, let original = book.creationBaseline, book.origin == firewall.profile,
                  FreePolicy.options(saved), Policy.compare(saved.rules,original), !Policy.compare(saved.rules,book.installed) else { return nil }
            return saved
        }
        if let found, retry == nil { requestProfile(found); return }
        guard let source = activeProfile, firewall.version == LuLuRelease.version, firewall.enabled else {
            settings(.protection); inspect(); notice = ""; return
        }
        do {
            if retry == nil { guard ledger.freeBook == nil, try !ProfileCheck.exists(FreePolicy.name) else { throw FreePolicy.changed } }
            let original = source.dedicated ? (ledger.returnProfile ?? "Default") : source.name
            guard let base = profiles.items.first(where:{$0.name == original}) else { throw FreePolicy.changed }
            let restrictions = try FreePolicy.baseline(base)
            if source.dedicated && (!rulesConfirmed || ledger.managedByThisInstallation != true) { throw FreePolicy.changed }
            authorized = client.trusted()
            freeSetup = FreeSetup(source:source,base:base,selection:ledger.selection,inherit:Set(restrictions.map(\.key)),retry:retry)
        } catch { self.error = error.localizedDescription }
    }
    func startFree(_ setup:FreeSetup) async {
        guard freeSetup?.id == setup.id, setup.selection == ledger.selection, !blocksQuit,
              (ledger.freeBook == nil || setup.retry != nil), client.trusted() else { return }
        freeSetup = nil
        cancelQueue(); inspectionToken = UUID(); reviewing = false
        freeBusy = true; syncing = true; setupPhase = "创建自由联网配置"
        defer { freeBusy = false; syncing = false; setupPhase = ""; finishJournal(); inspect() }
        let folder = base
        var created = false
        do {
            let proposed = try await Task.detached(priority:.userInitiated) {
                try setup.verifySource()
                let plan = try FreePolicy.plan(setup)
                let before = Firewall.inspect(nil)
                guard before.profile == setup.source.name, before.enabled, before.version == LuLuRelease.version else { throw FreePolicy.changed }
                return plan
            }.value
            guard editorInFront() else { throw FlowError.issue("请让 FlowGuard 保持在前台，再点「开启自由联网」。") }
            guard setup.selection == ledger.selection else { throw FreePolicy.changed }
            ledger.switchJournal=PendingSwitch(source:setup.source.name,target:FreePolicy.name,creating:setup.retry == nil)
            guard save() else { ledger.switchJournal=nil; throw FreePolicy.changed }
            try await Task.detached(priority:.userInitiated) {
                try setup.verifySource()
                if setup.retry != nil {
                    try ProfileControls().switchExisting(from:setup.source.name,to:FreePolicy.name,check:setup.verifySource)
                } else {
                    try ProfileControls().create(from:setup.source.name,name:FreePolicy.name,check:setup.verifySource)
                }
            }.value
            created = true
            setupPhase = "核对默认允许与系统规则"
            let stock = try await Task.detached(priority:.userInitiated) {
                for _ in 0..<20 {
                    if let p = try? SavedProfile.read(FreePolicy.name), FreePolicy.options(p),
                       p.rules.count == Policy.system.count, Policy.hasSystemRules(p.rules) { return p.rules }
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                throw FreePolicy.changed
            }.value
            if let retry = setup.retry, !Policy.compare(stock,retry.rules) { throw FreePolicy.changed }
            var plan = proposed
            for (key,rules) in stock { plan[key] = rules }
            let job = FreeTransfer(before:stock,after:plan,creating:true)
            let record = FreeBook(origin:setup.source.name,installed:plan,mode:syncMode,creationBaseline:stock)
            try record.validate()
            // Persist exact expected UUIDs before the import, never adopt a namesake.
            let old = ledger.freeBook
            ledger.freeBook = record
            guard save() else { ledger.freeBook = old; throw FreePolicy.changed }
            setupPhase = "正在应用自由联网规则"
            let receipt = try await Task.detached(priority:.userInitiated) { try job.commit(base:folder) }.value
            try job.check(receipt,expected:plan)
            guard try SavedProfile.read(setup.source.name) == setup.source else { throw FreePolicy.changed }
            stopAssistant(); firewall = receipt; authorized = client.trusted()
            profiles = ProfileList.read()
            ledger.freeBook?.creationBaseline = nil
            ledger.preferFree = true; save()
            for p in record.programs where programs[p.id] == nil { programs[p.id] = p }
            switchTo(.live); freeError = ""; notice = "已开启自由联网。默认允许，关闭开关可禁止新连接。"
        } catch {
            let reason = error.localizedDescription
            if created || error is SwitchSubmitted, (try? ProfileCheck.current()) == FreePolicy.name {
                let back = setup.source
                let ok = await Task.detached { () -> Bool in
                    do {
                        try ProfileControls().switchExisting(from:FreePolicy.name,to:back.name) {
                            guard try SavedProfile.read(back.name) == back else { throw FreePolicy.changed }
                        }
                        guard try ProfileCheck.current() == back.name else { return false }; return try SavedProfile.read(back.name) == back
                    } catch { return false }
                }.value
                self.error = reason + (ok ? " 已返回原配置。" : " 请在 LuLu 中核对当前配置。")
            } else { self.error = reason }
        }
    }

    func changeFree(_ p:Program,group:Family? = nil,allow:Bool) {
        guard canEdit, freeView,freeSafe,let book = ledger.freeBook,!syncing else { return }
        guard client.trusted() else { openPermissionSettings(); return }
        let selection = ledger.selection
        freeBusy = true
        Task {
            defer { freeBusy = false }
            do {
                let next = try await Task.detached(priority:.userInitiated) {
                    var items = [p]
                    if let group, group.hasApp {
                        if allow {
                            items = group.members.filter { member in
                                book.programs.contains { $0.path == member.path }
                            }
                            if items.isEmpty { items = [p] }
                        } else {
                            items = FamilyPlan.check(group).suggested.map(\.program)
                            guard items.contains(where:{$0.id == p.id}) else { throw FreePolicy.changed }
                        }
                    }
                    return try FreePolicy.edit(book.effective,programs:items,allow:allow,locks:selection)
                }.value
                guard ledger.freeBook == book, freeView, selection == ledger.selection else { throw FreePolicy.changed }
                let delta = (allow ? book.effective : next).filter {
                    (allow ? next : book.effective)[$0.key] == nil
                }.values.compactMap(\.first).sorted { $0.path < $1.path }
                guard !delta.isEmpty else { throw FreePolicy.changed }
                let review = FreeReview(book:book,next:next,title:group?.title ?? p.displayName,allow:allow,entries:delta)
                if delta.count != 1 || delta[0].csInfo == nil || !p.isMain || group == nil ||
                    p.path.hasPrefix("/System/") || p.path.hasPrefix("/usr/") || delta[0].path != p.path {
                    freeReview = review
                } else { acceptFree(review) }
            } catch { self.error = error.localizedDescription }
        }
    }
    func acceptFree(_ review:FreeReview) {
        freeReview = nil
        guard var book = ledger.freeBook, book == review.book, freeView, freeSafe, !syncing else { error = FreePolicy.changed.localizedDescription; return }
        book.draft = Policy.compare(book.installed,review.next,sameRevision:false) ? nil : review.next
        ledger.freeBook = book
        guard save() else { ledger.freeBook = review.book; return }
        quietPolicy = QuietPolicy()
        freeError = ""; freeNeedsFocus = false; notice = ""
        freeTask?.cancel()
        if book.draft == nil { freeReviewRequired=false }
        else if freeReviewRequired { _ = needsDecision(.stay) }
        else if book.mode != .manual { scheduleFree() }
    }
    func scheduleFree(immediate:Bool = false) {
        guard !freeReviewRequired else { if immediate { _ = needsDecision(.stay) }; return }
        freeTask?.cancel()
        let token = UUID(); freeToken = token
        let delay:UInt64 = immediate || ledger.freeBook?.mode == .instant ? 100 : 800
        freeTask = Task {
            try? await Task.sleep(nanoseconds:delay * 1_000_000)
            guard !freeReviewRequired, !Task.isCancelled, token == freeToken, freeView, !syncing, freeReview == nil,
                  ledger.freeBook?.draft != nil else { return }
            guard editorInFront() || (ledger.freeBook?.mode != .manual && mayResumeInBackground) else {
                freeNeedsFocus = true; return
            }
            if freeBusy { scheduleFree(); return }
            await submitFree()
        }
    }
    func resumeFreeIfReady() {
        if freeNeedsFocus && freeView && canEdit && !syncing && authorized && freeSafe &&
            ledger.freeBook?.draft != nil && (editorInFront() || (ledger.freeBook?.mode != .manual && mayResumeInBackground)) {
            freeNeedsFocus = false
            scheduleFree(immediate:true)
        }
    }
    func discardFree() {
        guard !blocksQuit, managing else { return }
        freeTask?.cancel(); freeNeedsFocus = false; freeError = ""
        let old=ledger.freeBook
        ledger.freeBook?.draft = nil
        guard save() else { ledger.freeBook=old; return }
        freeReviewRequired=false; inspect()
    }
    func applyFree(_ job:FreeTransfer,background:Bool = false) async throws {
        let folder = base
        let result = try await Task.detached(priority:.userInitiated) {
            try QuietFocus.$permitted.withValue(background) { try job.commit(base:folder) }
        }.value
        try job.check(result,expected:job.after)
        guard var book = ledger.freeBook, book.draft == job.after else { throw FreePolicy.changed }
        try book.reconcile(job.after)
        firewall = result; ledger.freeBook = book
        profiles = ProfileList.read()
        guard save() else { throw FreePolicy.changed }
        quietPolicy = QuietPolicy()
        freeNeedsFocus = false; freeError = ""
        notice = "自由联网已同步。限制仅针对新连接，已有连接可能继续传输。"
    }
    func submitFree() async {
        guard !freeReviewRequired, canEdit, !wizard, freeView, !syncing,freeSafe,let book = ledger.freeBook,
              let draft = book.draft, client.trusted() else { return }
        let background = !editorInFront()
        guard !background || (book.mode != .manual && mayResumeInBackground) else { freeNeedsFocus = true; return }
        freeNeedsFocus = false
        inspectionToken = UUID(); reviewing = false
        freeBusy = true; syncing = true; setupPhase = background ? "后台同步中" : "同步禁止名单"
        defer { freeBusy = false; syncing = false; setupPhase = ""; finishJournal(); inspect() }
        do { try await applyFree(FreeTransfer(before:book.installed,after:draft),background:background) }
        catch let interruption as EditorInterruption {
            if background { quietPolicy.interrupted(at:SyncTiming.now,reason:interruption) }
            freeNeedsFocus = true
        }
        catch { freeReviewRequired = true; freeError = error.localizedDescription; notice = freeError }
    }
}
