import AppKit
import CryptoKit
import Darwin

// The adapter, LuLu UI and on-disk policy schema are versioned together.
// A new upstream tag must never authorize an unknown executable or silently change the adapter.
enum LuLuRelease {
    static let version = "4.6.0"
    static let checksum = "dae17df4829c0974376cba7d4340a6d69f0d54ab02e7f763cac81ba3f735c6f9"
    static let size = 6_737_625
    static let site = URL(string:"https://objective-see.org/products/lulu.html")!
    static let url = URL(string:"https://github.com/objective-see/LuLu/releases/download/v\(version)/LuLu_\(version).dmg")!
    static let requirement = #"anchor apple generic and identifier "com.objective-see.lulu.app" and certificate leaf[subject.OU] = "VBG97UB4TA""#
    static let latest = URL(string:"https://api.github.com/repos/objective-see/LuLu/releases/latest")!
    struct Release:Decodable {
        let tag_name:String
        let draft:Bool
        let prerelease:Bool
        let assets:[Asset]
        struct Asset:Decodable {
            let browser_download_url:String
            let digest:String?
            let size:Int
        }
        func matches() throws -> Bool {
            guard !draft, !prerelease else { throw FlowError.issue("未读到正式版本，已停止安装。") }
            guard tag_name == "v"+version else { return false }
            let choices = assets.filter { $0.browser_download_url == url.absoluteString }
            guard choices.count == 1, let item=choices.first, item.size == LuLuRelease.size,
                  item.digest == nil || item.digest == "sha256:"+checksum else {
                throw FlowError.issue("发布信息与已核实的版本不符，已停止安装。")
            }
            return true
        }
    }
    static func permitted(_ url:URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return ["github.com","release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(host)
    }
    static func verify(_ bytes:Data) throws {
        guard bytes.count == size, SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined() == checksum else {
            throw FlowError.issue("安装包与官方校验值不符，已停止。请核对网络和下载来源。")
        }
    }
}

private final class LuLuRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        completionHandler(LuLuRelease.permitted(request.url) ? request : nil)
    }
}

enum InstallPhase:Equatable {
    case checkingRelease, downloading(Int), verifying, copying, opening
    var label:String {
        switch self {
        case .checkingRelease: return "正在核对 LuLu 最新正式版…"
        case .downloading(let value): return "正在下载 LuLu · \(value)%"
        case .verifying: return "核对安装包和开发者签名"
        case .copying: return "正在安装到「应用程序」"
        case .opening: return "正在打开 LuLu"
        }
    }
}

enum LuLuInstaller {
    typealias Report = @Sendable (InstallPhase) async -> Void
    static let fm = FileManager.default

    // Metadata never supplies a URL or trust anchor to the installer.
    static func confirmLatest() async throws -> Bool {
        let cfg=URLSessionConfiguration.ephemeral
        cfg.urlCache=nil; cfg.httpCookieStorage=nil; cfg.urlCredentialStorage=nil
        cfg.timeoutIntervalForResource=10
        let session=URLSession(configuration:cfg,delegate:LuLuRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request=URLRequest(url:LuLuRelease.latest)
        request.setValue("FlowGuard-macOS",forHTTPHeaderField:"User-Agent")
        let (stream,response)=try await session.bytes(for:request)
        guard let http=response as? HTTPURLResponse, http.statusCode == 200, http.url == LuLuRelease.latest else {
            throw URLError(.badServerResponse)
        }
        var data=Data()
        for try await byte in stream {
            guard data.count < 1_000_000 else { throw FlowError.issue("官方版本信息异常。") }
            data.append(byte)
        }
        return try JSONDecoder().decode(LuLuRelease.Release.self,from:data).matches()
    }
    static func download(_ report:Report) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 150
        let session = URLSession(configuration:config,delegate:LuLuRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from:LuLuRelease.url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              LuLuRelease.permitted(http.url), [-1,Int64(LuLuRelease.size)].contains(http.expectedContentLength)
        else { throw FlowError.issue("官方安装包响应异常，未安装。请稍后重试。") }
        var data = Data(), last = 0
        data.reserveCapacity(LuLuRelease.size)
        for try await byte in stream {
            guard data.count < LuLuRelease.size else { throw FlowError.issue("安装包超出预期大小，已停止。") }
            data.append(byte)
            if data.count % 32768 == 0 {
                try Task.checkCancellation()
                let next = data.count * 100 / LuLuRelease.size
                if next > last { last = next; await report(.downloading(next)) }
            }
        }
        try Task.checkCancellation()
        await report(.downloading(100))
        return data
    }

    // No shell parsing, root helper, quarantine removal or Gatekeeper exception.
    static func command(_ tool:String, _ args:[String], _ message:String,timeout:Double = 45) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath:tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        p.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LC_ALL":"C"]
        try p.run()
        let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+timeout,execute:watchdog)
        p.waitUntilExit()
        watchdog.cancel()
        guard p.terminationReason == .exit && p.terminationStatus == 0 else { throw FlowError.issue(message) }
    }
    static func validate(_ app:URL, assess:Bool) throws {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let executable = app.appendingPathComponent("Contents/MacOS/LuLu")
        let info = try NSDictionary(contentsOf:plist,error:())
        guard [app,plist,executable].allSatisfy({$0.resolvingSymlinksInPath().path == $0.path}),
              info["CFBundleIdentifier"] as? String == "com.objective-see.lulu.app",
              info["CFBundleExecutable"] as? String == "LuLu",
              info["CFBundleShortVersionString"] as? String == LuLuRelease.version else {
            throw FlowError.issue("LuLu 路径或版本不匹配。需要官方 \(LuLuRelease.version) 版，不会覆盖现有应用。")
        }
        try command("/usr/bin/codesign",["--verify","--strict","--deep","--all-architectures","-R="+LuLuRelease.requirement,app.path],
                    "未能确认 LuLu 的开发者签名，已停止。")
        if assess {
            try command("/usr/sbin/spctl",["--assess","--type","execute",app.path],"macOS 未通过 LuLu 安全检查。请检查来源并重试。")
        }
    }
    static func absent(_ url:URL) -> Bool {
        var s = stat()
        return lstat(url.path,&s) == -1 && errno == ENOENT
    }
    static func publish(_ staged:URL,to target:URL) throws {
        guard renamex_np(staged.path,target.path,UInt32(RENAME_EXCL)) == 0 else {
            throw FlowError.issue("无法写入「应用程序」或已有同名项目，原有文件保持不变。")
        }
    }
    private static func directory(in parent:URL) throws -> URL {
        let dir = parent.appendingPathComponent(".FlowGuard-LuLu-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return dir
    }
    static func install(_ report:Report) async throws {
        guard absent(Firewall.app) else { throw FlowError.issue("已找到 LuLu，未覆盖。") }
        let data = try await download(report)
        await report(.verifying)
        try LuLuRelease.verify(data)
        let root = try directory(in:fm.temporaryDirectory.resolvingSymlinksInPath())
        let image = root.appendingPathComponent("LuLu.dmg")
        let mount = root.appendingPathComponent("volume",isDirectory:true)
        // Never recurse into a volume, even if attach partially succeeded.
        defer { try? fm.removeItem(at:image); _ = rmdir(mount.path); _ = rmdir(root.path) }
        try data.write(to:image,options:.withoutOverwriting)
        try fm.createDirectory(at:mount,withIntermediateDirectories:false)
        try Task.checkCancellation()
        let source = mount.appendingPathComponent("LuLu.app")
        var attached = false
        defer {
            if attached || fm.fileExists(atPath:source.path) {
                for _ in 0..<3 {
                    if (try? command("/usr/bin/hdiutil",["detach",mount.path],"无法推出安装盘",timeout:12)) != nil { break }
                    usleep(200_000)
                }
            }
        }
        try command("/usr/bin/hdiutil",["attach","-readonly","-nobrowse","-noautoopen","-mountpoint",mount.path,image.path],
                    "无法挂载已验证的 LuLu 安装包。")
        attached = true
        try validate(source,assess:true)
        try Task.checkCancellation()
        await report(.copying)
        let parent = Firewall.app.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path == parent.path, fm.isWritableFile(atPath:parent.path) else {
            throw FlowError.issue("当前账户无法写入「应用程序」。请由管理员从官网下载并安装，完成后会自动识别。")
        }
        let dir = try directory(in:parent)
        defer { try? fm.removeItem(at:dir) }
        let staged = dir.appendingPathComponent("LuLu.app")
        try fm.copyItem(at:source,to:staged)
        try validate(staged,assess:false)
        try Task.checkCancellation()
        try publish(staged,to:Firewall.app)
    }
}
