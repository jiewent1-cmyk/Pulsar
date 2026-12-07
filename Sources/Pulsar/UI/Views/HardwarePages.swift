import SwiftUI

// MARK: - GPU

struct GPUPage: View {
    @EnvironmentObject var store: MonitorStore

    var body: some View {
        PageScaffold(title: "图形处理器", subtitle: store.gpus.map { "\($0.name)\($0.coreCount.map { " · \($0) 核" } ?? "")" }.joined(separator: "  /  ")) {
            if store.gpus.isEmpty {
                GlassCard("GPU") { Text("未读取到 GPU 统计").foregroundStyle(Theme.inkDim) }
            }
            ForEach(store.gpus) { g in
                HStack(alignment: .top, spacing: 16) {
                    GlassCard(g.name, symbol: "cube.transparent") {
                        HStack(spacing: 22) {
                            RingGauge(value: g.deviceUtilization ?? 0, color: Theme.s2, lineWidth: 11, size: 150) {
                                VStack(spacing: 2) {
                                    BigNumber(value: Fmt.number((g.deviceUtilization ?? 0) * 100, decimals: 0), unit: "%", size: 30)
                                    MetricLabel(text: "设备占用")
                                }
                            }
                            VStack(alignment: .leading, spacing: 10) {
                                meter("渲染器", g.rendererUtilization)
                                meter("Tiler", g.tilerUtilization)
                                KeyValueRow(key: "显存（使用中）", value: g.memoryUsed.map { Fmt.bytes($0) } ?? "—")
                                KeyValueRow(key: "显存（已分配）", value: g.memoryAllocated.map { Fmt.bytes($0) } ?? "—")
                                if let v = g.vramTotal { KeyValueRow(key: "VRAM", value: Fmt.bytes(v)) }
                                KeyValueRow(key: "核心数", value: g.coreCount.map(String.init) ?? "—")
                            }
                            .frame(minWidth: 230)
                        }
                    }
                    GlassCard("频率与功耗", symbol: "bolt") {
                        VStack(alignment: .leading, spacing: 12) {
                            if let c = store.soc.clusters.first(where: { $0.name == "GPU" }) {
                                ClusterTile(c: c, history: store.history.clusterFreq["GPU"]?.values ?? [])
                            }
                            KeyValueRow(key: "GPU 功耗", value: Fmt.watts(store.soc.gpuW), swatch: Theme.s2)
                            KeyValueRow(key: "GPU 温度", value: Fmt.celsius(store.sensors.gpuTemperature))
                        }
                    }
                }
            }
            GlassCard("占用历史", symbol: "chart.xyaxis.line") {
                LiveChart(lines: [ChartLine(name: "GPU", color: Theme.s2, values: store.history.gpu.values)],
                          maxY: 1, height: 170, format: { Fmt.percent($0) }, interval: store.interval)
            }
            if !store.history.gpuPower.values.isEmpty {
                GlassCard("GPU 功耗历史", symbol: "bolt.horizontal") {
                    LiveChart(lines: [ChartLine(name: "GPU", color: Theme.s2, values: store.history.gpuPower.values)],
                              height: 130, format: { Fmt.watts($0) }, interval: store.interval)
                }
            }
        }
    }

    private func meter(_ k: String, _ v: Double?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            KeyValueRow(key: k, value: v.map { Fmt.percent($0) } ?? "—")
            BarMeter(value: v ?? 0, color: Theme.s2, height: 4)
        }
    }
}

// MARK: - Power & battery

struct PowerPage: View {
    @EnvironmentObject var store: MonitorStore

    var body: some View {
        let s = store.soc
        let b = store.battery
        PageScaffold(title: "功耗与电池", subtitle: "IOReport 能耗计数 · SMC 电源轨 · 智能电池") {
            HStack(alignment: .top, spacing: 16) {
                GlassCard("SoC 封装功耗", symbol: "bolt.fill") {
                    VStack(alignment: .leading, spacing: 14) {
                        BigNumber(value: s.packageW.map { String(format: "%.2f", $0) } ?? "—", unit: "W", size: 40)
                        SegmentBar(segments: [
                            Segment(name: "CPU", value: s.cpuW ?? 0, color: Theme.s1),
                            Segment(name: "GPU", value: s.gpuW ?? 0, color: Theme.s2),
                            Segment(name: "神经网络引擎", value: s.aneW ?? 0, color: Theme.s3),
                            Segment(name: "DRAM", value: s.dramW ?? 0, color: Theme.s4),
                        ], total: max(s.packageW ?? 0, 0.001), format: { Fmt.watts($0) })
                        KeyValueRow(key: "整机功耗 (SMC)", value: Fmt.watts(store.sensors.systemPowerW))
                    }
                }
                GlassCard("电池", symbol: b.isCharging ? "battery.100.bolt" : "battery.75") {
                    if b.isPresent {
                        HStack(alignment: .top, spacing: 20) {
                            RingGauge(value: b.level, color: b.level < 0.2 ? Theme.critical : Theme.s4, lineWidth: 10, size: 130) {
                                VStack(spacing: 2) {
                                    BigNumber(value: "\(Int((b.level * 100).rounded()))", unit: "%", size: 26)
                                    MetricLabel(text: b.isCharging ? "充电中" : b.isPluggedIn ? "接通电源" : "使用电池")
                                }
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                KeyValueRow(key: b.isCharging ? "充满还需" : "剩余时间",
                                            value: Fmt.minutes(b.isCharging ? b.timeToFullMinutes : b.timeToEmptyMinutes))
                                KeyValueRow(key: "健康度", value: b.health.map { Fmt.percent($0, decimals: 1) } ?? "—")
                                KeyValueRow(key: "状况", value: b.condition ?? "—")
                                KeyValueRow(key: "循环次数", value: b.cycleCount.map(String.init) ?? "—")
                                KeyValueRow(key: "设计容量", value: b.designCapacitymAh.map { "\($0) mAh" } ?? "—")
                                KeyValueRow(key: "满充容量", value: b.maxCapacitymAh.map { "\($0) mAh" } ?? "—")
                                KeyValueRow(key: "当前电量", value: b.currentCapacitymAh.map { "\($0) mAh" } ?? "—")
                            }
                            .frame(minWidth: 220)
                        }
                    } else {
                        Text("此 Mac 无电池").foregroundStyle(Theme.inkDim)
                    }
                }
            }
            if b.isPresent {
                HStack(spacing: 12) {
                    StatTile(label: "电池功率", value: b.powerW.map { String(format: "%.2f", $0) } ?? "—", unit: "W",
                             caption: (b.powerW ?? 0) < 0 ? "放电" : "充电/空闲")
                    StatTile(label: "电压", value: b.voltageV.map { String(format: "%.2f", $0) } ?? "—", unit: "V")
                    StatTile(label: "电流", value: b.amperagemA.map { String(format: "%.0f", $0) } ?? "—", unit: "mA")
                    StatTile(label: "电池温度", value: b.temperatureC.map { String(format: "%.1f", $0) } ?? "—", unit: "°C")
                    StatTile(label: "适配器", value: b.adapterWatts.map(String.init) ?? "—", unit: b.adapterWatts == nil ? "" : "W",
                             caption: b.adapterName)
                    StatTile(label: "低电量模式", value: b.lowPowerMode ? "开" : "关")
                }
            }
            if !store.history.cpuPower.values.isEmpty {
                GlassCard("功耗历史", subtitle: "W", symbol: "chart.xyaxis.line") {
                    ChartLegend(items: [("CPU", Theme.s1, Fmt.watts(s.cpuW)), ("GPU", Theme.s2, Fmt.watts(s.gpuW)),
                                        ("ANE", Theme.s3, Fmt.watts(s.aneW)), ("DRAM", Theme.s4, Fmt.watts(s.dramW))])
                } content: {
                    LiveChart(lines: [ChartLine(name: "CPU", color: Theme.s1, values: store.history.cpuPower.values),
                                      ChartLine(name: "GPU", color: Theme.s2, values: store.history.gpuPower.values),
                                      ChartLine(name: "ANE", color: Theme.s3, values: store.history.anePower.values),
                                      ChartLine(name: "DRAM", color: Theme.s4, values: store.history.dramPower.values)],
                              height: 180, stacked: true, format: { Fmt.watts($0) }, interval: store.interval)
                }
            }
            if !store.sensors.power.isEmpty {
                GlassCard("电源轨 (SMC)", subtitle: "\(store.sensors.power.count)", symbol: "powerplug") {
                    let named = store.sensors.power.filter { $0.name != $0.id }
                    let raw = store.sensors.power.filter { $0.name == $0.id }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 18)], spacing: 8) {
                        ForEach(named) { r in
                            KeyValueRow(key: r.name, value: String(format: "%.2f %@", r.value, r.unit.rawValue))
                        }
                    }
                    if !raw.isEmpty {
                        DisclosureGroup("未标注的电源键（\(raw.count)）") {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 6) {
                                ForEach(raw) { r in
                                    KeyValueRow(key: r.name, value: String(format: "%.2f %@", r.value, r.unit.rawValue))
                                }
                            }
                            .padding(.top, 8)
                        }
                        .font(.system(size: 11.5)).foregroundStyle(Theme.inkFaint)
                    }
                }
            }
        }
    }
}

// MARK: - Sensors

struct SensorsPage: View {
    @EnvironmentObject var store: MonitorStore
    @State private var showRaw = false

    var body: some View {
        let s = store.sensors
        PageScaffold(title: "传感器", subtitle: "\(s.temperatures.count) 个温度传感器 · \(s.fans.count) 个风扇 · \(s.power.count) 个电源轨") {
            HStack(spacing: 12) {
                StatTile(label: "CPU 温度", value: s.cpuTemperature.map { String(format: "%.1f", $0) } ?? "—", unit: "°C")
                StatTile(label: "GPU 温度", value: s.gpuTemperature.map { String(format: "%.1f", $0) } ?? "—", unit: "°C")
                StatTile(label: "最高温度", value: s.temperatures.map(\.value).max().map { String(format: "%.1f", $0) } ?? "—", unit: "°C",
                         caption: s.temperatures.max { $0.value < $1.value }?.name)
                StatTile(label: "整机功耗", value: s.systemPowerW.map { String(format: "%.2f", $0) } ?? "—", unit: "W")
            }
            if !store.history.cpuTemp.values.isEmpty {
                GlassCard("温度历史", subtitle: "°C", symbol: "chart.xyaxis.line") {
                    ChartLegend(items: [("CPU", Theme.s1, Fmt.celsius(s.cpuTemperature)), ("GPU", Theme.s2, Fmt.celsius(s.gpuTemperature))])
                } content: {
                    LiveChart(lines: [ChartLine(name: "CPU", color: Theme.s1, values: store.history.cpuTemp.values),
                                      ChartLine(name: "GPU", color: Theme.s2, values: store.history.gpuTemp.values)],
                              height: 150, format: { String(format: "%.0f°", $0) }, interval: store.interval * 2)
                }
            }
            if !s.fans.isEmpty {
                GlassCard("风扇", symbol: "fan") {
                    HStack(spacing: 14) {
                        ForEach(s.fans) { f in
                            VStack(alignment: .leading, spacing: 8) {
                                MetricLabel(text: f.name)
                                BigNumber(value: "\(Int(f.currentRPM))", unit: "RPM", size: 26)
                                BarMeter(value: f.ratio, color: Theme.s1)
                                Text("\(Int(f.minRPM)) – \(Int(f.maxRPM)) RPM").font(Theme.mono(10)).foregroundStyle(Theme.inkFaint)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            let groups = SensorGroup.allCases.filter { g in g != .other && s.temperatures.contains { $0.group == g } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16, alignment: .top)], spacing: 16) {
                ForEach(groups, id: \.self) { g in
                    GlassCard(groupName(g), subtitle: "\(s.temperatures.filter { $0.group == g }.count)", symbol: "thermometer.medium") {
                        VStack(spacing: 9) {
                            ForEach(s.temperatures.filter { $0.group == g }) { r in
                                HStack(spacing: 10) {
                                    Text(r.name).font(.system(size: 11.5)).foregroundStyle(Theme.inkDim).lineLimit(1)
                                        .frame(width: 150, alignment: .leading)
                                    BarMeter(value: r.value / 110, color: Theme.temperature(r.value), height: 4)
                                    Text(String(format: "%.1f°", r.value)).font(Theme.mono(11.5)).foregroundStyle(Theme.ink)
                                        .frame(width: 50, alignment: .trailing)
                                }
                                .help(r.id)
                            }
                        }
                    }
                }
            }
            let others = s.temperatures.filter { $0.group == .other }
            if !others.isEmpty {
                GlassCard("未标注的温度键", subtitle: "\(others.count) · SMC 原始键名", symbol: "questionmark.circle") {
                    DisclosureGroup(isExpanded: $showRaw) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 6) {
                            ForEach(others) { r in
                                KeyValueRow(key: r.name, value: String(format: "%.1f°", r.value))
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        Text("苹果未公开这些传感器的位置，按原始键名列出")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.inkFaint)
                    }
                }
            }
            if s.temperatures.isEmpty {
                GlassCard("温度") { Text("正在读取传感器…").foregroundStyle(Theme.inkDim) }
            }
        }
    }

    private func groupName(_ g: SensorGroup) -> String {
        switch g {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "内存"
        case .storage: "存储"
        case .battery: "电池"
        case .system: "机身与环境"
        case .other: "其他"
        }
    }
}

// MARK: - Storage

struct StoragePage: View {
    @EnvironmentObject var store: MonitorStore

    var body: some View {
        let io = store.diskIO
        PageScaffold(title: "存储", subtitle: "\(store.volumes.count) 个卷 · 开机以来读取 \(Fmt.bytes(io.totalBytesRead)) · 写入 \(Fmt.bytes(io.totalBytesWritten))") {
            HStack(spacing: 12) {
                StatTile(label: "读取", value: Fmt.split(Fmt.rate(io.readBytesPerSec)).0, unit: Fmt.split(Fmt.rate(io.readBytesPerSec)).1)
                StatTile(label: "写入", value: Fmt.split(Fmt.rate(io.writeBytesPerSec)).0, unit: Fmt.split(Fmt.rate(io.writeBytesPerSec)).1)
                StatTile(label: "读 IOPS", value: Fmt.count(io.readOpsPerSec))
                StatTile(label: "写 IOPS", value: Fmt.count(io.writeOpsPerSec))
                StatTile(label: "SSD 温度", value: store.sensors.temperatures.first { $0.group == .storage }.map { String(format: "%.1f", $0.value) } ?? "—", unit: "°C")
            }
            GlassCard("磁盘吞吐", symbol: "chart.xyaxis.line") {
                ChartLegend(items: [("读取", Theme.s1, Fmt.rate(io.readBytesPerSec)), ("写入", Theme.s3, Fmt.rate(io.writeBytesPerSec))])
            } content: {
                LiveChart(lines: [ChartLine(name: "读取", color: Theme.s1, values: store.history.diskRead.values),
                                  ChartLine(name: "写入", color: Theme.s3, values: store.history.diskWrite.values)],
                          height: 170, format: { Fmt.rate($0) }, interval: store.interval)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16)], spacing: 16) {
                ForEach(store.volumes) { v in
                    GlassCard(v.name, subtitle: v.mountPoint, symbol: v.isInternal ? "internaldrive" : "externaldrive") {
                        HStack(spacing: 6) {
                            Tag(text: v.fileSystem.uppercased())
                            if v.isRemovable { Tag(text: "可移除", color: Theme.warning) }
                        }
                    } content: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                BigNumber(value: Fmt.split(Fmt.bytes(v.available)).0, unit: Fmt.split(Fmt.bytes(v.available)).1 + " 可用", size: 26)
                                Spacer()
                                Text(Fmt.percent(v.usedRatio)).font(Theme.mono(13)).foregroundStyle(Theme.ink)
                            }
                            BarMeter(value: v.usedRatio, color: Theme.load(v.usedRatio), height: 8)
                            KeyValueRow(key: "总容量", value: Fmt.bytes(v.total))
                            KeyValueRow(key: "已使用", value: Fmt.bytes(v.used))
                            KeyValueRow(key: "可清除空间", value: Fmt.bytes(v.available > v.free ? v.available - v.free : 0))
                        }
                    }
                }
            }
            TopProcessesCard(title: "磁盘活动 Top", sort: .disk, count: 8)
        }
    }
}

// MARK: - Network

struct NetworkPage: View {
    @EnvironmentObject var store: MonitorStore

    var body: some View {
        let n = store.network
        PageScaffold(title: "网络", subtitle: "\(n.interfaces.count) 个活动接口 · 累计下行 \(Fmt.bytes(n.totalRx)) · 上行 \(Fmt.bytes(n.totalTx))") {
            HStack(spacing: 12) {
                StatTile(label: "下行", value: Fmt.split(Fmt.rate(n.totalRxPerSec)).0, unit: Fmt.split(Fmt.rate(n.totalRxPerSec)).1,
                         caption: "峰值 \(Fmt.rate(store.history.netRx.peak))")
                StatTile(label: "上行", value: Fmt.split(Fmt.rate(n.totalTxPerSec)).0, unit: Fmt.split(Fmt.rate(n.totalTxPerSec)).1,
                         caption: "峰值 \(Fmt.rate(store.history.netTx.peak))")
                StatTile(label: "TCP 连接", value: n.activeConnections.map(String.init) ?? "—")
                StatTile(label: "主接口", value: n.interfaces.first { $0.isPrimary }?.displayName ?? "—",
                         caption: n.interfaces.first { $0.isPrimary }?.ipv4.first)
            }
            GlassCard("吞吐", symbol: "chart.xyaxis.line") {
                ChartLegend(items: [("下行", Theme.s1, Fmt.rate(n.totalRxPerSec)), ("上行", Theme.s3, Fmt.rate(n.totalTxPerSec))])
            } content: {
                LiveChart(lines: [ChartLine(name: "下行", color: Theme.s1, values: store.history.netRx.values),
                                  ChartLine(name: "上行", color: Theme.s3, values: store.history.netTx.values)],
                          height: 170, format: { Fmt.rate($0) }, interval: store.interval)
            }
            HStack(alignment: .top, spacing: 16) {
                if let w = n.wifi { wifiCard(w) }
                VStack(spacing: 16) {
                    // utun tunnels with only a link-local address are system plumbing (iCloud relay, etc.).
                    ForEach(n.interfaces.filter { !$0.name.hasPrefix("utun") || !$0.ipv4.isEmpty || $0.rxBytesPerSec + $0.txBytesPerSec > 0 }) { i in
                        interfaceCard(i)
                    }
                }
            }
        }
    }

    private func wifiCard(_ w: WiFiInfo) -> some View {
        let snr = w.rssi - w.noise
        let quality: StatusLevel = w.rssi > -60 ? .good : w.rssi > -72 ? .warning : .critical
        return GlassCard("Wi-Fi", subtitle: w.interfaceName, symbol: "wifi") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(w.ssid ?? "（需定位权限以显示名称）").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                    Spacer()
                    StatusBadge(level: quality, text: quality == .good ? "信号良好" : quality == .warning ? "信号一般" : "信号弱")
                }
                HStack(spacing: 10) {
                    StatTile(label: "RSSI", value: "\(w.rssi)", unit: "dBm")
                    StatTile(label: "噪声", value: "\(w.noise)", unit: "dBm")
                    StatTile(label: "信噪比", value: "\(snr)", unit: "dB")
                }
                BarMeter(value: Double(min(max(w.rssi + 90, 0), 60)) / 60, color: quality.color)
                KeyValueRow(key: "协商速率", value: String(format: "%.0f Mbps", w.transmitRateMbps))
                KeyValueRow(key: "信道", value: [w.channel.map { "\($0)" }, w.band, w.channelWidthMHz.map { "\($0) MHz" }].compactMap { $0 }.joined(separator: " · "))
                KeyValueRow(key: "协议", value: w.phyMode ?? "—")
                KeyValueRow(key: "安全性", value: w.security ?? "—")
            }
        }
        .frame(maxWidth: 420)
    }

    private func interfaceCard(_ i: NetworkInterfaceStats) -> some View {
        GlassCard(i.displayName, subtitle: i.name, symbol: i.name.hasPrefix("utun") ? "lock.shield" : "point.3.connected.trianglepath.dotted") {
            if i.isPrimary { Tag(text: "PRIMARY", color: Theme.accent) }
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 2) {
                        MetricLabel(text: "↓ 下行")
                        Text(Fmt.rate(i.rxBytesPerSec)).font(Theme.mono(14)).foregroundStyle(Theme.ink)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        MetricLabel(text: "↑ 上行")
                        Text(Fmt.rate(i.txBytesPerSec)).font(Theme.mono(14)).foregroundStyle(Theme.ink)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        MetricLabel(text: "包/秒")
                        Text("\(Fmt.count(i.rxPacketsPerSec)) / \(Fmt.count(i.txPacketsPerSec))").font(Theme.mono(14)).foregroundStyle(Theme.ink)
                    }
                }
                ForEach(i.ipv4, id: \.self) { KeyValueRow(key: "IPv4", value: $0) }
                ForEach(i.ipv6.prefix(2), id: \.self) { KeyValueRow(key: "IPv6", value: $0) }
                if let mac = i.macAddress { KeyValueRow(key: "MAC", value: mac) }
                KeyValueRow(key: "累计 收 / 发", value: "\(Fmt.bytes(i.rxTotal)) / \(Fmt.bytes(i.txTotal))")
                if i.errorsIn + i.errorsOut > 0 {
                    KeyValueRow(key: "错误 入 / 出", value: "\(i.errorsIn) / \(i.errorsOut)")
                }
            }
        }
    }
}
