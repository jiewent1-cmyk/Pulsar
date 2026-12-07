import SwiftUI

struct CPUPage: View {
    @EnvironmentObject var store: MonitorStore

    var body: some View {
        let cpu = store.cpu
        PageScaffold(title: "处理器", subtitle: "\(store.system.chipName) · \(store.system.physicalCores) 物理核 / \(store.system.logicalCores) 逻辑核 · \(store.system.architecture)") {
            HStack(alignment: .top, spacing: 16) {
                GlassCard("总占用", symbol: "cpu") {
                    HStack(spacing: 20) {
                        RingGauge(value: cpu.total, color: Theme.load(cpu.total), lineWidth: 11, size: 150) {
                            VStack(spacing: 2) {
                                BigNumber(value: Fmt.number(cpu.total * 100, decimals: 1), unit: "%", size: 30)
                                MetricLabel(text: "total")
                            }
                        }
                        VStack(alignment: .leading, spacing: 9) {
                            KeyValueRow(key: "用户", value: Fmt.percent(cpu.user, decimals: 1), swatch: Theme.s1)
                            KeyValueRow(key: "系统", value: Fmt.percent(cpu.system, decimals: 1), swatch: Theme.s2)
                            KeyValueRow(key: "Nice", value: Fmt.percent(cpu.nice, decimals: 1))
                            KeyValueRow(key: "空闲", value: Fmt.percent(cpu.idle, decimals: 1))
                            Divider().overlay(Theme.hairline)
                            KeyValueRow(key: "进程 / 线程", value: "\(cpu.processCount) / \(cpu.threadCount)")
                            KeyValueRow(key: "上下文切换", value: cpu.contextSwitchesPerSec.map { Fmt.count($0) + "/s" } ?? "—")
                            KeyValueRow(key: "中断", value: cpu.interruptsPerSec.map { Fmt.count($0) + "/s" } ?? "—")
                        }
                        .frame(minWidth: 210)
                    }
                }
                .frame(maxWidth: 520)
                GlassCard("系统负载", subtitle: "load average", symbol: "gauge.with.dots.needle.33percent") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            StatTile(label: "1 分钟", value: Fmt.number(cpu.loadAverage.one, decimals: 2))
                            StatTile(label: "5 分钟", value: Fmt.number(cpu.loadAverage.five, decimals: 2))
                            StatTile(label: "15 分钟", value: Fmt.number(cpu.loadAverage.fifteen, decimals: 2))
                        }
                        let per = cpu.loadAverage.one / Double(max(1, store.system.logicalCores))
                        HStack {
                            Text("每核负载").font(.system(size: 12)).foregroundStyle(Theme.inkDim)
                            Spacer()
                            StatusBadge(level: per < 0.7 ? .good : per < 1.0 ? .warning : .critical,
                                        text: per < 0.7 ? "宽裕" : per < 1.0 ? "繁忙" : "过载")
                        }
                        BarMeter(value: per, color: Theme.load(per))
                        KeyValueRow(key: "温度", value: Fmt.celsius(store.sensors.cpuTemperature))
                        KeyValueRow(key: "CPU 功耗", value: Fmt.watts(store.soc.cpuW))
                    }
                }
            }

            GlassCard("占用历史", subtitle: "\(Int(Double(store.history.cpuTotal.values.count) * store.interval)) s", symbol: "chart.xyaxis.line") {
                ChartLegend(items: [("用户", Theme.s1, Fmt.percent(cpu.user)), ("系统", Theme.s2, Fmt.percent(cpu.system + cpu.nice))])
            } content: {
                LiveChart(lines: [ChartLine(name: "用户", color: Theme.s1, values: store.history.cpuUser.values),
                                  ChartLine(name: "系统", color: Theme.s2, values: store.history.cpuSystem.values)],
                          maxY: 1, height: 170, stacked: true, format: { Fmt.percent($0) }, interval: store.interval)
            }

            if !store.soc.clusters.isEmpty {
                GlassCard("集群频率", subtitle: "DVFS · IOReport", symbol: "waveform") {
                    HStack(spacing: 14) {
                        ForEach(store.soc.clusters.filter { $0.name != "GPU" }) { c in
                            ClusterTile(c: c, history: store.history.clusterFreq[c.name]?.values ?? [])
                        }
                    }
                }
            }

            GlassCard("逐核占用", subtitle: "P = 性能核 · E = 能效核", symbol: "square.grid.3x3") {
                CoreGrid(cores: cpu.cores, history: store.history.cores)
            }

            TopProcessesCard(title: "CPU 占用 Top", sort: .cpu, count: 8)
        }
    }
}

struct ClusterTile: View {
    var c: ClusterActivity
    var history: [Double]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                MetricLabel(text: c.name)
                Spacer()
                Text("活跃 \(Fmt.percent(c.activeResidency))").font(Theme.mono(10)).foregroundStyle(Theme.inkDim)
            }
            BigNumber(value: Fmt.split(Fmt.mhz(c.frequencyMHz)).0, unit: Fmt.split(Fmt.mhz(c.frequencyMHz)).1, size: 24)
            BarMeter(value: c.maxFrequencyMHz > 0 ? c.frequencyMHz / c.maxFrequencyMHz : 0, color: Theme.s2, height: 4)
            Sparkline(values: history, color: Theme.s2, maxY: c.maxFrequencyMHz > 0 ? c.maxFrequencyMHz : nil)
                .frame(height: 28)
            Text("最高 \(Fmt.mhz(c.maxFrequencyMHz))").font(Theme.mono(9.5)).foregroundStyle(Theme.inkFaint)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.025)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
    }
}

struct CoreGrid: View {
    var cores: [CPUCoreLoad]
    var history: [Int: Series]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], spacing: 10) {
            ForEach(cores) { core in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("#\(core.id)").font(Theme.mono(10)).foregroundStyle(Theme.inkFaint)
                        Tag(text: core.kind == .performance ? "P" : core.kind == .efficiency ? "E" : "·",
                            color: core.kind == .performance ? Theme.s1 : Theme.s4)
                        Spacer()
                        Text(Fmt.percent(core.total)).font(Theme.mono(12)).foregroundStyle(Theme.ink)
                            .contentTransition(.numericText())
                    }
                    Sparkline(values: history[core.id]?.values ?? [], color: Theme.load(core.total), maxY: 1)
                        .frame(height: 30)
                    HStack(spacing: 2) {
                        Rectangle().fill(Theme.s1).frame(width: max(0, 104 * core.user))
                        Rectangle().fill(Theme.s2).frame(width: max(0, 104 * (core.system + core.nice)))
                        Spacer(minLength: 0)
                    }
                    .frame(height: 3)
                    .background(Color.white.opacity(0.05))
                    .clipShape(Capsule())
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.025)))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(core.total > 0.85 ? Theme.critical.opacity(0.5) : Theme.hairline))
            }
        }
    }
}
