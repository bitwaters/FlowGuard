import AppKit
import Carbon.HIToolbox

// No event tap, keystrokes, cross-application AX or synthetic input.
// A permit is created only for a queued automatic edit in this session.
struct QuietPolicy {
    static let delay:TimeInterval = 1.8
    static func available(idle:TimeInterval,unlocked:Bool,secure:Bool,regular:Bool) -> Bool {
        unlocked && !secure && regular && idle.isFinite && idle >= delay
    }
    static func mayContinue(origin:pid_t,front:pid_t,target:pid_t,untouched:Bool) -> Bool {
        origin > 1 && target > 1 && origin != target && untouched && (front == origin || front == target)
    }
    static func mayRestore(origin:pid_t,front:pid_t,target:pid_t,untouched:Bool) -> Bool {
        front == target && mayContinue(origin:origin,front:front,target:target,untouched:untouched)
    }
    var failures = 0
    var retryAfter:TimeInterval = 0
    var reason:EditorInterruption = .left
    mutating func interrupted(at time:TimeInterval, reason:EditorInterruption = .left) {
        // Genuine interaction can defer an edit indefinitely. Count only
        // repeated menu/panel failures against the automation retry budget.
        if reason == .input {
            retryAfter = time + Self.delay
            return
        }
        self.reason = reason
        failures += 1
        retryAfter = time + (failures == 1 ? 2 : 5)
    }
    func permits(at time:TimeInterval) -> Bool { failures < 3 && time >= retryAfter }
    var waitingText:String {
        guard failures >= 3 else { return "等待空闲后自动同步" }
        switch reason {
        case .menu: return "LuLu 菜单忙，请返回窗口"
        case .panel: return "文件窗口未就绪，请返回窗口"
        default: return "后台已暂停，请返回窗口"
        }
    }
}

final class QuietFocus: @unchecked Sendable {
    @TaskLocal static var permitted = false
    let origin:NSRunningApplication
    private let lastInput:TimeInterval
    private let began:TimeInterval
    private let target:pid_t
    private var abandoned = false
    private static var idle:TimeInterval {
        guard let all = CGEventType(rawValue:UInt32.max) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:all)
    }
    private static var unlocked:Bool {
        guard let state = CGSessionCopyCurrentDictionary() as? [String:Any] else { return false }
        return state[kCGSessionOnConsoleKey] as? Bool == true &&
            state[kCGSessionLoginDoneKey] as? Bool == true && state["CGSSessionScreenIsLocked"] as? Bool != true
    }
    private static func candidate() -> NSRunningApplication? {
        guard let front = NSWorkspace.shared.frontmostApplication, !front.isTerminated, !front.isHidden,
              front.processIdentifier != getpid(), front.bundleIdentifier != "com.objective-see.lulu.app",
              QuietPolicy.available(idle:idle,unlocked:unlocked,secure:IsSecureEventInputEnabled(),
                                    regular:front.activationPolicy == .regular) else { return nil }
        return front
    }
    static var ready:Bool { candidate() != nil }
    init(target:pid_t) throws {
        guard let front = Self.candidate(), front.processIdentifier != target else { throw EditorInterruption.input }
        origin = front; self.target = target
        began = SyncTiming.now; lastInput = began - Self.idle
    }
    // Never reacquire control after the user switches apps or starts typing.
    var safe:Bool {
        guard !abandoned else { return false }
        let now = SyncTiming.now
        guard !origin.isTerminated, !origin.isHidden, now-began < 23, Self.unlocked, !IsSecureEventInputEnabled(),
              let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              QuietPolicy.mayContinue(origin:origin.processIdentifier,front:front,target:target,
                  untouched:now-Self.idle <= lastInput+0.08) else { abandoned = true; return false }
        return true
    }
    func restoreIfNeeded() {
        guard safe else { return }
        DispatchQueue.main.sync {
            guard self.safe, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  QuietPolicy.mayRestore(origin:self.origin.processIdentifier,front:front,target:self.target,untouched:true)
                  else { return }
            _ = self.origin.activate(options:[])
        }
    }
}

@MainActor extension Model {
    var mayResumeInBackground:Bool {
        !wizard && !handlingStop && !setupDialog && !showReview && stopRequest == nil &&
        profileChange == nil && activeOperation == nil && pendingReview == nil && pathConsent == nil &&
        freeSetup == nil && freeReview == nil && serviceChange == nil && validState &&
        quietPolicy.permits(at:SyncTiming.now) && backgroundReady()
    }
}
