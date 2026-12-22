import Foundation

// A free profile already permits unknown programs. Never enter a profile that
// denies a lock, even briefly. The only extra permits managed here must match
// the user's confirmed strict revision exactly, including signing identities.
struct LockRefresh:Codable,Equatable {
    typealias Rules = Policy.SetOfRules
    let before:Rules
    let after:Rules
    let protectedKeys:Set<String>
    var added:[String] { after.keys.filter { before[$0]==nil }.compactMap{after[$0]?.first?.name}.sorted() }
    var removed:[String] { before.keys.filter{ after[$0]==nil }.compactMap{before[$0]?.first?.name}.sorted() }
    func validate() throws {
        try FreePolicy.validate(before); try FreePolicy.validate(after)
        for key in Set(before.keys).union(after.keys) where before[key] != after[key] {
            let a=before[key]?.first,b=after[key]?.first
            guard !Policy.identifiers.contains(key),
                  (a==nil && protectedKeys.contains(key) && b?.action==1 && b?.scope==0) ||
                  (b==nil && !protectedKeys.contains(key) && a?.action==1 && a?.scope==0)
            else { throw FreePolicy.changed }
        }
        for key in protectedKeys where after[key]?.first?.action != 1 { throw FreePolicy.changed }
    }
    static func prepare(_ p:SavedProfile, ledger:Ledger) throws -> Self? {
        guard let book=ledger.freeBook,book.draft==nil,FreePolicy.options(p),
              Policy.compare(book.installed,p.rules) else { throw FreePolicy.changed }
        try book.validate()
        let selection=ledger.selection
        let keys=Set(selection.locks.compactMap{selection.pins[$0]})
        let old=book.installed
        var next=old
        for path in selection.locks {
            guard let key=selection.pins[path] else { throw FreePolicy.changed }
            if let current=old[key]?.first {
                guard current.action==1 && LuLuPath.matches(current,executable:path) else {
                    throw FlowError.issue("自由联网中存在与锁定程序冲突的限制。请先单独核对原限制，未切换或覆盖。")
                }
            } else {
                guard let rule=ledger.lastRules?[key]?.first, rule.action==1,rule.scope==0,LuLuPath.matches(rule,executable:path),
                      ledger.confirmedSelection?.pins[path]==key else { throw FreePolicy.changed }
                next[key]=[rule]
            }
        }
        for (key,row) in old where !keys.contains(key) && row.first?.action==1 && row.first?.type==3 && row.first?.scope==0 {
            next[key]=nil
        }
        let result=Self(before:old,after:next,protectedKeys:keys)
        try result.validate()
        return old==next ? nil:result
    }
}

struct PendingSwitch:Codable,Equatable {
    let source:String
    let target:String
    let creating:Bool
    var repair:LockRefresh?
    func validate() throws {
        guard ProfileCheck.valid(source),ProfileCheck.valid(target),source != target,
              repair == nil || target==FreePolicy.name else { throw FreePolicy.changed }
        try repair?.validate()
    }
}
@MainActor extension Model {
    func finishJournal() {
        guard let job=ledger.switchJournal else { return }
        if let repair=job.repair {
            guard let record=profiles.items.first(where:{$0.name==job.target}),FreePolicy.options(record),
                  ledger.freeBook?.installed==repair.before else { error="请重新核对自由联网保护项，未自动覆盖。";return }
            if Policy.compare(record.rules,repair.after) { ledger.freeBook?.installed=repair.after }
            else if !Policy.compare(record.rules,repair.before) { error="保护项更新结果不明确，请核对 LuLu 规则。";return }
        }
        ledger.switchJournal=nil
        if !save(){ledger.switchJournal=job}
    }
    func reviewInterruptedSwitch() {
        guard let step=ledger.switchJournal, !syncing, !freeBusy,activeProfile != nil else { return }
        let origin=step.source
        finishJournal()
        if ledger.switchJournal==nil {
            notice="上次从「\(origin)」到「\(step.target)」的操作中断。当前是「\(firewall.profile)」，请核对配置。未重放操作。"
            if dirty { ledger.requiresApproval=true;save() }
        }
    }
}
