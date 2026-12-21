import SwiftUI
import Foundation

enum NetworkComponents {
    static let safari = "com.apple.Safari"
    static let web = "com.apple.WebKit.Networking"
    static func webKit() -> Program? {
        let bases = ["/System/Cryptexes/App/System/Library/StagedFrameworks/Safari",
                     "/System/Volumes/Preboot/Cryptexes/App/System/Library/StagedFrameworks/Safari",
                     "/System/Library/Frameworks"]
        for base in bases {
            let path = base + "/WebKit.framework/Versions/A/XPCServices/" + web + ".xpc/Contents/MacOS/" + web
            guard let p = Program.resolve(URL(fileURLWithPath:path)), p.path.hasPrefix("/System/"),
                  let sig = try? Identity.read(p.path), sig.signatureSigner == 1, sig.key == web else { continue }
            return p
        }
        return nil
    }
    static func needsWeb(_ ledger:Ledger) -> Bool {
        let keys = Set(ledger.pinnedIdentities?.values.map { $0 } ?? [])
        return keys.contains(safari) && !keys.contains(web)
    }
    static func isNetworkHelper(_ path:String) -> Bool {
        // Applied only after excluding scripts, telemetry and update agents.
        let compact = path.filter { $0.isLetter }.lowercased()
        return ["networkservice","networkingservice","networkhelper","helpernetwork",
                "helpernetworkservice","networkprocess"].contains(where:compact.hasSuffix)
    }
}

struct SharingOffer:Identifiable {
    let id = UUID()
    let original:RuleSelection
    let proposed:RuleSelection
    let service:Program
    var addingApp:Bool { original != proposed }
}

@MainActor extension Model {
    func applyWithComponents(_ draft:Ledger) {
        if NetworkComponents.needsWeb(draft), !NetworkComponents.needsWeb(ledger),
           let service = webService ?? NetworkComponents.webKit() {
            webService = service
            sharingOffer = SharingOffer(original:ledger.selection,proposed:draft.selection,service:service)
            return
        }
        ledger = draft
        selectionChanged()
    }
    func offerWeb() {
        guard canEdit, let service = webService, NetworkComponents.needsWeb(ledger) else { return }
        sharingOffer = SharingOffer(original:ledger.selection,proposed:ledger.selection,service:service)
    }
    func finishSharing(_ offer:SharingOffer,include:Bool) {
        guard sharingOffer?.id == offer.id else { return }
        sharingOffer = nil
        guard canEdit, ledger.selection == offer.original else { error = "选择已变化，请重新核对。"; return }
        var next = ledger
        offer.proposed.apply(to:&next)
        if include {
            guard let verified = NetworkComponents.webKit(), verified == offer.service,
                  !locked.contains(verified.id), NetworkComponents.needsWeb(next) else {
                error = "无法验证网页网络服务，未修改选择。"; return
            }
            next.allowed[verified.id] = verified
            next.pinnedIdentities?[verified.id] = NetworkComponents.web
            programs[verified.id] = verified
        }
        ledger = next
        selectionChanged()
    }
}

struct SharingSheet:View {
    @ObservedObject var m:Model
    let offer:SharingOffer
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Label("Safari 需要网页网络服务",systemImage:"globe").font(.title2.bold()).foregroundStyle(teal)
            Text("Safari 通过 WebKit 加载网页。仅允许主程序时，网页可能打不开。")
            Text("此规则也可能允许其他应用通过相同签名的 WebKit 服务联网。关闭 Safari 的开关后，共享规则仍会保留。")
                .hint(amber).fixedSize(horizontal:false,vertical:true)
            Text(offer.service.path).font(.caption).foregroundStyle(secondaryInk).textSelection(.enabled)
            HStack {
                Button("取消") { m.sharingOffer = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if offer.addingApp { Button("仅允许主程序") { m.finishSharing(offer,include:false) } }
                Button("允许网页服务（推荐）") { m.finishSharing(offer,include:true) }.buttonStyle(PrimaryButtonStyle())
            }
        }.padding(24).frame(width:510).foregroundStyle(ink).background(surface)
    }
}
