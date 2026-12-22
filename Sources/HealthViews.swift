import SwiftUI
import AppKit

struct Remedy {
    let advice:String
    var wallpaper = false
    static func forProgram(_ p:Program) -> Self {
        if p.path == StopTarget.assets {
            return Self(advice:"请改用本地静态墙纸和本地屏保。若已更换，先观察重试是否停止。单独退出下载服务后，系统可能再次启动它。",wallpaper:true)
        }
        if p.isSystemTool {
            switch p.name {
            case "softwareupdated","mobileassetd": return Self(advice:"检查系统更新或资源下载。用热点时可暂停大文件下载，接入 Wi-Fi 后尽快完成安全更新。")
            case "cloudd","bird","cloudphotod": return Self(advice:"先检查 iCloud 云盘和照片的同步进度。暂停大文件传输，确认文件已有本地副本后再调整同步设置。")
            case "nsurlsessiond": return Self(advice:"多个应用会借用这个后台下载服务。先在发起下载的应用中暂停任务，避免影响其他应用。")
            case "appstoreagent","appstored": return Self(advice:"请在 App Store 检查待下载项目。可暂停大型更新，等接入 Wi-Fi 后再继续。")
            case "com.apple.WebKit.Networking": return Self(advice:"Safari 和其他应用共用网页网络服务。先暂停视频或关闭相关标签页，再复查。")
            case "trustd","apsd","mDNSResponder": return Self(advice:"此服务涉及证书、通知或域名解析。请保留系统例外，检查网络、日期和时间，避免结束系统进程。")
            default: return Self(advice:"先检查对应的系统设置和后台任务。保持系统服务运行，避免反复结束进程。")
            }
        }
        return Self(advice:"先在应用中暂停下载或同步，检查自动更新和登录项。如需退出，请先保存工作。需要联网时请在「应用管理」核对权限。")
    }
}

struct HealthBanner:View {
    @ObservedObject var m:Model
    let record:HealthRecord
    var body:some View {
        HStack(spacing:8) {
            Image(systemName:"waveform.path.ecg").foregroundStyle(amber)
            Text(record.program.displayName).fontWeight(.semibold).lineLimit(1)
            Text(record.current?.tags.first ?? record.peak.tags.first ?? "检测到异常").lineLimit(1).foregroundStyle(secondaryInk)
            Spacer()
            Button("查看建议") { m.revealHealth(record) }.buttonStyle(.link)
            Button { m.muteHealth(record.id) } label:{ Image(systemName:"xmark") }
                .buttonStyle(.plain).help("此程序静音 1 小时").accessibilityLabel("此程序静音 1 小时")
        }.font(.system(size:12)).padding(.horizontal,12).padding(.vertical,8)
            .background(amber.opacity(0.10),in:RoundedRectangle(cornerRadius:9))
    }
}

struct HealthDetails:View {
    @ObservedObject var m:Model
    let record:HealthRecord
    private func settings(_ pane:String) {
        if let url = URL(string:"x-apple.systempreferences:" + pane), NSWorkspace.shared.open(url) { return }
        m.error = "请打开「系统设置」，搜索墙纸或屏幕保护程序。"
    }
    var body:some View {
        let p = record.program
        let tip = Remedy.forProgram(p)
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Label(record.exited ? "已退出 · 近期记录" : record.active ? "检测到异常" : "近期记录",systemImage:"waveform.path.ecg")
                    .font(.system(size:12,weight:.semibold)).foregroundStyle(record.active ? amber : secondaryInk)
                Text(p.name).lineLimit(1).truncationMode(.middle).help(record.id)
                Spacer()
                Text(Date(timeIntervalSince1970:record.last),style:.time).foregroundStyle(secondaryInk)
            }
            Text("近期峰值  ·  " + record.peak.tags.joined(separator:"    ")).fontWeight(.medium).fixedSize(horizontal:false,vertical:true)
            if let current = record.current, current.tags != record.peak.tags {
                Text("当前  ·  " + current.tags.joined(separator:"    ")).hint()
            }
            if record.peak.retries > 0 {
                Text("拦截次数不计为流量。CPU 升高或重新启动也可能有其他原因。").hint()
            } else if record.peak.transfer >= 10 {
                Text("原有连接可能还在传输。请先暂停任务，核对其他共享放行项。").hint()
            }
            Text(tip.advice).fixedSize(horizontal:false,vertical:true)
            HStack(spacing:10) {
                if tip.wallpaper {
                    Button("墙纸设置") { settings("com.apple.Wallpaper-Settings.extension") }
                    Button("屏保设置") { settings("com.apple.ScreenSaver-Settings.extension") }
                }
                if m.freeView || m.strictActive {
                    Button("联网诊断") { m.diagnostics = DiagnosticRequest(program:p) }
                    if (m.tab == .blocks || m.filter == 7) && m.programs[p.id] != nil {
                        Button("管理应用") { m.switchTo(.library); m.query = p.id }
                    }
                    if !record.exited && !StopTarget.protected(p,locks:m.locked) && (!m.freeView || !m.freeLocked(p)) {
                        Button("结束进程…") { m.presentStop(p,group:nil,block:false) }
                            .disabled(!m.canEdit || m.blocksQuit)
                    }
                }
                Spacer()
                if (m.health.muted[p.id] ?? 0) > Date().timeIntervalSince1970 {
                    Button("恢复提醒") { m.health.muted[p.id] = nil; m.notice = "已恢复此程序的提醒。" }.buttonStyle(.link)
                } else if m.ledger.healthAlerts != false {
                    Button("静音 1 小时") { m.muteHealth(p.id) }.buttonStyle(.link)
                }
                Button("重新检测") { m.recheckHealth(p.id) }
            }.controlSize(.small)
        }.font(.system(size:12)).padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(cloud,in:RoundedRectangle(cornerRadius:9)).padding(.horizontal,18).padding(.vertical,4)
    }
}

struct HealthPreferences:View {
    @ObservedObject var m:Model
    var body:some View {
        SettingBlock(name:"智能异常检测") {
            HStack {
                Text("发现异常时")
                Spacer()
                Picker("发现异常时",selection:Binding(get:{m.ledger.healthAlerts != false},set:{
                    m.ledger.healthAlerts = $0; m.save()
                })) {
                    Text("智能提醒").tag(true)
                    Text("仅记录").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width:185)
            }
            Text("持续高 CPU、频繁重启和联网重试可在「异常诊断 → 异常记录」中查看。只对涉及联网限制的异常优先提醒，记录仅在内存中保留，恢复 10 分钟后清除。").hint()
            if !m.healthIssue.isEmpty { Text(m.healthIssue).hint(amber) }
            Divider()
            Toggle("在联网监控中显示 CPU 列",isOn:Binding(get:{ m.ledger.showCPU != false },set:{ on in
                m.ledger.showCPU = on
                if !on && m.liveSort.column == .cpu { m.liveSort = ProgramSort(column:.download) }
                m.save()
            }))
            Text("每个核心按 100% 计算。查看建议不会改变规则或自动结束进程。").hint()
        }
    }
}

struct CPUCell:View {
    @ObservedObject var m:Model
    let entries:[Program]
    var body:some View {
        let values = entries.compactMap { m.cpuValues[$0.id] }
        let sum = values.reduce(0,+)
        Text(values.isEmpty ? "—" : String(format:"%.1f%%",sum))
            .monospacedDigit().font(.system(size:12))
            .foregroundStyle(sum >= 50 ? amber : secondaryInk)
            .frame(width:Columns.cpu,alignment:.trailing)
            .help("已采样进程的 CPU 合计，每核心 100%。横线表示没有样本。")
    }
}
