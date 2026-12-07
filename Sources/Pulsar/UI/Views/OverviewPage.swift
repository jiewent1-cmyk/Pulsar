import SwiftUI

struct OverviewPage: View {
    @EnvironmentObject var store: MonitorStore

    var body: some View {
        PageScaffold(title: "系统总览", subtitle: "\(store.system.chipName) · \(store.system.performanceCores)P + \(store.system.efficiencyCores)E 核 · \(Fmt.bytes(store.system.physicalMemory, decimals: 0)) 统一内存") {
            heroRow
            HStack(alignment: .top, spacing: 16) {
                GlassCard("处理器负载", subtitle: "120 s", symbol: "waveform.path.ecg") {
                    ChartLegend(items: [("用户", Theme.s1, Fmt.percent(store.cpu.user)),
                                        ("系统", Theme.s2, Fmt.percent(store.cpu.system + store.cpu.nice))])
                } content: {
                    LiveChart(lines: [ChartLine(name: "用户", color: Theme.s1, values: store.history.cpuUser.values),
                                      ChartLine(name: "系统", color: Theme.s2, values: store.history.cpuSystem.values)],
                              maxY: 1, stacked: true, format: { Fmt.percent($0) }, interval: store.interval)
                }
                GlassCard("网络吞吐", subtitle: "120 s", symbol: "arrow.up.arrow.down") {
                    ChartLegend(items: [("下行", Theme.s1, Fmt.rate(store.network.totalRxPerSec)),
                                        ("上行", Theme.s3, Fmt.rate(store.network.totalTxPerSec))])
                } content: {
                    LiveChart(lines: [ChartLine(name: "下行", color: Theme.s1, values: store.history.netRx.values),
                                      ChartLine(name: "上行", color: Theme.s3, values: store.history.netTx.values)],
                              format: { Fmt.rate($0) }, interval: store.interval)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                thermalCard
                powerCard
                batteryCard
            }
            HStack(alignment: .top, spacing: 16) {
                TopProcessesCard(title: "CPU 占用 Top", sort: .cpu)
                TopProcessesCard(title: "内存占用 Top", sort: .memory)
            }
        }
    }

    private var heroRow: some View {
        HStack(spacing: 16) {
            HeroGauge(label: "CPU", value: store.cpu.total, color: Theme.load(store.cpu.total),
                      detail: "\(store.cpu.cores.count) 线程 · 负载 \(String(format: "%.2f", store.cpu.loadAverage.one))",
                      spark: store.history.cpuTotal.values)
            HeroGauge(label: "内存", value: store.memory.usedRatio, color: pressureColor,
                      detail: "\(Fmt.bytes(store.memory.used)) / \(Fmt.bytes(store.memory.total, decimals: 0))",
                      spark: store.history.memUsed.values)
            HeroGauge(label: "GPU", value: store.gpus.first?.deviceUtilization ?? 0, color: Theme.s2,
                      detail: store.gpus.first.map { "\($0.coreCount.map { "\($0) 核" } ?? "") \(Fmt.bytes($0.memoryUsed ?? 0))" } ?? "—",
                      spark: store.history.gpu.values)
            let root = store.volumes.first { $0.isRoot } ?? store.volumes.first
            HeroGauge(label: "磁盘", value: root?.usedRatio ?? 0, color: Theme.load(root?.usedRatio ?? 0),
                      detail: root.map { "可用 \(Fmt.bytes($0.available))" } ?? "—",
                      spark: store.history.diskRead.values.enumerated().map { $1 + (store.history.diskWrite.values[safe: $0] ?? 0) },
                      sparkAuto: true)
        }
    }

    private var pressureColor: Color {
        switch store.memory.pressure {
        case .normal: Theme.s1
        case .warning: Theme.warning
        case .critical: Theme.critical
        }
    }

    private var thermalCard: some View {
        GlassCard("温度", symbol: "thermometer.medium") {
            VStack(spacing: 12) {
                HStack {
                    tempTile("CPU", store.sensors.cpuTemperature)
                    tempTile("GPU", store.sensors.gpuTemperature)
                }
                if store.sensors.fans.isEmpty {
                    KeyValueRow(key: "风扇", value: "无风扇（被动散热）")
                } else {
                    ForEach(store.sensors.fans) { f in
                        KeyValueRow(key: f.name, value: "\(Int(f.currentRPM)) RPM")
                    }
                }
                Sparkline(values: store.history.cpuTemp.values, color: Theme.s3)
                    .frame(height: 34)
            }
        }
    }

    private func tempTile(_ label: String, _ v: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MetricLabel(text: label)
            BigNumber(value: v.map { String(format: "%.1f", $0) } ?? "—", unit: "°C", size: 24)
            BarMeter(value: (v ?? 0) / 110, color: Theme.temperature(v ?? 0), height: 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var powerCard: some View {
        GlassCard("SoC 功耗", symbol: "bolt.fill") {
            VStack(alignment: .leading, spacing: 10) {
                BigNumber(value: store.soc.packageW.map { String(format: "%.2f", $0) } ?? "—", unit: "W", size: 30)
                KeyValueRow(key: "CPU", value: Fmt.watts(store.soc.cpuW), swatch: Theme.s1)
                KeyValueRow(key: "GPU", value: Fmt.watts(store.soc.gpuW), swatch: Theme.s2)
                KeyValueRow(key: "神经网络引擎", value: Fmt.watts(store.soc.aneW), swatch: Theme.s3)
                KeyValueRow(key: "整机", value: Fmt.watts(store.sensors.systemPowerW))
            }
        }
    }

    private var batteryCard: some View {
        GlassCard("电源", symbol: store.battery.isCharging ? "battery.100.bolt" : "battery.75") {
            if store.battery.isPresent {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        BigNumber(value: "\(Int(store.battery.level * 100))", unit: "%", size: 30)
                        Spacer()
                        Text(store.battery.isCharging ? "充电中" : store.battery.isPluggedIn ? "已接电源" : "电池供电")
                            .font(.system(size: 11)).foregroundStyle(Theme.inkDim)
                    }
                    BarMeter(value: store.battery.level, color: store.battery.level < 0.2 ? Theme.critical : Theme.s4)
                    KeyValueRow(key: "健康度", value: store.battery.health.map { Fmt.percent($0) } ?? "—")
                    KeyValueRow(key: "循环次数", value: store.battery.cycleCount.map(String.init) ?? "—")
                    KeyValueRow(key: "功率", value: Fmt.watts(store.battery.powerW))
                }
            } else {
                Text("此 Mac 无电池").font(.system(size: 12)).foregroundStyle(Theme.inkDim)
            }
        }
    }
}

struct HeroGauge: View {
    var label: String
    var value: Double
    var color: Color
    var detail: String
    var spark: [Double]
    var sparkAuto = false

    var body: some View {
        HStack(spacing: 14) {
            RingGauge(value: value, color: color, lineWidth: 8, size: 104) {
                VStack(spacing: 0) {
                    Text("\(Int((value * 100).rounded()))")
                        .font(.system(size: 26, weight: .light, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .contentTransition(.numericText())
                    Text("%").font(Theme.mono(10)).foregroundStyle(Theme.inkFaint)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(label).font(.system(size: 15, weight: .medium)).tracking(1.5).foregroundStyle(Theme.ink)
                Text(detail).font(Theme.mono(10)).foregroundStyle(Theme.inkFaint).lineLimit(2)
                Sparkline(values: spark, color: color, maxY: sparkAuto ? nil : 1)
                    .frame(height: 30)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardSurface())
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
