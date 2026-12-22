import Foundation
import SwiftUI
import Network
import SystemConfiguration
import Darwin

struct Retest {
    var service:KnownService
    var expected:RuleSelection
    var expires:Date
}

struct NetworkChecks {
    enum DNS:String { case idle = "未检测", checking = "解析中", ok = "可解析", failure = "未解析", timeout = "超时" }
    var dns:DNS = .idle
    var proxy:Bool?
    static func proxyEnabled(_ flags:[String:Any]) -> Bool {
        ["HTTPEnable","HTTPSEnable","SOCKSEnable","ProxyAutoConfigEnable","ProxyAutoDiscoveryEnable"].contains {
            (flags[$0] as? NSNumber)?.boolValue == true
        }
    }
    static func resolve() -> Bool {
        var result:UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo("github.com",nil,nil,&result)
        defer { if let result { freeaddrinfo(result) } }
        return status == 0 && result != nil
    }
}

extension BlockTrace {
    var verdict:String? {
        guard let service = retry else { return nil }
        if rows.values.contains(where:{service.recognizes($0.path)}) { return "复测仍有拦截，请展开查看组件及规则。" }
        if partial { return "复测记录不完整，无法确认结果。" }
        if transferred { return "已观察到该组件接收数据。请核对原操作结果。" }
        return active ? "规则已核对，请重试原操作。不会自动执行命令。" : "未观察到该组件的新拦截或下载，无法确认操作结果。"
    }
}

@MainActor extension Model {
    func refreshChecks() {
        dnsRequest = nil
        checks = NetworkChecks(proxy:(SCDynamicStoreCopyProxies(nil) as? [String:Any]).map(NetworkChecks.proxyEnabled))
    }
    func checkDNS() {
        guard monitoring, dnsRequest == nil, assistant.trace != nil else { return }
        let request = UUID()
        dnsRequest = request
        checks.dns = .checking
        Task {
            let success = await Task.detached(priority:.utility) { NetworkChecks.resolve() }.value
            guard dnsRequest == request else { return }
            dnsRequest = nil; checks.dns = success ? .ok : .failure
        }
        Task {
            try? await Task.sleep(nanoseconds:6_000_000_000)
            guard dnsRequest == request else { return }
            dnsRequest = nil; checks.dns = .timeout
        }
    }
    func finding(_ t:BlockTrace) -> String {
        if !monitoring { return "请先核对 LuLu 当前配置与默认拒绝模式。" }
        if startServices && watch.currentPath.status != .satisfied { return "系统没有可用网络路径。先检查热点或 Wi-Fi 连接。" }
        if !rulesConfirmed { return "防火墙规则尚未核对。请查看同步状态。" }
        if checks.dns == .failure || checks.dns == .timeout { return "请检查 DNS 服务器或代理。域名解析失败无法证明程序被拦截。" }
        if let verdict = t.verdict { return verdict }
        if t.kind == .web && NetworkComponents.needsWeb(ledger) { return "Safari 缺少网页网络服务。请在「功能与服务」复核 WebKit。" }
        let matches = t.rows.values.filter { item in
            t.kind == nil || (services.first(where:{$0.recognizes(item.path)})?.kind ?? KnownService.possibleKind(item.path)) == t.kind
        }
        if !matches.isEmpty { return "发现 \(matches.count) 项相关拦截，展开后可核对来源和放行范围。" }
        if !firewall.systemVerified || !missingBasics.isEmpty { return "部分系统服务待核对。请检查「功能与服务」中的网络与安全。" }
        if t.partial || streamFailed { return "日志不完整，暂时无法判断拦截原因。" }
        if !t.active {
            return checks.proxy == true ? "未发现匹配拦截，请检查已启用的系统代理、账户和服务状态。" :
                "未发现匹配拦截，请核对网络、应用代理、账户和服务状态。"
        }
        return "请重新执行刚才的操作。仅记录此次检测期间的新拦截。"
    }
}

struct DiagnosticStrip:View {
    @ObservedObject var m:Model
    let trace:BlockTrace
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:12) {
                Label(m.net,systemImage:"network")
                Text(m.rulesConfirmed ? "规则已核对" : "规则待核对")
                Text(m.checks.proxy.map { $0 ? "系统代理已启用" : "未启用系统代理" } ?? "代理未知")
                Spacer()
                Button("检测 DNS · github.com") { m.checkDNS() }.buttonStyle(.link)
                    .disabled(m.dnsRequest != nil).help("仅向系统解析器查询 github.com，不访问仓库。")
                Text(m.checks.dns.rawValue)
            }.font(.system(size:12))
            HStack {
                Text(m.finding(trace)).font(.system(size:12,weight:.medium)).fixedSize(horizontal:false,vertical:true)
                if let retry = trace.retry, m.serviceOn(retry), !trace.rows.values.contains(where:{retry.recognizes($0.path)}) {
                    Spacer()
                    Text(retry.program.name).hint()
                    ServiceButton(m:m,s:retry)
                }
            }
        }.padding(10).frame(maxWidth:.infinity,alignment:.leading).background(cloud,in:RoundedRectangle(cornerRadius:9))
    }
}
