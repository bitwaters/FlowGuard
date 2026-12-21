import Foundation

extension Regression {
    static func checkLayout(_ root:URL) throws {
        let m = Model(base:root.appendingPathComponent("Layout"))
        m.startServices = false
        let f = try Fixture()
        m.client = f.service
        m.chooseMode(.manage)
        let a = Fixture.main, h = Fixture.helper, t = Fixture.terminal
        let service = Program(path:"/usr/libexec/fixture",name:"fixture")
        for (i,p) in [a,h,t,service].enumerated() {
            m.programs[p.id] = p; m.live[p.id] = [Int32(300+i)]
            if p.isMain { m.roots[p.ownerID] = p }
        }
        m.speed = [a.id:Traffic(down:15),h.id:Traffic(down:20),t.id:Traffic(down:21,up:400)]
        m.ledger.record([service.id:Traffic(up:900)])
        m.ledger.allowed[t.id] = t
        m.ledger.terminalTree = true; m.ledger.protectedPaths = [t.id]
        m.ledger.pinnedIdentities = [t.id:TerminalScope.identifier]
        let original = m.ledger.selection
        m.tab = .live
        check(m.visible().first?.id == a.ownerID,"monitor starts with grouped downloads, excluding upload")
        m.sortBy(.upload)
        check(m.visible().first?.id == t.ownerID,"upload sort")
        m.sortBy(.upload)
        check(m.visible().last?.id == t.ownerID,"repeat reverses sort")
        m.sortBy(.today)
        check(m.visible().first?.id == service.id,"daily usage sort")
        m.filter = 4
        check(m.visible().count == 2,"transferring filter includes helper")
        m.filter = 2
        check(m.visible().map(\.id) == [service.id],"service filter")
        m.filter = 6
        check(m.visible().isEmpty,"do not classify unverified transfers as blocked")
        m.filter = 0
        m.showDetails(t.ownerID); m.showDetails(a.ownerID)
        check(m.expanded == [a.ownerID],"opening a row folds the previous row")
        m.showDetails(a.ownerID)
        check(m.expanded.isEmpty,"fold a row by clicking again")
        m.query = "301"
        check(m.visible().map(\.id) == [a.ownerID],"helper PID finds its owner")
        m.tab = .library
        check(m.listSort == ProgramSort(column:.name),"independent library sort")
        m.query = ""; m.showDetails(service.id)
        m.switchTo(.live)
        check(m.expanded.isEmpty && m.listSort.column == .today,"navigation clears disclosure but keeps sort order")
        check(m.ledger.selection == original && m.ledger.includeTerminalCommands && f.destinations.isEmpty,
              "list interactions never edit locked programs, terminal scope or the firewall")
    }
}
