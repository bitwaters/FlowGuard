import AppKit
import Foundation

// Run only the test build next to this executable. Never attach to an existing app.
@main @MainActor struct TestQuit {
    enum Failure:Error { case wrongBuild, launch, timeout, abnormalExit, unexpectedState }

    static func wait(until deadline:TimeInterval, forCondition condition:()->Bool) -> Bool {
        while !condition() && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until:Date(timeIntervalSinceNow:0.025))
        }
        return condition()
    }
    static func run() throws {
        let manager = FileManager.default
        let stage = URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        let app = stage.appendingPathComponent("FlowGuard 2.8.1.app")
        let executable = app.appendingPathComponent("Contents/MacOS/FlowGuardPreview")
        let id = "org.flowguard.preview220"
        guard let bundle = Bundle(url:app), bundle.bundleIdentifier == id,
              bundle.executableURL?.path == executable.path else { throw Failure.wrongBuild }
        let home = stage.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at:home,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? manager.removeItem(at:home) }
        let state = home.appendingPathComponent("Library/Application Support/" + id + "/State.json")
        // Both launches must still be first runs. Never select a mode.
        for attempt in 1...2 {
            let child = Process()
            child.executableURL = executable
            child.environment = ProcessInfo.processInfo.environment.merging(
                ["HOME":home.path,"CFFIXED_USER_HOME":home.path]) { _,new in new }
            try child.run()
            defer {
                // Cleanup only on a failed test, never count a signal as a successful Quit.
                if child.isRunning { child.terminate() }
            }
            let pid = child.processIdentifier
            let deadline = ProcessInfo.processInfo.systemUptime + 12
            guard wait(until:deadline,forCondition:{
                NSRunningApplication(processIdentifier:pid)?.isFinishedLaunching == true
            }), let target = NSRunningApplication(processIdentifier:pid),
                target.bundleIdentifier == id, target.executableURL?.path == executable.path
            else { throw Failure.launch }
            // Let SwiftUI finish presenting the welcome card before sending Quit.
            RunLoop.main.run(until:Date(timeIntervalSinceNow:1))
            let start = ProcessInfo.processInfo.systemUptime
            guard child.isRunning, target.terminate(),
                  wait(until:start + 5,forCondition:{ !child.isRunning }) else { throw Failure.timeout }
            guard child.terminationReason == .exit && child.terminationStatus == 0 else { throw Failure.abnormalExit }
            guard !manager.fileExists(atPath:state.path) else { throw Failure.unexpectedState }
            print("First-run Quit \(attempt) passed in \(Int((ProcessInfo.processInfo.systemUptime - start)*1000)) ms")
        }
    }
    static func main() {
        do { try run() }
        catch { print("First-run Quit failed",error); exit(1) }
    }
}
