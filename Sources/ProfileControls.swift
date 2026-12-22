import AppKit
import ApplicationServices

enum ProfileCheck {
    static let root = URL(fileURLWithPath:"/Library/Objective-See/LuLu",isDirectory:true)
    static let profiles = root.appendingPathComponent("Profiles",isDirectory:true)
    static let name = ManagedProfile.name
    static func valid(_ value:String) -> Bool {
        !value.isEmpty && ![".",".."].contains(value) &&
        !value.contains("/") && !value.contains(":") &&
        value.rangeOfCharacter(from:.controlCharacters) == nil
    }
    static func folder(_ value:String) throws -> URL {
        guard valid(value) else { throw FlowError.issue("无法识别配置名称。") }
        let url = value == "Default" ? root : profiles.appendingPathComponent(value,isDirectory:true)
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else {
            throw FlowError.issue("配置路径异常，已停止。")
        }
        return url
    }
    static func exists(_ value:String) throws -> Bool {
        let candidate = try folder(value)
        let fm = FileManager.default
        if value != "Default" {
            if !fm.fileExists(atPath:profiles.path) { return false }
            let names = try fm.contentsOfDirectory(atPath:profiles.path).filter { $0.caseInsensitiveCompare(value) == .orderedSame }
            if names.isEmpty { return false }
            guard names == [value] else { throw FlowError.issue("发现近似名称的配置，请先核对。") }
        }
        for file in ["preferences.plist","rules.plist"] {
            let f = candidate.appendingPathComponent(file)
            guard f.resolvingSymlinksInPath().path == f.path, fm.isReadableFile(atPath:f.path) else {
                throw FlowError.issue("无法核实原有配置，请检查 LuLu。")
            }
        }
        return true
    }
    static func current() throws -> String {
        let path = try folder("Default").appendingPathComponent("preferences.plist")
        guard path.resolvingSymlinksInPath().path == path.path else { throw FlowError.issue("无法确认当前配置。") }
        let dict = try NSDictionary(contentsOf:path,error:())
        guard let entry = dict["currentProfile"] else { return "Default" }
        guard let raw = entry as? String else { throw FlowError.issue("配置标记异常。") }
        let n = URL(fileURLWithPath:raw).lastPathComponent
        guard n != "Default", try folder(n).path == raw else { throw FlowError.issue("未知的配置路径。") }
        return n
    }
    static func allowedTransition(from:String,to:String,origin:String) -> Bool {
        valid(origin) && origin.caseInsensitiveCompare(name) != .orderedSame &&
        ((from == origin && to == name) || (from == name && to == origin))
    }
}

private extension AXUIElement {
    var labelText:String { [title,string("AXValue"),string("AXDescription")].first { !$0.isEmpty } ?? "" }
    var screenPoint:CGPoint? {
        guard let item = read("AXPosition"), CFGetTypeID(item) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(item as! AXValue,.cgPoint,&point) else { return nil }
        return point
    }
    func labelled(_ roles:Set<String>, _ names:[String]) -> AXUIElement? {
        find { e in
            roles.contains(e.role) && (names.contains(e.title) || names.contains(e.string("AXValue")) || names.contains(e.string("AXDescription")))
        }
    }
    func controls(_ roleName:String) -> [AXUIElement] {
        var result:[AXUIElement] = []
        _ = find { e in
            if e.role == roleName { result.append(e) }
            return false
        }
        return result
    }
    func popup(_ values:[String]) -> AXUIElement? {
        labelled(["AXPopUpButton","AXMenuButton"],values)
    }
}

// Operate only inside the signed LuLu process. Never use mouse coordinates,
// global shortcuts, clipboard or a daemon connection. Each press is single-shot.
final class ProfileControls {
    let ui:LuLuPanel
    private var ownWindow:AXUIElement?
    private let names = ["设置","Settings","Preferences"]
    init() throws {
        guard AXIsProcessTrusted() else { throw FlowError.issue("请先授权辅助功能。") }
        ui = LuLuPanel(try LuLuTarget.running())
    }
    private func verify(_ expected:String) throws {
        guard AXIsProcessTrusted(), !ui.target.isTerminated,
              try LuLuTarget.running().processIdentifier == ui.target.processIdentifier,
              try ProfileCheck.current() == expected else { throw FlowError.issue("LuLu 状态或配置已改变，已停止操作。") }
    }
    private func fail(_ message:String) -> FlowError {
        // Caller supplies only fixed control labels, never application or profile names.
        FlowError.issue("LuLu · " + message)
    }
    private func item(_ menu:AXUIElement, _ names:[String]) -> AXUIElement? {
        let candidates = menu.children.filter { $0.role == "AXMenuItem" && names.contains($0.title) && $0.flag("AXEnabled") }
        return candidates.count == 1 ? candidates[0] : nil
    }
    private func submenu(_ menu:AXUIElement,_ names:[String]) throws -> AXUIElement {
        guard let parent = item(menu,names) else { throw fail("找不到「" + names[0] + "」菜单。") }
        func child() -> AXUIElement? { parent.children.first { $0.role == "AXMenu" && !$0.children.isEmpty } }
        if let e = child() { return e }
        parent.act()
        guard let result = ui.wait(1.6,child) else { throw fail("无法展开「" + names[0] + "」。") }
        return result
    }
    private func command(_ current:String, menus:[[String]], action:[String], check:()throws->Void = {}) throws {
        try verify(current)
        guard !ui.windows.contains(where:{ ui.isPanel($0) || $0.flag("AXModal") || $0.children.contains { $0.role == "AXSheet" } })
        else { throw fail("请先处理打开的 LuLu 对话框。") }
        let top = try ui.openMenu()
        var sent = false
        defer { if !sent { top.act("AXCancel") } }
        guard top.children.contains(where:{ PanelMatch.isProfile($0.title,name:current) }),
              top.children.contains(where:{ ["LuLu: 启用","LuLu: 可用","LuLu: enabled","LuLu: 已啟用"].contains($0.title) })
        else { throw fail("菜单未显示预期配置或过滤未启用。") }
        var sub = top
        for path in menus { sub = try submenu(sub,path) }
        guard let leaf = item(sub,action) else { throw fail("找不到「" + action[0] + "」选项。") }
        try verify(current)
        try check()
        sent = leaf.act()
        if !sent { throw fail("菜单操作未完成。") }
    }
    private func acknowledge(_ text:[String]) {
        _ = ui.wait(1.6) { () -> Bool? in
            for w in self.ui.windows where !self.ui.isPanel(w) {
                guard w.labelled(["AXStaticText"],text) != nil,
                      let button = w.labelled(["AXButton"],["OK","好","确定"]) else {continue}
                button.act()
                return true
            }
            return nil
        }
    }
    func select(from:String,to:String,origin:String,check:()throws->Void = {}) throws {
        guard ProfileCheck.allowedTransition(from:from,to:to,origin:origin), try ProfileCheck.exists(to) else {
            throw fail("不能切换到未核实的配置。")
        }
        try switchExisting(from:from,to:to,check:check)
    }
    func switchExisting(from:String,to:String,check:()throws->Void) throws {
        guard from != to, try ProfileCheck.exists(from), try ProfileCheck.exists(to), to != "默认" else {
            throw fail("不能切换到未核实的配置。")
        }
        if to == "Default", FileManager.default.fileExists(atPath:ProfileCheck.profiles.appendingPathComponent("默认").path) {
            throw fail("存在与默认配置同名的配置，需手动核对。")
        }
        let labels = to == "Default" ? ["默认","Default"] : [to]
        try command(from,menus:[["配置文件","Profiles"],["切换","Switch"]],action:labels,check:check)
        do {
            guard ui.wait(4,{ (try? ProfileCheck.current()) == to ? true : nil }) != nil else { throw fail("未确认配置切换。") }
            acknowledge(["配置文件已切换","Profile Switched"])
            try verify(to)
        } catch { throw SwitchSubmitted(error) }
    }
    private func preferences(_ source:String, profiles:Bool) throws -> AXUIElement {
        let old = ui.windows
        if profiles {
            try command(source,menus:[["配置文件","Profiles"]],action:["管理...","管理…","Manage...","Manage…"])
        } else {
            try command(source,menus:[],action:["设置...","设置…","Settings...","Settings…","Preferences...","Preferences…"])
        }
        guard let w = ui.wait(3,{ self.ui.windows.first { x in
            x.role == "AXWindow" && (self.names.contains(x.title) || x.find({$0.role == "AXToolbar"}) != nil)
        }}) else { throw fail("未找到设置窗口。") }
        if !old.contains(where:{ $0.same(w) }) { ownWindow = w }
        return w
    }
    private func finish() {
        guard let w = ownWindow, !w.flag("AXModal"), !w.children.contains(where:{$0.role=="AXSheet"}) else { return }
        w.one("AXCloseButton")?.act()
        ownWindow = nil
    }
    private func click(_ window:AXUIElement,_ labels:[String],_ current:String) throws {
        guard let button = ui.wait(2,{ window.labelled(["AXButton"],labels) }) else { throw fail("找不到「" + labels[0] + "」。") }
        try verify(current)
        guard button.flag("AXEnabled"),button.act() else { throw fail("无法点击「" + labels[0] + "」。") }
    }
    private func setCheck(_ sheet:AXUIElement,_ labels:[String], _ current:String, desired:Bool = true, check:()throws->Void = {}) throws {
        guard let label = ui.wait(2,{sheet.labelled(["AXStaticText","AXCheckBox"],labels)}), let pt = label.screenPoint else {
            throw fail("无法定位「" + labels[0] + "」。")
        }
        // The nib places an unlabelled checkbox beside a separate title.
        // Only a unique neighbour qualifies. No fixed screen locations.
        let candidates = sheet.controls("AXCheckBox").filter { candidate in
            if label.role == "AXCheckBox" { return label.same(candidate) }
            guard let p = candidate.screenPoint else { return false }
            return abs(p.y-pt.y) < 10 && p.x < pt.x && pt.x-p.x < 70
        }
        guard candidates.count == 1, let box = candidates.first, let value = box.read("AXValue") as? NSNumber else { throw fail("不能唯一确认「" + labels[0] + "」。") }
        if value.boolValue != desired {
            try verify(current)
            try check()
            guard box.flag("AXEnabled"), (box.read("AXValue") as? NSNumber)?.boolValue == !desired,
                  box.act(), ui.wait(1,{ (box.read("AXValue") as? NSNumber)?.boolValue == desired ? true : nil }) != nil else { throw fail("未确认「" + labels[0] + "」。") }
        }
    }
    static let allow = ["Allowed","已允许","允许"]
    static let deny = ["Blocked","已阻止","拒绝","阻止"]
    static let no = ["No","否"]
    static let yes = ["Yes","是"]
    private func choose(_ view:AXUIElement, from:[String], to:[String], current:String, check:()throws->Void = {}) throws {
        if view.popup(to) != nil { return }
        try verify(current)
        guard let button = view.popup(from), button.act(), let choice = ui.wait(2,{
            button.labelled(["AXMenuItem"],to)
        }) else { throw fail("无法定位「" + to[0] + "」选项。") }
        do {
            try verify(current)
            try check()
            guard choice.act(), ui.wait(2,{ view.popup(to) != nil ? true : nil }) != nil else { throw fail("未能确认「" + to[0] + "」。") }
        } catch { button.act("AXCancel"); throw error }
    }
    func create(from source:String, name:String = ProfileCheck.name, check:()throws->Void = {}) throws {
        guard [ProfileCheck.name,FreePolicy.name].contains(name) else { throw fail("不支持的专用配置。") }
        guard source != name, try !ProfileCheck.exists(name) else { throw fail("同名配置已存在，未覆盖。") }
        let w = try preferences(source,profiles:true)
        defer { finish() }
        try click(w,["添加配置文件","Add Profile"],source)
        guard let sheet = ui.wait(3,{
            w.find({$0.role == "AXSheet"}) ?? self.ui.windows.first(where:{ ["添加配置文件","Add Profile"].contains($0.title) })
        }), let field = sheet.find({$0.role=="AXTextField"}), field.string("AXValue").isEmpty else {
            throw fail("未找到新建配置的名称输入框。")
        }
        var submitted = false
        defer {
            if !submitted { sheet.labelled(["AXButton"],["取消","Cancel"])?.act() }
        }
        try verify(source)
        guard AXUIElementSetAttributeValue(field,"AXValue" as CFString,name as CFString) == .success,
              field.string("AXValue") == name else { throw fail("未能验证配置名称。") }
        let next = ["下一步","Next"]
        try click(sheet,next,source)
        try setCheck(sheet,["允许 DNS 流量","Allow DNS Traffic"],source)
        // LuLu serializes only changed fields. A missing allowLocalHost
        // defaults to true, even when the wizard shows it unchecked.
        // These two actions are scoped to the uncommitted profile sheet.
        try setCheck(sheet,Self.localhost,source)
        try setCheck(sheet,Self.localhost,source,desired:false)
        try click(sheet,next,source)
        try setCheck(sheet,["被动模式","Passive Mode"],source)
        try choose(sheet,from:Self.deny,to:Self.allow,current:source)
        try choose(sheet,from:Self.yes,to:Self.no,current:source)
        try click(sheet,next,source)
        guard ui.wait(2,{sheet.labelled(["AXStaticText"],["阻止列表：","Block List:","Allow List:"])}) != nil else { throw fail("未找到列表设置。") }
        try click(sheet,next,source)
        guard try !ProfileCheck.exists(name) else { throw fail("同名配置刚刚出现，已停止。") }
        try check()
        try click(sheet,["添加配置文件","Add Profile"],source)
        submitted = true
        do {
            guard ui.wait(5,{ (try? ProfileCheck.current()) == name ? true : nil }) != nil else { throw fail("未确认新配置。") }
            acknowledge(["已添加的配置文件","Added Profile"])
            try verify(name)
        } catch { throw SwitchSubmitted(error) }
    }
    static let localhost = ["允许 localhost 流量","Allow Localhost Traffic","Allow localhost Traffic"]
    private func showTab(_ w:AXUIElement, labels:[String], identifiers:[String]) throws {
        guard let toolbar = w.find({$0.role == "AXToolbar"}) else { throw fail("未找到设置工具栏。") }
        let buttons:Set<String> = ["AXButton","AXRadioButton","AXToolbarItem","AXGroup","AXCheckBox"]
        guard let tab = toolbar.labelled(buttons,labels) ?? toolbar.find({ buttons.contains($0.role) && identifiers.contains($0.identifier) })
        else { throw fail("未找到「" + labels[0] + "」标签。") }
        let action = tab.find { ["AXButton","AXRadioButton","AXCheckBox"].contains($0.role) } ?? tab
        try verify(ManagedProfile.name)
        guard action.act() else { throw fail("无法打开「" + labels[0] + "」。") }
    }
    // Resume a partially created profile, never alter a custom ruleset or Default.
    func normalizeLoopback(_ expected:Firewall) throws {
        let name = ManagedProfile.name
        func checkStock() throws {
            let actual = Firewall.inspect(nil)
            guard expected.mayNormalizeLoopback, actual.mayNormalizeLoopback,
                  let saved = expected.installed, let current = actual.installed, Policy.compare(saved,current) else {
                throw fail("修复前配置或默认规则发生变化。")
            }
        }
        try checkStock()
        let w = try preferences(name,profiles:false)
        defer { finish() }
        if w.labelled(["AXStaticText","AXCheckBox"],Self.localhost) == nil {
            try showTab(w,labels:["规则","Rules"],identifiers:["Rules"])
        }
        try setCheck(w,Self.localhost,name,desired:false,check:checkStock)
        guard ui.wait(2,{ Firewall.inspect(nil).canStageFirstImport ? true : nil }) != nil else {
            throw fail("未能确认专用配置已关闭 localhost。")
        }
    }
    func tighten(plan:Policy.SetOfRules) throws {
        let name = ProfileCheck.name
        func guardRules() throws {
            try SetupSafety.identities(plan)
            let state = Firewall.inspect(plan)
            guard state.profile == name, state.passiveAllow, state.setupIssue == nil, state.matches else {
                throw fail("导入结果或活动配置改变，未调整模式。")
            }
        }
        try guardRules()
        let w = try preferences(name,profiles:false)
        defer { finish() }
        if w.popup(Self.allow) == nil {
            try showTab(w,labels:["模式","Mode"],identifiers:["Modes","Mode"])
        }
        guard ui.wait(2,{ w.popup(Self.allow) }) != nil,
              w.popup(Self.no) != nil else { throw fail("请在专用配置的「模式」中检查被动模式。") }
        try choose(w,from:Self.allow,to:Self.deny,current:name,check:guardRules)
    }
}

// Signal only failures after LuLu accepted the exact change action.
struct SwitchSubmitted:LocalizedError {
    let errorDescription:String?
    init(_ error:Error) { errorDescription=error.localizedDescription }
}
