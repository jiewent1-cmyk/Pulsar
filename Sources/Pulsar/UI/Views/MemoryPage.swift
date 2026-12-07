import SwiftUI

struct MemoryPage: View {
    @EnvironmentObject var store: MonitorStore
    @State private var purging = false
    @State private var message: String?

    var body: some View {
        let m = store.memory
        PageScaffold(title: "内存", subtitle: "\(Fmt.bytes(m.total, decimals: 0)) 统一内存 · 页面大小 \(vm_kernel_page_size / 1024) KB") {
            HStack(alignment: .top, spacing: 16) {
                GlassCard("占用", symbol: "memorychip") {
                    HStack(spacing: 22) {
                        RingGauge(value: m.usedRatio, color: pressureColor, lineWidth: 11, size: 150) {
                            VStack(spacing: 2) {
                                BigNumber(value: Fmt.split(Fmt.bytes(m.used)).0, unit: Fmt.split(Fmt.bytes(m.used)).1, size: 26)
                                MetricLabel(text: "已使用")
                            }
                        }
                        VStack(alignment: .leading, spacing: 9) {
                            KeyValueRow(key: "物理内存", value: Fmt.bytes(m.total))
                            KeyValueRow(key: "已使用", value: Fmt.bytes(m.used))
                            KeyValueRow(key: "可用（空闲）", value: Fmt.bytes(m.free))
                            KeyValueRow(key: "活跃", value: Fmt.bytes(m.active))
                            KeyValueRow(key: "非活跃", value: Fmt.bytes(m.inactive))
                            KeyValueRow(key: "可清除", value: Fmt.bytes(m.purgeable))
                        }
                        .frame(minWidth: 210)
                    }
                }
                GlassCard("内存压力", symbol: "gauge.with.dots.needle.67percent") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            BigNumber(value: Fmt.number(m.pressureLevel * 100, decimals: 0), unit: "%", size: 34)
                            Spacer()
                            StatusBadge(level: m.pressure == .normal ? .good : m.pressure == .warning ? .warning : .critical,
                                        text: m.pressure == .normal ? "正常" : m.pressure == .warning ? "偏高" : "严重")
                        }
                        Sparkline(values: store.history.memPressure.values, color: pressureColor, maxY: 1).frame(height: 40)
                        KeyValueRow(key: "交换区", value: "\(Fmt.bytes(m.swapUsed)) / \(Fmt.bytes(m.swapTotal))")
                        BarMeter(value: m.swapTotal > 0 ? Double(m.swapUsed) / Double(m.swapTotal) : 0, color: Theme.warning, height: 4)
                        HStack(spacing: 8) {
                            Button {
                                purge()
                            } label: {
                                Label(purging ? "释放中…" : "释放非活跃内存", systemImage: "wind")
                            }
                            .buttonStyle(NeonButtonStyle())
                            .disabled(purging)
                            .help("运行 /usr/sbin/purge，需要管理员密码")
                            if let message { Text(message).font(.system(size: 11)).foregroundStyle(Theme.inkDim) }
                        }
                    }
                }
            }

            GlassCard("内存构成", symbol: "chart.bar.doc.horizontal") {
                SegmentBar(segments: [
                    Segment(name: "App 内存", value: Double(m.appMemory), color: Theme.s1),
                    Segment(name: "联动（Wired）", value: Double(m.wired), color: Theme.s2),
                    Segment(name: "已压缩", value: Double(m.compressed), color: Theme.s3),
                    Segment(name: "缓存的文件", value: Double(m.cachedFiles), color: Theme.s4),
                ], total: Double(m.total))
            }

            HStack(alignment: .top, spacing: 16) {
                GlassCard("占用历史", symbol: "chart.xyaxis.line") {
                    LiveChart(lines: [ChartLine(name: "已使用", color: Theme.s1, values: store.history.memUsed.values)],
                              maxY: 1, height: 150, format: { Fmt.percent($0) }, interval: store.interval)
                }
                GlassCard("分页活动", subtitle: "每秒", symbol: "arrow.left.arrow.right") {
                    VStack(spacing: 8) {
                        HStack(spacing: 10) {
                            StatTile(label: "页面换入", value: Fmt.count(m.pageInsPerSec), unit: "/s")
                            StatTile(label: "页面换出", value: Fmt.count(m.pageOutsPerSec), unit: "/s")
                        }
                        HStack(spacing: 10) {
                            StatTile(label: "交换换入", value: Fmt.count(m.swapInsPerSec), unit: "/s")
                            StatTile(label: "交换换出", value: Fmt.count(m.swapOutsPerSec), unit: "/s")
                        }
                        HStack(spacing: 10) {
                            StatTile(label: "压缩", value: Fmt.count(m.compressionsPerSec), unit: "/s")
                            StatTile(label: "解压", value: Fmt.count(m.decompressionsPerSec), unit: "/s")
                        }
                    }
                }
            }

            TopProcessesCard(title: "内存占用 Top", sort: .memory, count: 10)
        }
    }

    private var pressureColor: Color {
        switch store.memory.pressure {
        case .normal: Theme.s1
        case .warning: Theme.warning
        case .critical: Theme.critical
        }
    }

    private func purge() {
        purging = true
        message = nil
        let before = store.memory.free
        Task {
            do {
                try await ProcessManager.shared.purgeMemory()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let after = store.memory.free
                message = after > before ? "已释放约 \(Fmt.bytes(after - before))" : "完成"
            } catch {
                message = error.localizedDescription
            }
            purging = false
        }
    }
}
