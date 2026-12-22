import Foundation
import Darwin

// Discovery is read-only. Never execute a tool, follow PATH or trust a log to
// select a grant target. Keep the resolved file revision until confirmation.
struct ToolOrigin:Equatable {
    let entry:String
    let revision:ExecutableRevision
    let publisher:String?
    let provider:String
}

struct LauncherHint:Identifiable,Equatable {
    let id:String
    let title:String
    let explanation:String
}

enum ExternalTools {
    static let tools:[String:(ActivityKind,String)] = [
        "gh":(.git,"GitHub CLI · gh"),"git-remote-http":(.git,"Git HTTPS 传输助手"),
        "git-remote-https":(.git,"Git HTTPS 传输助手"),"git-lfs":(.git,"Git 大文件传输"),
        "python3":(.developer,"Python · 脚本共用"),"python":(.developer,"Python · 脚本共用"),
        "node":(.developer,"Node.js · npm 等工具共用"),"curl":(.developer,"curl 下载工具"),
        "wget":(.developer,"wget 下载工具"),"ssh":(.shell,"SSH 客户端"),
        "bun":(.developer,"Bun 运行时"),"deno":(.developer,"Deno 运行时"),
        "uv":(.developer,"uv 软件包管理"),"go":(.developer,"Go 开发工具")
    ]
    static let prefixes = ["/opt/homebrew","/usr/local","/opt/local"]
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static var roots:[String] {
        prefixes + ["/Applications",home+"/Applications",home+"/.local",home+"/.nvm/versions/node",home+"/.volta",home+"/.bun",home+"/.deno"]
    }
    static var binDirs:[String] {
        var dirs = roots.filter { !$0.hasSuffix("Applications") }.map { $0+"/bin" }
        let nvm = home+"/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath:nvm) {
            dirs += versions.filter { $0.hasPrefix("v") }.sorted().suffix(12).map { nvm+"/"+$0+"/bin" }
        }
        return dirs
    }
    static func source(_ path:String) -> String {
        if path.contains("/Cellar/") { return "Homebrew 目录" }
        if path.contains("/.nvm/versions/node/") {
            let version = URL(fileURLWithPath:path).deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            return "nvm · " + String(version.prefix(18))
        }
        if path.hasPrefix("/opt/local/") { return "MacPorts 目录" }
        if path.contains(".app/Contents/") { return Program(path:path,name:"").ownerName + " 内置工具" }
        return "本机开发工具"
    }
    static func safe(_ path:String) -> Bool {
        guard path.hasPrefix("/"), !path.contains(".."), !path.contains("*"), !path.contains("\""),
              path.rangeOfCharacter(from:.controlCharacters) == nil else { return false }
        return roots.contains(where:{path.hasPrefix($0 + "/")})
    }
    static func native(_ path:String) -> Bool {
        var file = stat()
        guard lstat(path,&file)==0, file.st_mode & S_IFMT == S_IFREG, file.st_mode & 0o6022 == 0,
              file.st_uid == 0 || file.st_uid == getuid(),
              let handle = FileHandle(forReadingAtPath:path) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount:4), data.count == 4 else { return false }
        let header = data.withUnsafeBytes { $0.loadUnaligned(as:UInt32.self) }
        return [0xfeedfacf,0xcffaedfe,0xcafebabe,0xbebafeca,0xcafebabf,0xbfbafeca].contains(header)
    }
    static func candidate(_ path:String) -> Bool {
        safe(path) && tools[(path as NSString).lastPathComponent] != nil
    }
    static func inspect(_ entry:String) -> KnownService? {
        guard safe(entry), let original = tools[(entry as NSString).lastPathComponent],
              let p = Program.resolve(URL(fileURLWithPath:entry)), safe(p.path),
              let target = tools[p.name], target.1 == original.1, native(p.path),
              let stamp = ExecutableRevision(p.path) else { return nil }
        do {
            let signature = try Identity.read(p.path)
            guard signature?.signatureSigner != 1, ExecutableRevision(p.path) == stamp else { return nil }
            let origin = ToolOrigin(entry:entry,revision:stamp,publisher:signature?.signatureAuthorities.first,provider:source(p.path))
            return KnownService(kind:target.0,title:target.1,program:p,key:signature?.key ?? p.path,origin:origin)
        } catch { return nil }
    }
    static func scan() -> [KnownService] {
        var entries = binDirs.flatMap { dir in tools.keys.sorted().map { dir+"/"+$0 } }
        for prefix in prefixes {
            for dir in ["/libexec/git-core/","/opt/git/libexec/git-core/","/lib/git-core/"] {
                entries.append(prefix+dir+"git-remote-http")
                entries.append(prefix+dir+"git-remote-https")
            }
        }
        for root in ["/Applications",home+"/Applications"] {
            for app in ["GitHub Desktop","Sourcetree","Visual Studio Code"] {
                let base = root+"/"+app+".app/Contents/Resources/"
                entries += ["app/git/libexec/git-core/git-remote-http","git_local/libexec/git-core/git-remote-http","app/node_modules.asar.unpacked/node/bin/node"].map { base+$0 }
            }
        }
        var visited = Set<String>()
        return entries.compactMap { path in
            guard FileManager.default.isExecutableFile(atPath:path),
                  let item = inspect(path), visited.insert(item.id).inserted else { return nil }
            return item
        }
    }
    static func launchers() -> [LauncherHint] {
        let fm = FileManager.default
        let dirs = binDirs
        var result = [LauncherHint]()
        for (name,hint) in [
            ("brew","Homebrew 用 curl 下载软件，有时还会调用 Git。请重试安装，再按拦截记录核对。"),
            ("npm","npm 通常借助 Node.js 联网。放行 Node.js 也会允许其他脚本使用它。"),
            ("pnpm","请按拦截记录核对 Node.js 或独立的 pnpm 进程。"),
            ("yarn","请先检查 Node.js，再核对实际被拦截的下载组件。")
        ] {
            if let entry = dirs.map({$0+"/"+name}).first(where:fm.isExecutableFile) {
                result.append(LauncherHint(id:entry,title:name,explanation:hint))
            }
        }
        return result
    }
}

extension KnownService {
    var byPath:Bool { origin != nil && key == id }
    var signatureLabel:String {
        if let origin { return origin.provider + " · " + (origin.publisher ?? "未验证发布者，仅按路径") }
        return "Apple 签名 · " + key
    }
    var explanation:String {
        switch program.name {
        case "gh": return "GitHub 命令行工具用于访问仓库、发行版和拉取请求。它与 Git 传输助手独立，通常只需放行当前受阻的一项。"
        case "python","python3","Python": return "多个应用和脚本可共用 Python。放行前请确认脚本来源，其他脚本也可以通过它联网。"
        case "node","bun","deno": return "软件包管理、开发服务器或脚本可能共用这个运行时。放行后其他脚本也能通过它联网。"
        case "git-lfs": return "用于同步仓库中的大文件。使用热点时请注意下载量。"
        case "curl","wget": return "多个应用和脚本可调用这个下载工具，包括部分软件安装命令。请按需放行。"
        case "com.apple.WebKit.Networking": return "Safari 和其他网页视图共用。关闭可能导致网页空白，允许后其他应用也能通过它加载内容。"
        case "Safari": return "浏览器主程序。网页打不开时，请同时核对共享的 WebKit 网络服务。"
        case "nsurlsessiond": return "多个应用共用后台传输服务，放行可能恢复其他下载任务。"
        case "appstoreagent": return "App Store 获取软件信息、下载或更新时可能调用。"
        case "go","uv": return "依赖安装或更新可能产生大量流量，建议仅在需要时开启。"
        default: return Program.services[program.name] ?? kind.hint
        }
    }
    var impact:String {
        if program.name == "gh" { return "可能影响 GitHub CLI 查询和发布" }
        return kind == .git ? "可能影响 GitHub 推送和拉取" : explanation
    }
}
