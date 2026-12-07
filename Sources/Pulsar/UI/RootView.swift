import SwiftUI

enum Section: String, CaseIterable, Identifiable {
    case overview, cpu, memory, gpu, power, sensors, storage, network, processes, cleaner
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "总览"
        case .cpu: "处理器"
        case .memory: "内存"
        case .gpu: "图形"
        case .power: "功耗与电池"
        case .sensors: "传感器"
        case .storage: "存储"
        case .network: "网络"
        case .processes: "进程管理"
        case .cleaner: "缓存清理"
        }
    }

    var code: String {
        switch self {
        case .overview: "OVR"
        case .cpu: "CPU"
        case .memory: "MEM"
        case .gpu: "GPU"
        case .power: "PWR"
        case .sensors: "SNS"
        case .storage: "DSK"
        case .network: "NET"
        case .processes: "PRC"
        case .cleaner: "CLN"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "cube.transparent"
        case .power: "bolt"
        case .sensors: "thermometer.medium"
        case .storage: "internaldrive"
        case .network: "network"
        case .processes: "list.bullet.rectangle"
        case .cleaner: "sparkles"
        }
    }
}

final class Navigator: ObservableObject {
    static let shared = Navigator()
    @Published var section: Section = .overview
}

struct RootView: View {
    @EnvironmentObject var store: MonitorStore
    @ObservedObject var nav = Navigator.shared

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(selection: $nav.section)
                .frame(width: 212)
            Rectangle().fill(Theme.hairline).frame(width: 1)
            VStack(spacing: 0) {
                HUDBar()
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Group {
                    switch nav.section {
                    case .overview: OverviewPage()
                    case .cpu: CPUPage()
                    case .memory: MemoryPage()
                    case .gpu: GPUPage()
                    case .power: PowerPage()
                    case .sensors: SensorsPage()
                    case .storage: StoragePage()
                    case .network: NetworkPage()
                    case .processes: ProcessesPage()
                    case .cleaner: CleanerPage()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .id(nav.section)
            }
        }
        .background(SpaceBackground())
        .modifier(ProcessActionChrome())
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @Binding var selection: Section
    @EnvironmentObject var store: MonitorStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Logo()
                .padding(.horizontal, 18)
                .padding(.top, 38)
                .padding(.bottom, 22)
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Section.allCases) { s in
                        SidebarItem(section: s, selected: s == selection, live: liveValue(s)) {
                            withAnimation(.easeOut(duration: 0.18)) { selection = s }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
            Spacer()
            SystemFooter()
                .padding(14)
        }
        .background(Color.black.opacity(0.25))
    }

    private func liveValue(_ s: Section) -> String? {
        switch s {
        case .cpu: Fmt.percent(store.cpu.total)
        case .memory: Fmt.percent(store.memory.usedRatio)
        case .gpu: store.gpus.first?.deviceUtilization.map { Fmt.percent($0) }
        case .power: store.soc.packageW.map { String(format: "%.1fW", $0) } ?? store.sensors.systemPowerW.map { String(format: "%.1fW", $0) }
        case .sensors: store.sensors.cpuTemperature.map { String(format: "%.0f°", $0) }
        case .network: Fmt.compact(store.network.totalRxPerSec + store.network.totalTxPerSec)
        case .processes: store.processes.isEmpty ? nil : "\(store.processes.count)"
        default: nil
        }
    }
}

private struct Logo: View {
    @State private var spin = false
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(Theme.accent.opacity(0.25), lineWidth: 1)
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                    .shadow(color: Theme.accent, radius: 6)
            }
            .frame(width: 26, height: 26)
            .onAppear { withAnimation(.linear(duration: 3).repeatForever(autoreverses: false)) { spin = true } }
            VStack(alignment: .leading, spacing: 1) {
                Text("PULSAR")
                    .font(.system(size: 15, weight: .semibold))
                    .tracking(4)
                    .foregroundStyle(Theme.ink)
                Text("SYSTEM TELEMETRY")
                    .font(Theme.mono(8))
                    .tracking(1.5)
                    .foregroundStyle(Theme.inkFaint)
            }
        }
    }
}

private struct SidebarItem: View {
    var section: Section
    var selected: Bool
    var live: String?
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(selected ? Theme.accent : Theme.inkDim)
                    .shadow(color: selected ? Theme.accent.opacity(0.8) : .clear, radius: 5)
                Text(section.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.ink : Theme.inkDim)
                Spacer(minLength: 4)
                if let live {
                    Text(live)
                        .font(Theme.mono(10))
                        .foregroundStyle(selected ? Theme.accent : Theme.inkFaint)
                        .contentTransition(.numericText())
                } else {
                    Text(section.code).font(Theme.mono(9)).foregroundStyle(Theme.inkFaint.opacity(0.6))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? AnyShapeStyle(LinearGradient(colors: [Theme.accent.opacity(0.16), Theme.accent.opacity(0.02)], startPoint: .leading, endPoint: .trailing))
                                       : AnyShapeStyle(Color.white.opacity(hover ? 0.04 : 0)))
                    if selected {
                        Capsule().fill(Theme.accent).frame(width: 3, height: 16)
                            .shadow(color: Theme.accent, radius: 5)
                            .offset(x: -1)
                    }
                }
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct SystemFooter: View {
    @EnvironmentObject var store: MonitorStore
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(store.system.chipName.isEmpty ? "—" : store.system.chipName)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink)
            Text("\(store.system.modelName) · \(store.system.modelIdentifier)")
                .font(Theme.mono(9.5)).foregroundStyle(Theme.inkFaint).lineLimit(1)
            Text("\(store.system.osVersion) (\(store.system.osBuild))")
                .font(Theme.mono(9.5)).foregroundStyle(Theme.inkFaint).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
    }
}

// MARK: - HUD bar

private struct HUDBar: View {
    @EnvironmentObject var store: MonitorStore
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 18) {
            HStack(spacing: 7) {
                Circle().fill(Theme.good).frame(width: 7, height: 7)
                    .shadow(color: Theme.good, radius: pulse ? 6 : 1)
                    .onAppear { withAnimation(.easeInOut(duration: 1.1).repeatForever()) { pulse = true } }
                Text("LIVE").font(Theme.mono(10, .semibold)).tracking(1.5).foregroundStyle(Theme.good)
            }
            hud("HOST", store.system.hostName)
            hud("UPTIME", Fmt.duration(store.system.uptime))
            hud("LOAD", String(format: "%.2f  %.2f  %.2f", store.cpu.loadAverage.one, store.cpu.loadAverage.five, store.cpu.loadAverage.fifteen))
            hud("PROC", "\(store.cpu.processCount)")
            hud("THR", "\(store.cpu.threadCount)")
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(ctx.date, format: .dateTime.hour().minute().second())
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.inkDim)
            }
        }
        .padding(.horizontal, 22)
        .frame(height: 44)
        .background(Color.black.opacity(0.18))
    }

    private func hud(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) {
            Text(k).font(Theme.mono(9, .semibold)).tracking(1.2).foregroundStyle(Theme.inkFaint)
            Text(v).font(Theme.mono(11)).foregroundStyle(Theme.inkDim).lineLimit(1)
        }
    }
}
