import AppKit
import Darwin

// Only watch application directories. No traversal of the user's documents
// or downloads; nonstandard apps enter the catalog when they launch.
@MainActor final class CatalogWatch {
    private var folders:[DispatchSourceFileSystemObject] = []
    private var observers:[NSObjectProtocol] = []
    private var debounce:Task<Void,Never>?
    func start(_ model:Model) {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                      NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(center.addObserver(forName:event,object:nil,queue:.main) { [weak self,weak model] _ in
                Task { @MainActor in
                    if let model {
                        if event == NSWorkspace.didLaunchApplicationNotification { model.correlation?.wake() }
                        self?.changed(model)
                    }
                }
            })
        }
        for folder in Program.mutableRoots {
            let fd = open(folder,O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete],queue:.main)
            source.setEventHandler { [weak self,weak model] in
                Task { @MainActor in if let model { self?.changed(model) } }
            }
            source.setCancelHandler { close(fd) }
            source.resume(); folders.append(source)
        }
    }
    private func changed(_ model:Model) {
        debounce?.cancel()
        debounce = Task { [weak model] in
            do { try await Task.sleep(nanoseconds:550_000_000) } catch { return }
            model?.refreshCatalog()
        }
    }
    func stop() {
        debounce?.cancel()
        folders.forEach { $0.cancel() }; folders.removeAll()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }
}

extension Program {
    static var mutableRoots:[String] { ["/Applications",NSHomeDirectory()+"/Applications"] }
    static func catalog() -> [Program] {
        var apps = scanApplications(under:mutableRoots + ["/System/Applications","/System/Cryptexes/App/System/Applications"])
        if let safari = resolve(URL(fileURLWithPath:"/Applications/Safari.app")), !apps.contains(where:{$0.id == safari.id}) { apps.append(safari) }
        return apps
    }
    static func scanApplications(under folders:[String]) -> [Program] {
        let fm = FileManager.default
        var found:[String:Program] = [:]
        let keys:Set<URLResourceKey> = [.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey]
        for folder in folders {
            guard let files = fm.enumerator(at:URL(fileURLWithPath:folder,isDirectory:true),
                includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles,.skipsPackageDescendants]) else { continue }
            for case let file as URL in files {
                if file.pathExtension.lowercased() == "app" {
                    files.skipDescendants()
                    if let app = resolve(file), app.isMain { found[app.id] = app }
                    continue
                }
                if files.level >= 5 || (try? file.resourceValues(forKeys:keys).isSymbolicLink) == true { files.skipDescendants() }
            }
        }
        return Array(found.values)
    }
}

@MainActor extension Model {
    func checkCatalogIfDue(now:Date = Date()) {
        guard managing, startServices, !indexing, !syncing, now >= nextCatalogCheck else { return }
        refreshCatalog()
    }
    func reconcileCatalog(_ found:[String:Program]) {
        let owners = Set(found.keys)
        let removed = installedOwners.subtracting(owners)
        if catalogLoaded { recentOwners.formUnion(owners.subtracting(installedOwners)) }
        recentOwners.formIntersection(owners)
        let keep = Set(ledger.allowed.values.map(\.ownerID) + ledger.added.values.map(\.ownerID) +
                       live.keys.compactMap { programs[$0]?.ownerID })
        for owner in removed.subtracting(keep) {
            roots[owner] = nil; plans[owner] = nil
            expanded.remove(owner)
            for key in programs.compactMap({ $0.value.ownerID == owner ? $0.key : nil }) {
                programs[key] = nil; observedKeys[key] = nil
            }
        }
        for item in ledger.freeBook?.retainedPrograms ?? [] where programs[item.id] == nil {
            programs[item.id] = item
        }
        installedOwners = owners; catalogLoaded = true
    }
}
