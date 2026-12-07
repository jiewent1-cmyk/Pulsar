import SwiftUI

struct MenuBarLabel: View {
    @EnvironmentObject var store: MonitorStore
    var body: some View {
        Text("\(Int((store.cpu.total * 100).rounded()))% · \(Int((store.memory.usedRatio * 100).rounded()))%")
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .monospacedDigit()
    }
}

struct MenuBarPanel: View {
    @EnvironmentObject var store: MonitorStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("PULSAR").font(.system(size: 12, weight: .semibold)).tracking(3).foregroundStyle(Theme.ink)
                Spacer()
                Text(store.system.chipName).font(Theme.mono(10)).foregroundStyle(Theme.inkFaint)
            }
            HStack(spacing: 10) {
                mini("CPU", store.cpu.total, Theme.load(store.cpu.total))
                mini("内存", store.memory.usedRatio, Theme.s1)
                mini("GPU", store.gpus.first?.deviceUtilization ?? 0, Theme.s2)
            }
            VStack(spacing: 6) {
                KeyValueRow(key: "下行 / 上行", value: "\(Fmt.rate(store.network.totalRxPerSec)) / \(Fmt.rate(store.network.totalTxPerSec))")
                KeyValueRow(key: "磁盘 读 / 写", value: "\(Fmt.rate(store.diskIO.readBytesPerSec)) / \(Fmt.rate(store.diskIO.writeBytesPerSec))")
                KeyValueRow(key: "CPU 温度", value: Fmt.celsius(store.sensors.cpuTemperature))
                KeyValueRow(key: "SoC 功耗", value: Fmt.watts(store.soc.packageW))
                if store.battery.isPresent {
                    KeyValueRow(key: "电池", value: "\(Int(store.battery.level * 100))%\(store.battery.isCharging ? " 充电中" : "")")
                }
            }
            Divider().overlay(Theme.hairline)
            MetricLabel(text: "CPU 占用最高")
            ForEach(store.processes.sorted { $0.cpu > $1.cpu }.prefix(5)) { p in
                HStack(spacing: 8) {
                    Image(nsImage: ProcessIcons.icon(for: p))
                    Text(p.name).font(.system(size: 11.5)).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer()
                    Text(String(format: "%.1f%%", p.cpu * 100)).font(Theme.mono(11)).foregroundStyle(Theme.inkDim)
                }
            }
            Divider().overlay(Theme.hairline)
            HStack {
                Button("打开 Pulsar") { open(.overview) }.buttonStyle(NeonButtonStyle())
                Button("清理缓存") { open(.cleaner) }.buttonStyle(NeonButtonStyle(prominent: false))
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.inkDim)
                .help("退出 Pulsar")
            }
        }
        .padding(16)
        .frame(width: 330)
        .background(Theme.surface)
        .preferredColorScheme(.dark)
    }

    private func open(_ s: Section) {
        Navigator.shared.section = s
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func mini(_ label: String, _ v: Double, _ c: Color) -> some View {
        RingGauge(value: v, color: c, lineWidth: 5, size: 86) {
            VStack(spacing: 0) {
                Text("\(Int((v * 100).rounded()))").font(.system(size: 18, weight: .light, design: .monospaced)).foregroundStyle(Theme.ink)
                Text(label).font(.system(size: 9)).foregroundStyle(Theme.inkFaint)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: MonitorStore
    @AppStorage("showMenuBar") private var showMenuBar = true

    var body: some View {
        Form {
            Picker("采样间隔", selection: $store.interval) {
                Text("0.5 秒").tag(0.5)
                Text("1 秒").tag(1.0)
                Text("2 秒").tag(2.0)
                Text("5 秒").tag(5.0)
            }
            Toggle("在菜单栏显示", isOn: $showMenuBar)
            Text("温度、进程每 2 个周期采样一次；电池每 5 个周期；卷容量每 15 个周期。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 420)
    }
}
