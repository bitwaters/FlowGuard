import SwiftUI
import Charts

private struct Share:Identifiable {
    let id:String
    let title:String
    let amount:Traffic
    let color:Color
}
private struct UsageGraph:View {
    @ObservedObject var m:Model
    var body:some View {
        let realtime = m.range == 2
        let series = realtime ? m.graph : m.usageSeries
        let dates = m.range == 0 ? series.indices.map { String(format:"%02d:00",$0) } : Ledger.dates(ending:Date(),count:series.count)
        return VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(realtime ? "最近 90 秒网速" : m.range == 0 ? "今日每小时用量" : "每日用量").font(.headline)
                Spacer()
                Label("下载",systemImage:"arrow.down").hint(teal)
                Label("上传",systemImage:"arrow.up").hint(blue)
            }
            if series.isEmpty || series.allSatisfy({ $0.total == 0 }) {
                Text(realtime ? "当前没有传输" : "暂无用量记录").hint().frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if realtime {
                Chart {
                    ForEach(series.indices,id:\.self) { i in
                        LineMark(x:.value("时间",i),y:.value("下载",series[i].down),series:.value("方向","下载"))
                            .foregroundStyle(teal).lineStyle(StrokeStyle(lineWidth:2))
                        LineMark(x:.value("时间",i),y:.value("上传",series[i].up),series:.value("方向","上传"))
                            .foregroundStyle(blue).lineStyle(StrokeStyle(lineWidth:2))
                    }
                }.chartXAxis(.hidden).chartYAxis {
                    AxisMarks(values:.automatic(desiredCount:4)) { value in
                        AxisGridLine()
                        AxisValueLabel { if let n = value.as(Double.self) { Text(Traffic.show(Int64(n)) + "/s") } }
                    }
                }
            } else {
                Chart {
                    ForEach(series.indices,id:\.self) { i in
                        BarMark(x:.value("日期",String(dates[i].suffix(5))),y:.value("下载",series[i].down))
                            .foregroundStyle(teal).cornerRadius(2)
                        BarMark(x:.value("日期",String(dates[i].suffix(5))),y:.value("上传",series[i].up))
                            .foregroundStyle(blue).cornerRadius(2)
                    }
                }.chartXAxis(.hidden).chartYAxis {
                    AxisMarks(values:.automatic(desiredCount:4)) { value in
                        AxisGridLine()
                        AxisValueLabel { if let n = value.as(Double.self) { Text(Traffic.show(Int64(n))) } }
                    }
                }
                GeometryReader { proxy in
                    let ticks = HistoryTicks.indices(count:dates.count,width:proxy.size.width)
                    HStack(spacing:0) {
                        ForEach(ticks,id:\.self) { i in
                            if i != 0 { Spacer(minLength:0) }
                            Text(String(dates[i].suffix(5))).font(.caption.monospacedDigit()).fixedSize()
                        }
                    }.foregroundStyle(secondaryInk)
                }.frame(height:14)
            }
        }.padding(16).frame(maxWidth:.infinity).frame(height:183).panel()
    }
}
struct History:View {
    @ObservedObject var m:Model
    @State private var deleting = false
    @State private var info = false
    @State private var detail:String?
    private let palette:[Color] = [teal,blue,violet,.orange,secondaryInk]
    private func shares(_ all:[Share]) -> [Share] {
        if all.count <= 5 { return all }
        return Array(all.prefix(4)) + [Share(id:"other",title:"其他",amount:all.dropFirst(4).reduce(Traffic()) { $0 + $1.amount },color:secondaryInk)]
    }
    private func percent(_ n:Int64,_ all:Int64) -> String {
        guard all > 0 else { return "—" }
        return String(format:"%.1f%%",100 * Double(n)/Double(all))
    }
    var body:some View {
        let totals = m.historyByApp
        let total = totals.values.reduce(Traffic(),+)
        let all = totals.sorted { a,b in a.value.total == b.value.total ? a.key < b.key : a.value.total > b.value.total }
            .enumerated().map { i,item in Share(id:item.key,title:m.historyName(item.key),amount:item.value,color:palette[min(i,4)]) }
        let slices = shares(all)
        VStack(spacing:16) {
            HStack {
                Picker("时段",selection:$m.range) {
                    Text("今天").tag(0); Text("近 7 天").tag(3); Text("本月").tag(1); Text("本次运行").tag(2)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Text("合计").hint()
                Text(Traffic.show(total.total)).font(.system(size:19,weight:.semibold)).monospacedDigit()
                Button { info.toggle() } label:{ Image(systemName:"info.circle").foregroundStyle(secondaryInk) }
                    .buttonStyle(.plain).accessibilityLabel("统计说明").popover(isPresented:$info) {
                        Text("每 2 秒采样。短时进程可能漏记，代理和共享服务可能影响归属。小时图从升级后开始记录，过去的用量仅计入合计。计费以运营商为准。").padding().frame(width:310)
                    }
                Menu {
                    Button("清空全部记录…",role:.destructive) { deleting = true }
                } label:{ Image(systemName:"ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("记录操作")
            }
            HStack(spacing:12) {
                UsageGraph(m:m)
                VStack(alignment:.leading,spacing:9) {
                    Text("用量占比").font(.headline)
                    if total.total > 0 {
                        HStack(spacing:16) {
                            Chart(slices) { part in
                                SectorMark(angle:.value("用量",part.amount.total),innerRadius:.ratio(0.68),angularInset:1.1)
                                    .foregroundStyle(part.color).cornerRadius(3)
                                    .accessibilityLabel(part.title).accessibilityValue(percent(part.amount.total,total.total))
                            }.frame(width:96,height:110)
                            VStack(spacing:8) {
                                ForEach(slices) { item in
                                    HStack(spacing:6) {
                                        Circle().fill(item.color).frame(width:7,height:7)
                                        Text(item.title).lineLimit(1).truncationMode(.middle).help(item.title)
                                        Spacer(minLength:2)
                                        Text(percent(item.amount.total,total.total)).monospacedDigit().foregroundStyle(secondaryInk)
                                    }.font(.system(size:11.5))
                                }
                            }
                        }.frame(maxHeight:.infinity)
                    } else { Text("暂无流量记录").hint().frame(maxWidth:.infinity,maxHeight:.infinity) }
                }.padding(16).frame(maxWidth:.infinity,alignment:.leading).frame(height:183).panel()
            }
            VStack(spacing:0) {
                HStack(spacing:14) {
                    Text("应用排行").font(.headline)
                    Spacer()
                    Text("下载").hint().frame(width:82,alignment:.trailing)
                    Text("上传").hint().frame(width:82,alignment:.trailing)
                    Text("合计").hint().frame(width:86,alignment:.trailing)
                }.padding(.horizontal,18).frame(height:43)
                Divider()
                if all.isEmpty { Text("采集到流量后，这里会按用量从高到低显示应用。").hint().frame(maxWidth:.infinity,maxHeight:.infinity) }
                else {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(all) { item in
                                HStack(spacing:14) {
                                    Button { detail = detail == item.id ? nil : item.id } label:{
                                        Label(item.title,systemImage:detail == item.id ? "chevron.down" : "chevron.right").lineLimit(1).frame(width:156,alignment:.leading)
                                    }.buttonStyle(.plain).help(item.id)
                                    GeometryReader { geo in
                                        Capsule().fill(cloud).overlay(alignment:.leading) {
                                            Capsule().fill(item.color).frame(width:max(2,geo.size.width * CGFloat(item.amount.total) / CGFloat(max(1,all[0].amount.total))))
                                        }
                                    }.frame(height:5)
                                    Text(Traffic.show(item.amount.down)).hint(teal).frame(width:82,alignment:.trailing)
                                    Text(Traffic.show(item.amount.up)).hint(blue).frame(width:82,alignment:.trailing)
                                    Text(Traffic.show(item.amount.total)).fontWeight(.medium).frame(width:86,alignment:.trailing)
                                }.monospacedDigit().padding(.horizontal,18).frame(height:40)
                                if detail == item.id {
                                    HStack {
                                        Text(item.id).hint().lineLimit(2).textSelection(.enabled)
                                        Spacer()
                                        Text(percent(item.amount.total,total.total)).hint()
                                        if m.managing && m.groups.contains(where:{$0.id == item.id}) {
                                            Button("管理应用") { m.switchTo(.library); m.query = item.id }.buttonStyle(.link)
                                        }
                                    }.padding(.horizontal,23).padding(.bottom,12)
                                }
                                Divider().padding(.horizontal,18)
                            }
                        }
                    }
                }
            }.panel()
            HStack {
                Text("包含热点、Wi-Fi 和局域网流量，仅统计这台 Mac。").hint()
                Spacer()
                Text("最近 35 天 · 本机存储").hint()
            }
        }.padding(.horizontal,20).padding(.vertical,16).background(cloud)
        .confirmationDialog("清空全部流量记录？此操作无法撤销。",isPresented:$deleting,titleVisibility:.visible) {
            Button("清空记录",role:.destructive) {
                m.ledger.hours = nil; m.ledger.hourlyDay = nil; m.ledger.days.removeAll(); m.ledger.names.removeAll(); m.session.removeAll()
                m.meter = DeltaMeter(); m.graph.removeAll(); m.speed.removeAll(); m.save()
            }
            Button("取消",role:.cancel) {}
        } message:{ Text("白名单和防火墙规则将保留。") }
    }
}
