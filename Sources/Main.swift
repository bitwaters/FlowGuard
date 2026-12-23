import AppKit
import SwiftUI

@main
@MainActor final class FlowGuard: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let m = Model()
    var window:NSWindow!
    var status:NSStatusItem!
    let reminder = AssistantPanel()
    let popover = NSPopover()
    static func main() {
        let app = NSApplication.shared
        let delegate = FlowGuard()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        Theme.apply(UserDefaults.standard.string(forKey:"FlowGuardTheme") ?? "auto")
        let menu = NSMenu()
        let appMenu = NSMenu()
        let appItem = menu.addItem(withTitle:"FlowGuard 2.8.1",action:nil,keyEquivalent:"")
        menu.setSubmenu(appMenu,for:appItem)
        appMenu.addItem(withTitle:"显示主窗口",action:#selector(show),keyEquivalent:"1").target = self
        appMenu.addItem(withTitle:"设置…",action:#selector(preferences),keyEquivalent:",").target = self
        appMenu.addItem(withTitle:"隐藏 FlowGuard",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"退出 FlowGuard",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit = NSMenu()
        menu.setSubmenu(edit,for:menu.addItem(withTitle:"编辑",action:nil,keyEquivalent:""))
        edit.addItem(withTitle:"剪切",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:"复制",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"粘贴",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"全选",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        let profiles = NSMenu(title:"配置")
        profiles.delegate = self
        profiles.autoenablesItems = false
        menu.setSubmenu(profiles,for:menu.addItem(withTitle:"配置",action:nil,keyEquivalent:""))
        let view = NSMenu()
        menu.setSubmenu(view,for:menu.addItem(withTitle:"窗口",action:nil,keyEquivalent:""))
        view.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        view.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        NSApp.mainMenu = menu
        let host = NSHostingView(rootView:Dashboard(m:m))
        host.sizingOptions = [.minSize]
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:1140,height:710),
             styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.delegate = self
        window.title = "FlowGuard 2.8.1"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.contentView = host
        window.contentMinSize = NSSize(width:810,height:610)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("FlowGuardMain")
        m.backgroundReady = { QuietFocus.ready }
        m.editorInFront = { [weak self] in
            guard let window = self?.window, window.isVisible, !window.isMiniaturized,
                  NSApp.isActive, !NSApp.isHidden else { return false }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        }
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName:"shield.lefthalf.filled",accessibilityDescription:"FlowGuard 2.8.1")
        status.button?.imagePosition = .imageLeading
        status.button?.font = .monospacedDigitSystemFont(ofSize:11,weight:.medium)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView:MenuCard(m:m,select:{ [weak self] profile in self?.offerSwitch(profile) }) { [weak self] tab in
            guard let self else { return }
            self.popover.performClose(nil)
            if !self.m.showReview && !self.m.wizard { self.m.switchTo(tab) }
            self.show()
        })
        status.button?.target = self
        status.button?.action = #selector(togglePopover)
        m.statusUpdate = { [weak self] text in
            let visible = UserDefaults.standard.object(forKey:"FlowGuardShowSpeed") as? Bool ?? true
            self?.status.button?.title = (self?.m.featuredService != nil ? " ! " : "") + (visible ? " " + text : "")
        }
        m.assistantPopup = { [weak self] item in
            guard let self else { return }
            self.reminder.close()
            guard let item, self.window.attachedSheet == nil else { return }
            self.reminder.show(item,context:self.m.originSummary(item)) { [weak self] in
                guard let self, self.m.featuredService == item, !self.m.wizard, self.window.attachedSheet == nil else { return }
                self.m.viewBlock(item); self.show()
            }
        }
        m.start()
        if !m.wizard && m.managing && m.ledger.preferFree == true && m.ledger.freeBook == nil &&
           !m.strictActive && LuLuInstaller.absent(Firewall.app) {
            m.settings(.protection)
        }
        menuNeedsUpdate(profiles)
        show()
    }
    // The menu bar and status item share the same stable, window-backed
    // confirmation. A transient status popup can close when LuLu gets focus.
    func menuNeedsUpdate(_ menu:NSMenu) {
        menu.removeAllItems()
        let panel = menu.addItem(withTitle:"显示菜单栏面板",action:#selector(togglePopover),keyEquivalent:"p")
        panel.keyEquivalentModifierMask = [.command,.shift]
        panel.target = self
        panel.isEnabled = !m.wizard && window.attachedSheet == nil
        if m.managing && !m.wizard {
            menu.addItem(.separator())
            for profile in m.sortedProfiles {
                let label = m.profileTitle(profile.name)
                let name = (label == profile.name ? label : label + " (" + profile.name + ")")
                let item = menu.addItem(withTitle:name + "  ·  " + String(profile.count) + " 条",action:#selector(pick(_:)),keyEquivalent:"")
                item.representedObject = profile.name
                item.image = NSImage(systemSymbolName:profile.icon,accessibilityDescription:nil)
                item.target = self
                item.state = profile.name == m.firewall.profile ? .on : .off
                item.isEnabled = item.state != .on && !m.syncing && window.attachedSheet == nil
            }
            menu.addItem(.separator())
            let manage = menu.addItem(withTitle:"管理配置…",action:#selector(profileSettings),keyEquivalent:"")
            manage.isEnabled = window.attachedSheet == nil
            manage.target = self
        }
    }
    @objc func profileSettings() {
        show()
        if m.managing && !m.wizard { m.settings(.profiles) }
    }
    @objc func pick(_ item:NSMenuItem) {
        guard let name = item.representedObject as? String, let profile = m.profiles.items.first(where:{$0.name == name}) else {
            show(); m.error = "配置已变化，请重新选择。"; return
        }
        offerSwitch(profile)
    }
    private func offerSwitch(_ profile:SavedProfile) {
        popover.performClose(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        show()
        guard window.attachedSheet == nil, !m.wizard else { return }
        m.requestProfile(profile)
    }
    @objc func togglePopover() {
        guard let button = status.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else {
            m.inspect()
            if button.window?.isVisible == true {
                popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
            } else { profileSettings() }
        }
    }
    @objc func preferences() {
        if !m.wizard { m.switchTo(.setup) }
        show()
    }
    @objc func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func applicationDidResignActive(_ notification:Notification) { m.editorLeft() }
    func windowDidMiniaturize(_ notification:Notification) { m.editorLeft() }
    func windowWillClose(_ notification:Notification) { m.editorLeft() }
    func applicationDidBecomeActive(_ notification:Notification) { m.resumeWhenReady() }
    func windowDidBecomeKey(_ notification:Notification) { m.resumeWhenReady() }
    func windowDidDeminiaturize(_ notification:Notification) { m.resumeWhenReady() }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        guard sender === window, m.wizard else { return true }
        if m.ledger.mode == nil {
            // No mode means there is no background monitor to keep running.
            NSApp.terminate(sender)
        } else {
            m.wizard = false
        }
        return false
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool { show(); return true }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if m.installTask != nil {
            m.installTask?.cancel()
            Task { @MainActor in
                await m.installTask?.value
                sender.reply(toApplicationShouldTerminate:!m.blocksQuit)
            }
            return .terminateLater
        }
        guard !m.blocksQuit else {
            m.notice = "正在核对或提交联网权限，完成后可退出。"
            return .terminateCancel
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification:Notification) {
        m.stopAssistant(); m.streamTimer?.invalidate(); m.clearManualLink(); m.timer?.invalidate(); m.watch.cancel(); m.catalogWatch.stop(); m.save()
    }
}
