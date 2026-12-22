import AppKit
import ApplicationServices
import Security

// Only the signed LuLu application at the expected path is an automation target.
// No global input, no clipboard, no direct writes to LuLu or messaging its daemon.
enum LuLuTarget {
    static func running() throws -> NSRunningApplication {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:"com.objective-see.lulu.app")
        guard apps.count == 1, let target = apps.first, !target.isTerminated,
              target.bundleURL?.standardizedFileURL.path == Firewall.app.path,
              target.executableURL?.path == Firewall.app.appendingPathComponent("Contents/MacOS/LuLu").path else {
            throw FlowError.issue("请确保只运行一个位于「应用程序」的 LuLu。")
        }
        var code:SecCode?, requirement:SecRequirement?
        let attrs = [kSecGuestAttributePid as String:NSNumber(value:target.processIdentifier)]
        let match = #"anchor apple generic and identifier "com.objective-see.lulu.app" and certificate leaf[subject.OU] = "VBG97UB4TA""#
        guard SecCodeCopyGuestWithAttributes(nil,attrs as CFDictionary,[],&code) == 0, let code,
              SecRequirementCreateWithString(match as CFString,[],&requirement) == 0, let requirement,
              SecCodeCheckValidity(code,SecCSFlags(rawValue:1 << 29),requirement) == 0 else {
            throw FlowError.issue("无法确认正在运行的 LuLu 签名，已停止。")
        }
        return target
    }
}

extension AXUIElement {
    func read(_ key:String) -> CFTypeRef? {
        var result:CFTypeRef?
        guard AXUIElementCopyAttributeValue(self,key as CFString,&result) == .success else { return nil }
        return result
    }
    func string(_ key:String) -> String { read(key) as? String ?? "" }
    func flag(_ key:String) -> Bool { (read(key) as? NSNumber)?.boolValue == true }
    func one(_ key:String) -> AXUIElement? {
        guard let v = read(key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    func many(_ key:String) -> [AXUIElement] { read(key) as? [AXUIElement] ?? [] }
    var children:[AXUIElement] { many("AXChildren") }
    var role:String { string("AXRole") }
    var identifier:String { string("AXIdentifier") }
    var title:String { string("AXTitle") }
    func same(_ other:AXUIElement?) -> Bool { other.map { CFEqual(self,$0) } ?? false }
    @discardableResult func act(_ name:String = "AXPress") -> Bool {
        let err = AXUIElementPerformAction(self,name as CFString)
        // A menu can run a nested modal loop before returning. Always check
        // the resulting UI/state, never repeat a timed-out press.
        return err == .success || err == .cannotComplete
    }
    // The import command can enter a nested modal loop. A timeout
    // acknowledges neither success nor failure. Never send a second press.
    func submitOnce() -> Bool {
        AXUIElementSetMessagingTimeout(self,0.20)
        defer { AXUIElementSetMessagingTimeout(self,0) }
        return act()
    }
    // Bound traversal, and never enumerate the contents of unrelated directories.
    func find(_ predicate:(AXUIElement)->Bool, maxDepth:Int = 10, descendLists:Bool = false) -> AXUIElement? {
        var queue = [(self,0)], i = 0
        while i < queue.count && i < 220 {
            let (node,depth) = queue[i]; i += 1
            if predicate(node) { return node }
            if depth == maxDepth || (!descendLists && ["AXTable","AXOutline","AXList","AXBrowser","AXGrid"].contains(node.role)) { continue }
            queue += node.children.prefix(70).map { ($0,depth+1) }
        }
        return nil
    }
}

enum PanelLog {
    static func append(_ event:String) {
        #if DEBUG
        NSLog("FlowGuard panel %@", event)
        #endif
    }
}

struct PanelPages {
    private var offsets:[Int:Int] = [:]
    mutating func next(list:Int,count:Int,limit:Int = 64) -> Range<Int> {
        let start = min(offsets[list] ?? 0,count)
        let end = min(start+limit,count)
        offsets[list] = end == count ? 0 : end
        return start..<end
    }
}

enum PanelMatch {
    // macOS 15 exposes standard panels with these identifiers. The cancel
    // control can be an ordinary child even when AXCancelButton is absent.
    static func isPanel(id:String,role:String,title:String) -> Bool {
        guard ["AXWindow","AXDialog","AXSheet"].contains(role) else { return false }
        if id == "open-panel" { return true }
        return id.isEmpty && ["打开","Open","打開"].contains(title)
    }
    static func isButton(id:String,title:String,open:Bool) -> Bool {
        let titles = open ? ["打开","Open","打開"] : ["取消","Cancel"]
        return (id.isEmpty || id == (open ? "OKButton" : "CancelButton")) &&
               (titles.contains(title) || (title.isEmpty && !id.isEmpty))
    }
    static func isProfile(_ s:String, name:String = ManagedProfile.name) -> Bool {
        ["配置文件：","配置文件: ","Profile: ","設定檔："].contains { s == $0 + name }
    }
    static func isImport(_ s:String) -> Bool { ["导入…","导入...","Import...","Import…","匯入…"].contains(s) }
    static func isSuccess(_ text:String, count:Int) -> Bool {
        ["已导入 \(count) 条规则","Imported \(count) rules","已匯入 \(count) 條規則"].contains(text)
    }
    static func isFile(_ text:String, file:URL) -> Bool {
        [file.path,file.absoluteString,file.lastPathComponent,file.deletingPathExtension().lastPathComponent].contains(text)
    }
}

// Only the verified application and its newly opened panel may receive
// focus. If the user moves to another app, do not keep taking focus back.
struct PanelFocus {
    enum Step:Equatable { case proceed, activate, wait, stop }
    private var attempts = 0
    private var next = 0.0
    mutating func step(at time:TimeInterval, focused:Bool, modal:Bool, related:Bool) -> Step {
        guard related else { return .stop }
        if modal { return .wait }
        if focused { return .proceed }
        guard attempts < 4, time >= next else { return .wait }
        next = time + [0.10,0.20,0.40,0.80][attempts]
        attempts += 1
        return .activate
    }
}

// All blocking AX calls and bounded waits run off the main thread.
final class LuLuPanel {
    let target:NSRunningApplication
    let app:AXUIElement
    let quiet:QuietFocus?
    private var ownedPanel:AXUIElement?
    init(_ target:NSRunningApplication,quiet:QuietFocus? = nil) {
        self.quiet = quiet
        self.target = target
        app = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(app,0.7)
    }
    // Open panels may be delivered via a remote AppKit view. Query all
    // window references of the verified application, never a global focus.
    var windows:[AXUIElement] {
        var result = app.many("AXWindows")
        func add(_ w:AXUIElement?) {
            if let w, !result.contains(where:{ $0.same(w) }) { result.append(w) }
        }
        add(app.one("AXFocusedWindow")); add(app.one("AXMainWindow"))
        if let focus = app.one("AXFocusedUIElement") {
            add(focus.one("AXTopLevelUIElement")); add(focus.one("AXWindow"))
        }
        for w in app.children where ["AXWindow","AXSheet","AXDialog"].contains(w.role) { add(w) }
        return result
    }
    func isPanel(_ w:AXUIElement) -> Bool {
        PanelMatch.isPanel(id:w.identifier,role:w.role,title:w.title)
    }
    var relatedFront:Bool {
        if let quiet { return quiet.safe }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        return pid == target.processIdentifier || pid == getpid()
    }
    // A quiet attempt is confined to the one verified, newly created open
    // panel. Never activate LuLu, raise a window, or set focus in this path.
    func hasFocus(_ panel:AXUIElement) -> Bool {
        if quiet != nil {
            guard relatedFront, !target.isTerminated, panel.same(ownedPanel), isPanel(panel) else { return false }
            let panels = windows.filter(isPanel)
            return panels.count == 1 && panel.same(panels.first)
        }
        guard !target.isTerminated, relatedFront, app.flag("AXFrontmost") || target.isActive else { return false }
        if let focus = app.one("AXFocusedWindow") {
            if panel.same(focus) { return true }
            // AppKit can return a second AX proxy for the same remote panel.
            guard focus.identifier == "open-panel", panel.identifier == "open-panel", isPanel(focus) else { return false }
            let found = app.many("AXWindows").filter(isPanel)
            return found.count == 1 && found[0].same(panel)
        }
        return panel.flag("AXFocused") || panel.same(app.one("AXMainWindow"))
    }
    func handoff() {
        guard quiet == nil, relatedFront, !target.isTerminated else { return }
        DispatchQueue.main.sync {
            guard self.relatedFront, !self.target.isTerminated else { return }
            if NSApp.isActive {
                NSApp.yieldActivation(to:self.target)
                _ = self.target.activate(from:.current,options:[])
            } else if !self.target.isActive {
                _ = self.target.activate(options:[])
            }
        }
    }
    func acquire(_ panel:AXUIElement) throws {
        if quiet != nil {
            guard relatedFront else { throw EditorInterruption.input }
            guard hasFocus(panel), sheet(panel) == nil else { throw EditorInterruption.panel }
            return
        }
        var retry = PanelFocus()
        let start = SyncTiming.now
        repeat {
            guard AXIsProcessTrusted(), !target.isTerminated else { break }
            let focused = hasFocus(panel)
            switch retry.step(at:SyncTiming.now-start,focused:focused,modal:sheet(panel) != nil,related:relatedFront) {
            case .proceed: return
            case .stop: throw EditorInterruption.left
            case .wait: break
            case .activate:
                guard windows.contains(where:panel.same), isPanel(panel), relatedFront else { break }
                if !target.isActive || !app.flag("AXFrontmost") { handoff() }
                guard relatedFront, sheet(panel) == nil else { break }
                if !app.flag("AXFrontmost") {
                    AXUIElementSetAttributeValue(app,"AXFrontmost" as CFString,kCFBooleanTrue)
                }
                if !hasFocus(panel), relatedFront {
                    panel.act("AXRaise")
                    // Don't set a remote view as the application's focused window.
                    var owner:pid_t = 0
                    if AXUIElementGetPid(panel,&owner) == .success, owner == target.processIdentifier {
                        AXUIElementSetAttributeValue(app,"AXFocusedWindow" as CFString,panel)
                    }
                }
            }
            Thread.sleep(forTimeInterval:0.030)
        } while SyncTiming.now-start < 2.0
        throw FlowError.issue("未能聚焦 LuLu 文件窗口。请处理已有弹窗后重试同步。")
    }
    func button(_ panel:AXUIElement, open:Bool) -> AXUIElement? {
        func valid(_ e:AXUIElement) -> Bool {
            e.role == "AXButton" && PanelMatch.isButton(id:e.identifier,title:e.title,open:open)
        }
        if let b = panel.one(open ? "AXDefaultButton" : "AXCancelButton"), valid(b) { return b }
        return panel.find(valid,maxDepth:6)
    }
    func openButton(_ panel:AXUIElement) -> AXUIElement? { button(panel,open:true) }
    func cancelPanel(_ panel:AXUIElement) {
        guard !target.isTerminated, windows.contains(where:{ panel.same($0) }), isPanel(panel) else { return }
        if wait(0.5,{self.sheet(panel) == nil ? true : nil}) != nil { button(panel,open:false)?.act() }
    }
    func wait<T>(_ duration:Double = 3, _ query:()->T?) -> T? {
        let limit = ProcessInfo.processInfo.systemUptime + duration
        repeat {
            if target.isTerminated || !AXIsProcessTrusted() { return nil }
            if let answer = query() { return answer }
            Thread.sleep(forTimeInterval:0.035)
        } while ProcessInfo.processInfo.systemUptime < limit
        return nil
    }
    func openMenu() throws -> AXUIElement {
        guard let bar = app.one("AXExtrasMenuBar"), bar.children.count == 1,
              let item = bar.children.first, item.role == "AXMenuBarItem" else {
            throw FlowError.issue("未找到 LuLu 菜单，请显示菜单栏图标后重试。")
        }
        // AppKit may expose a permanently attached submenu while the status
        // item is idle. Only a user selection or active LuLu indicates use.
        let alreadyOpen = item.children.first(where:{ $0.role == "AXMenu" })
        if quiet != nil {
            guard relatedFront else { throw EditorInterruption.input }
            guard !target.isActive, !item.flag("AXSelected"),
                  alreadyOpen?.children.contains(where: { $0.flag("AXSelected") }) != true
            else { throw EditorInterruption.menu }
        }
        if alreadyOpen == nil { item.act() }
        guard let menu = wait(2,{ item.children.first(where: { $0.role == "AXMenu" }) }) else {
            throw FlowError.issue("无法展开 LuLu 菜单，请检查菜单栏图标是否可见。")
        }
        return menu
    }
    func isRules(_ w:AXUIElement) -> Bool {
        w.string("AXIdentifier") == "Rules" || ["LuLu 规则","LuLu Rules","LuLu 規則"].contains(w.title)
    }
    func openImport(profile:String = ManagedProfile.name) throws -> AXUIElement {
        let old = windows
        guard relatedFront else { throw EditorInterruption.input }
        guard !old.contains(where:{ isPanel($0) || $0.flag("AXModal") || $0.children.contains { $0.role == "AXSheet" } }) else {
            throw FlowError.issue("请先处理 LuLu 已打开的对话框。")
        }
        let menu = try openMenu()
        var pressed = false
        defer { if !pressed { menu.act("AXCancel") } }
        let entries = menu.children
        guard entries.contains(where:{ PanelMatch.isProfile($0.title,name:profile) }),
              entries.contains(where:{ ["LuLu: 启用","LuLu: 可用","LuLu: enabled","LuLu: 已啟用"].contains($0.title) }),
              let rules = entries.first(where:{ $0.role == "AXMenuItem" && ["规则","Rules","規則"].contains($0.title) }) else {
            throw FlowError.issue("LuLu 菜单没有显示目标配置或过滤未启用。")
        }
        func importItem() -> AXUIElement? {
            rules.children.first(where:{$0.role == "AXMenu"})?.children.first {
                $0.role == "AXMenuItem" && PanelMatch.isImport($0.title) && $0.flag("AXEnabled")
            }
        }
        guard relatedFront else { throw EditorInterruption.input }
        if importItem() == nil { rules.act() }
        let entry = wait(1.5,importItem)
        guard relatedFront else { throw EditorInterruption.input }
        guard let command = entry, command.submitOnce() else {
            throw FlowError.issue("未找到 LuLu 的「规则 → 导入」菜单。")
        }
        pressed = true
        let panel = wait(6,{ () -> AXUIElement? in
            let candidates = self.windows.filter { w in self.isPanel(w) && !old.contains(where:{w.same($0)}) }
            for w in candidates {
                if self.openButton(w) != nil && self.button(w,open:false) != nil { return w }
            }
            return nil
        })
        guard let panel else {
            let visible = windows.filter(isPanel)
            if let p = visible.first {
                let missing = openButton(p) == nil ? "打开" : "取消"
                throw FlowError.issue("在 LuLu 文件框中未找到「" + missing + "」按钮，请先取消弹窗后重试。")
            }
            throw FlowError.issue("未收到 LuLu 的打开面板，请关闭已有弹窗后重试。")
        }
        ownedPanel = panel
        return panel
    }
    func sheet(_ panel:AXUIElement) -> AXUIElement? {
        if let child = panel.children.first(where:{$0.role == "AXSheet"}) { return child }
        return windows.first { $0.role == "AXSheet" && !$0.same(panel) }
    }
    func trace(_ label:String,_ panel:AXUIElement) {
        // Store control roles only. Never store paths, text contents or user filenames.
        func kind(_ item:AXUIElement?) -> String {
            guard let e = item else { return "-" }
            let known = ["open-panel","GoToWindow","PathTextField","OKButton","CancelButton"]
            let id = known.contains(e.identifier) ? e.identifier : (e.identifier.isEmpty ? "-" : "other")
            var pid:pid_t = 0; AXUIElementGetPid(e,&pid)
            return e.role+"/"+id+(pid == target.processIdentifier ? "/app" : "/remote")
        }
        var items = [label,"panel="+kind(panel),"focus="+kind(app.one("AXFocusedUIElement")),
                     "window="+kind(app.one("AXFocusedWindow")),"sheet="+kind(sheet(panel))]
        if let go = sheet(panel) {
            _ = go.find({ e in
                if items.count < 20 { items.append(kind(e)) }
                return false
            },maxDepth:6)
        }
        PanelLog.append(items.joined(separator:" "))
    }
    // Use the actual file list. No simulated keystrokes or global focus.
    struct Item {
        let list:AXUIElement
        let row:AXUIElement
        let tag:String
        var attribute:String { row.role == "AXRow" ? "AXSelectedRows" : "AXSelectedChildren" }
    }
    // Batch the properties of a row or cell into a single AX message.
    // Missing attributes are returned as placeholders. Fall back to single
    // reads on providers that do not implement the multi-attribute API.
    func containsFile(_ row:AXUIElement,file:URL) -> Bool {
        let keys = ["AXURL","AXFilename","AXValue","AXTitle","AXDescription","AXIdentifier","AXRole"]
        var nodes = [(row,0)], index = 0
        while index < nodes.count && index < 220 {
            let (node,depth) = nodes[index]
            index += 1
            var raw:CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(node,keys as CFArray,[],&raw)
            let batch = raw as? [Any]
            let values:[Any]
            if status == .success, let batch, batch.count == keys.count {
                values = batch
            } else {
                values = keys.map { node.read($0) ?? NSNull() }
            }
            if let url = values[0] as? URL, url.isFileURL {
                let path = url.standardizedFileURL.path
                if path == file.path || path == liveLink?.path { return true }
            }
            for value in values.dropLast() {
                guard let text = (value as? String) ?? (value as? NSAttributedString)?.string, !text.isEmpty else { continue }
                if PanelMatch.isFile(text,file:file) { return true }
                if let link = liveLink, PanelMatch.isFile(text,file:link) { return true }
            }
            let role = values.last as? String ?? node.role
            if depth < 6, !["AXTable","AXOutline","AXList","AXBrowser","AXGrid"].contains(role) {
                nodes += node.children.prefix(70).map { ($0,depth+1) }
            }
        }
        return false
    }
    private var searchedFocused = false
    var pages = PanelPages()
    var sawRows = false
    var panelReady:TimeInterval?
    func locate(_ panel:AXUIElement,file:URL,deadline:TimeInterval) -> Item? {
        guard hasFocus(panel), sheet(panel) == nil else { return nil }
        var containers = [AXUIElement]()
        func add(_ element:AXUIElement) {
            guard ["AXOutline","AXList","AXTable","AXGrid","AXBrowser","AXCollection","AXScrollArea"].contains(element.role),
                !containers.contains(where:{$0.same(element)}) else { return }
            containers.append(element)
        }
        if let focused = app.one("AXFocusedUIElement"), panel.same(focused.one("AXWindow")) { add(focused) }
        // The file table normally has focus. Only walk the additional
        // containers if the focused list did not yield our exact filename.
        let quick = containers.first
        if quick == nil || searchedFocused {
            _ = panel.find({ node in add(node); return false },maxDepth:15)
        }
        searchedFocused = true
        var details = [String]()
        for list in containers {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            let role = list.role
            var count = 0
            let id = Int(bitPattern:CFHash(list))
            let full = AXUIElementGetAttributeValueCount(list,"AXRows" as CFString,&count) == .success && count > 0
            var rows = [AXUIElement]()
            if full {
                let range = pages.next(list:id,count:count)
                var batch:CFArray?
                if AXUIElementCopyAttributeValues(list,"AXRows" as CFString,range.lowerBound,range.count,&batch) == .success {
                    rows = batch as? [AXUIElement] ?? []
                }
            }
            var onlyVisible = false
            if rows.isEmpty {
                var all = list.many("AXRows")
                if all.isEmpty {
                    all = list.children.filter { ["AXRow","AXCell","AXGroup","AXButton","AXImage","AXLayoutItem","AXStaticText"].contains($0.role) }
                }
                if all.isEmpty { all = list.many("AXVisibleRows"); onlyVisible = true }
                count = all.count
                rows = Array(all[pages.next(list:id,count:count)])
            }
            if role == "AXScrollArea", rows.first?.role != "AXRow" { continue }
            if !rows.isEmpty { sawRows = true }
            details.append(role+"-"+String(count))
            for row in rows {
                if ProcessInfo.processInfo.systemUptime >= deadline { return nil }
                guard containsFile(row,file:file) else { continue }
                let tag = role+"/"+row.role
                PanelLog.append("found "+tag)
                return Item(list:list,row:row,tag:tag)
            }
            if onlyVisible && !rows.isEmpty && hasFocus(panel) && sheet(panel) == nil {
                list.act("AXScrollDownByPage")
            }
        }
        let summary = details.joined(separator:",")
        if summary != lastLists { PanelLog.append("lists "+summary); lastLists = summary }
        return nil
    }
    var lastLists:String?
    var liveLink:URL?
    var selection:Item?
    func matches(_ item:Item,file:URL) -> Bool {
        containsFile(item.row,file:file)
    }
    func hasSelection(_ panel:AXUIElement,file:URL) -> Bool {
        guard let item = selection, matches(item,file:file) else { return false }
        for attr in [item.attribute,"AXSelectedChildren","AXSelectedRows","AXSelectedCells"] {
            let rows = item.list.many(attr)
            if rows.count > 1 { return false }
            if let selected = rows.first {
                return selected.same(item.row) || containsFile(selected,file:file)
            }
        }
        return item.row.flag("AXSelected")
    }
    func choose(_ file:URL,in panel:AXUIElement,check:()throws->Void) throws {
        try acquire(panel)
        panelReady = SyncTiming.now
        trace("ready",panel)
        let deadline = SyncTiming.now + (quiet == nil ? 12 : 4)
        var found:Item?
        while SyncTiming.now < deadline, AXIsProcessTrusted(), !target.isTerminated {
            if !hasFocus(panel) || sheet(panel) != nil { try acquire(panel) }
            if let item = locate(panel,file:file,deadline:deadline) { found = item; break }
            Thread.sleep(forTimeInterval:0.035)
        }
        guard let item = found else {
            trace("no-item",panel)
            if quiet != nil { throw EditorInterruption.panel }
            throw FlowError.issue(sawRows ? "在限定时间内未找到本次链接，请确认 LuLu 文件窗口显示桌面后重试。" : "无法读取 LuLu 的文件列表，请检查窗口和桌面访问权限。")
        }
        try check()
        guard relatedFront else { throw EditorInterruption.input }
        guard hasFocus(panel), sheet(panel) == nil, matches(item,file:file) else {
            throw FlowError.issue("文件列表已变化，已取消。")
        }
        selection = item
        item.row.act("AXScrollToVisible")
        let options:[(AXUIElement,String,CFTypeRef)] = [
            (item.list,item.attribute,[item.row] as CFArray),
            (item.row,"AXSelected",kCFBooleanTrue),
            (item.list,"AXSelectedChildren",[item.row] as CFArray),
            (item.row,"AXFocused",kCFBooleanTrue)
        ]
        for (e,attr,value) in options {
            if quiet != nil && attr == "AXFocused" { continue }
            guard hasFocus(panel), sheet(panel) == nil, matches(item,file:file) else {break}
            let result = AXUIElementSetAttributeValue(e,attr as CFString,value)
            PanelLog.append("select "+attr+"="+String(result.rawValue))
            if result == .attributeUnsupported || result == .notImplemented || result == .illegalArgument { continue }
            if wait(0.50,{ self.hasSelection(panel,file:file) && self.openButton(panel)?.flag("AXEnabled") == true ? true : nil }) != nil {
                return
            }
        }
        guard relatedFront else { throw EditorInterruption.input }
        if quiet != nil { throw EditorInterruption.panel }
        let state = "chosen="+String(hasSelection(panel,file:file))+" open="+String(openButton(panel)?.flag("AXEnabled")==true)
        PanelLog.append(state)
        throw FlowError.issue("已找到本次链接，但未确认文件被选中。未导入。")
    }
    func openSelected(_ file:URL,in panel:AXUIElement,check:()throws->Void) throws {
        try acquire(panel)
        try check()
        guard hasFocus(panel), sheet(panel) == nil, let open = openButton(panel), open.flag("AXEnabled"),
              hasSelection(panel,file:file) else {
            if !relatedFront { throw EditorInterruption.left }
            throw FlowError.issue("LuLu 窗口或所选文件变化，未确认打开。")
        }
        guard relatedFront else { throw EditorInterruption.input }
        // A timed-out Open may already be in flight. Never replay it.
        guard open.submitOnce() else {
            throw FlowError.issue("LuLu 窗口或所选文件变化，未确认打开。")
        }
    }
    func finish(count:Int, closeNewRules:Bool) {
        // Only dismiss the expected success notice, never an error or permission prompt.
        guard relatedFront, let alert = wait(0.85,{ self.windows.first { w in
            w.find({ $0.role == "AXStaticText" && PanelMatch.isSuccess($0.string("AXValue"),count:count) },maxDepth:5) != nil
        } }) else { return }
        guard let button = alert.find({ $0.role == "AXButton" && ["OK","好","确定","確定"].contains($0.title) },maxDepth:5),
              relatedFront, button.submitOnce() else { return }
        if closeNewRules, relatedFront, let rules = wait(0.55,{ self.windows.first(where:self.isRules) }),
           relatedFront, !rules.flag("AXModal"), sheet(rules) == nil { rules.one("AXCloseButton")?.act() }
    }
}

// LuLu 4.6.0 opens its chooser at the Desktop. The JSON is only stored in
// Application Support. Expose a random, short-lived link and never replace a file.
struct ImportLink {
    let file:URL
    let link:URL
    init(file:URL,directory:URL) throws {
        let name = file.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("FlowGuard-"), UUID(uuidString:String(name.dropFirst("FlowGuard-".count))) != nil,
              file.pathExtension=="json", file.resolvingSymlinksInPath().path==file.path,
              file.deletingLastPathComponent().standardizedFileURL.path != directory.standardizedFileURL.path
        else { throw FlowError.issue("同步文件路径不符合要求。") }
        self.file = file
        link = directory.appendingPathComponent(file.lastPathComponent)
    }
    // The user explicitly requested a shortcut to a verified manual draft.
    // Only the shortcut is temporary. Never remove the original export.
    init(manualDraft:URL, directory:URL) throws {
        guard manualDraft.lastPathComponent == ManagedProfile.name + ".json",
              manualDraft.resolvingSymlinksInPath().path == manualDraft.path,
              manualDraft.deletingLastPathComponent().path != directory.resolvingSymlinksInPath().path else {
            throw FlowError.issue("草稿路径异常，请重新生成。")
        }
        file = manualDraft
        link = directory.appendingPathComponent("FlowGuard-" + UUID().uuidString.prefix(8) + ".json")
    }
    func add() throws {
        do { try FileManager.default.createSymbolicLink(atPath:link.path,withDestinationPath:file.path) }
        catch { throw FlowError.issue("无法创建本次临时链接，请在系统设置的「文件与文件夹」里允许 FlowGuard 访问桌面。") }
    }
    func verify() throws {
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath:link.path)
        guard destination == file.path, link.resolvingSymlinksInPath().path == file.path else {
            throw FlowError.issue("本次桌面链接目标变化，已停止。")
        }
    }
    func remove() {
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath:link.path)) == file.path else { return }
        // unlink only removes the link itself, never its target or a directory.
        if unlink(link.path) != 0 { PanelLog.append("link cleanup failed") }
        else { PanelLog.append("link removed") }
    }
}

enum LuLuImport {
    static func run(_ file:URL, bytes:Data, before:Firewall, plan:Policy.SetOfRules) throws -> Firewall {
        try submit(file,bytes:bytes,before:before,plan:plan,initial:false)
    }
    static func submit(_ file:URL, bytes:Data, before:Firewall, plan:Policy.SetOfRules, initial:Bool, free:FreeTransfer? = nil) throws -> Firewall {
        let destination = free == nil ? ManagedProfile.name : FreePolicy.name
        if let free {
            guard !initial, free.after == plan else { throw FlowError.issue("自由模式请求已变化。") }
            try free.check(before,expected:free.before)
        } else {
            try ManagedProfile.validate(plan)
            if initial { try SetupSafety.bootstrap(before,plan:plan) }
            else { try SyncGuard.validate(before) }
        }
        guard before.profile == destination, before.installed != nil,
              try JSONDecoder().decode(Policy.SetOfRules.self,from:bytes) == plan else {
            throw FlowError.issue("目标配置或规则不符，未打开 LuLu。")
        }
        guard AXIsProcessTrusted() else { throw FlowError.issue("请在「辅助功能」中允许 FlowGuard。") }
        let target = try LuLuTarget.running()
        let quiet = try QuietFocus.permitted && !initial && free?.creating != true
            ? QuietFocus(target:target.processIdentifier) : nil
        let ui = LuLuPanel(target,quiet:quiet)
        let alreadyShowingRules = ui.windows.contains(where:ui.isRules)
        let previous = NSWorkspace.shared.frontmostApplication
        defer {
            // Do not steal focus if the user has moved on to a different app.
            if let quiet { quiet.restoreIfNeeded() }
            else if !alreadyShowingRules, let previous, previous != target, !previous.isTerminated, target.isActive {
                DispatchQueue.main.async {
                    if target.isActive, previous.processIdentifier == getpid(),
                       NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier {
                        _ = previous.activate(options:[])
                    }
                }
            }
        }
        guard ui.relatedFront else { throw EditorInterruption.input }
        guard let desktop = FileManager.default.urls(for:.desktopDirectory,in:.userDomainMask).first else {
            throw FlowError.issue("无法确定本机桌面路径。")
        }
        let shortcut = try ImportLink(file:file,directory:desktop)
        try shortcut.add()
        defer { shortcut.remove() }
        ui.liveLink = shortcut.link
        PanelLog.append("link ready")
        func check() throws {
            try shortcut.verify()
            guard AXIsProcessTrusted(), !target.isTerminated,
                  try LuLuTarget.running().processIdentifier == target.processIdentifier,
                  file.resolvingSymlinksInPath().path == file.path,
                  try Data(contentsOf:file) == bytes else {
                throw FlowError.issue("无法确认 LuLu 或待导入文件，已停止。")
            }
            if let free { try free.verifyIdentities() } else { try SetupSafety.identities(plan) }
            let observed = Firewall.inspect(nil)
            if let free { try free.check(observed,expected:free.before) }
            else if initial { try SetupSafety.bootstrap(observed,plan:plan,previous:before) }
            else { try SyncGuard.unchanged(observed,since:before) }
        }
        try check()
        PanelLog.append("import begin count=\(plan.count)")
        let began = SyncTiming.now
        guard ui.relatedFront else { throw EditorInterruption.input }
        if quiet == nil { ui.handoff() }
        let panel = try ui.openImport(profile:destination)
        let selected:TimeInterval
        do {
            try ui.choose(file,in:panel,check:check)
            selected = SyncTiming.now
            try ui.openSelected(file,in:panel,check:check)
        } catch {
            ui.trace("cancel",panel)
            ui.cancelPanel(panel)
            throw error
        }
        guard var result = ui.wait(5,{
            let state = Firewall.inspect(plan)
            return state.profile == destination && state.matches ? state : nil
        }) else { throw ReadbackIssue.notYetMatched }
        if let free { try free.check(result,expected:plan) }
        else if initial { try SetupSafety.beforeDeny(result,plan) }
        else { try SyncGuard.verify(result,plan) }
        PanelLog.append("readback count=\(plan.count)")
        let verified = SyncTiming.now
        if let ready = ui.panelReady {
            result.importTiming = ImportTiming(window:ready-began, selection:selected-ready, readback:verified-selected)
        }
        ui.finish(count:plan.count,closeNewRules:!alreadyShowingRules)
        return result
    }
}
