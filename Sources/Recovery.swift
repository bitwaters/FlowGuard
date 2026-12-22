import Foundation
import Darwin

@MainActor extension Model {
    func backupUnreadableState() throws -> URL {
        guard !validState else { throw FlowError.issue("本机设置可以正常读取。") }
        let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FlowError.issue("请先核对设置文件的实际位置。")
        }
        let backup = base.appendingPathComponent("State-backup-" + UUID().uuidString + ".json")
        try Data(contentsOf:url).write(to:backup,options:.withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:backup.path)
        stateBackup = backup
        notice = "已备份到 " + backup.lastPathComponent
        return backup
    }
    func recoverState(reset:Bool) {
        guard !validState else { return }
        do {
            var next:Ledger
            if reset {
                // Refuse to reset if the old data was fixed by another instance.
                guard (try? Ledger.readValidated(url)) == nil else {
                    throw FlowError.issue("设置文件已恢复，请点击重新读取。")
                }
                let backup = try backupUnreadableState()
                guard try Data(contentsOf:url) == Data(contentsOf:backup) else {
                    throw FlowError.issue("设置文件有变化，已取消重置。")
                }
                next = Ledger()
                next.mode = .monitor
                try next.save(url)
            } else {
                next = try Ledger.readValidated(url)
                freeReviewRequired = next.freeBook?.draft != nil
            }
            ledger = next; validState = true; error = nil; wizard = next.mode == nil
            if dirty { ledger.requiresApproval = true }
            programs.merge(next.added) { _,p in p }
            programs.merge(next.allowed) { _,p in p }
            if managing && startServices { cleanAbandonedImports(); refreshCatalog(); inspect() }
            notice = reset ? "已备份原文件并恢复轻量监控。LuLu 规则保持不变。" : "已重新读取本机数据。"
        } catch { self.error = "无法恢复设置。\n" + error.localizedDescription }
    }
    func cleanAbandonedImports() {
        guard validState, startServices else { return }
        let root = base
        Task {
            let warning = await Task.detached(priority:.utility) {
                Staging.cleanExpired(under:root,desktop:FileManager.default.urls(for:.desktopDirectory,in:.userDomainMask).first)
            }.value
            cleanupWarning = warning ? "检测到未清理的临时文件，请核对应用数据目录和桌面链接。" : ""
        }
    }
}

extension Staging {
    // Hold a directory lock through both the chooser and the readback. Cleanup
    // uses the same lock and never traverses arbitrary user files or links.
    static func lock(_ url:URL) -> Int32? {
        let fd = open(url.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }

    @discardableResult static func cleanExpired(under base:URL,desktop:URL?,now:Date = Date()) -> Bool {
        let fm = FileManager.default
        let root = base.resolvingSymlinksInPath()
        guard let folders = try? fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) else { return false }
        var warning = false
        for dir in folders where dir.lastPathComponent.hasPrefix("Sync-") {
            let token = String(dir.lastPathComponent.dropFirst(5))
            guard UUID(uuidString:token)?.uuidString == token, let fd = lock(dir) else { continue }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd,&st) == 0, st.st_uid == geteuid(), st.st_mode & 0o077 == 0,
                  now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) >= 86400 else { continue }
            let name = "FlowGuard-" + token + ".json"
            let file = dir.appendingPathComponent(name)
            guard let items = try? fm.contentsOfDirectory(atPath:dir.path),
                  items.isEmpty || items == [name] else { warning = true; continue }
            if !items.isEmpty {
                var info = stat()
                guard fstatat(fd,name,&info,AT_SYMLINK_NOFOLLOW) == 0, info.st_uid == geteuid(),
                      info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { warning = true; continue }
            }
            guard let desktop else { warning = true; continue }
            let link = desktop.appendingPathComponent(name)
            var info = stat()
            if lstat(link.path,&info) == 0 {
                guard info.st_mode & S_IFMT == S_IFLNK, info.st_uid == geteuid(),
                      (try? fm.destinationOfSymbolicLink(atPath:link.path)) == file.path,
                      unlink(link.path) == 0 else { warning = true; continue }
            } else if errno != ENOENT { warning = true; continue }
            if !items.isEmpty && unlinkat(fd,name,0) != 0 { warning = true; continue }
            if rmdir(dir.path) != 0 { warning = true }
        }
        return warning
    }
}
