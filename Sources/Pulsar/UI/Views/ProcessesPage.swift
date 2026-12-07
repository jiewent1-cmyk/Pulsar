import SwiftUI
import AppKit

// MARK: - Icons

@MainActor
enum ProcessIcons {
    private static var cache: [String: NSImage] = [:]
    private static let generic = NSWorkspace.shared.icon(for: .unixExecutable)

    static func icon(for p: ProcessSample) -> NSImage {
        let key = p.path ?? p.name
        if let hit = cache[key] { return hit }
        var img = generic
        if let app = NSRunningApplication(processIdentifier: p.pid), let i = app.icon {
            img = i
        } else if let path = p.path, let r = path.range(of: ".app/") {
            img = NSWorkspace.shared.icon(forFile: String(path[..<r.lowerBound]) + ".app")
        }
        img.size = NSSize(width: 16, height: 16)
        cache[key] = img
        return img
    }
}

// MARK: - Action runner (shared by table, context menu, overview cards)

@MainActor
final class ProcessActionRunner: ObservableObject {
    static let shared = ProcessActionRunner()

    struct AdminRequest: Identifiable {
        let id = UUID()
        var action: ProcessAction
        var pid: Int32
        var name: String
        var message: String
    }

    @Published var adminRequest: AdminRequest?
    @Published var errorMessage: String?
    @Published var toast: String?
    @Published var forceKillTarget: ProcessSample?

    func run(_ action: ProcessAction, on p: ProcessSample) {
        do {
            try ProcessManager.shared.perform(action, on: p.pid)
            show("\(Self.describe(action)) · \(p.name)")
            MonitorStore.shared.refreshProcessesSoon()
        } catch let e as ProcessActionError where e.needsPrivileges {
            adminRequest = AdminRequest(action: action, pid: p.pid, name: p.name, message: e.message)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func runAsAdmin(_ r: AdminRequest) {
        Task {
            do {
                try await ProcessManager.shared.performWithAdmin(r.action, on: r.pid)
                show("\(Self.describe(r.action)) · \(r.name)")
                MonitorStore.shared.refreshProcessesSoon()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func show(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toast == text { withAnimation { toast = nil } }
        }
    }

    static func describe(_ a: ProcessAction) -> String {
        switch a {
        case .terminate: "已结束"
        case .forceKill: "已强制结束"
        case .suspend: "已暂停"
        case .resume: "已恢复"
        case .background(let on): on ? "已限制到能效核" : "已解除限制"
        case .setNice(let n): "优先级已设为 \(n)"
        }
    }
}

/// Context-menu items for one process.
struct ProcessMenu: View {
    var p: ProcessSample
    @ObservedObject private var runner = ProcessActionRunner.shared

    var body: some View {
        Button("结束进程") { runner.run(.terminate, on: p) }
        Button("强制结束…") { runner.forceKillTarget = p }
        Divider()
        if p.isSuspended {
            Button("恢复运行") { runner.run(.resume, on: p) }
        } else {
            Button("暂停（冻结）") { runner.run(.suspend, on: p) }
        }
        if p.isBackgrounded {
            Button("解除能效核限制") { runner.run(.background(false), on: p) }
        } else {
            Button("限制到能效核（降低功耗）") { runner.run(.background(true), on: p) }
        }
        Menu("调度优先级 (nice)") {
            ForEach([-10, -5, 0, 5, 10, 15, 20], id: \.self) { n in
                Button("\(n)\(n == Int(p.nice) ? "  ✓" : "")\(n < 0 ? "  需管理员" : "")") { runner.run(.setNice(Int32(n)), on: p) }
            }
        }
        Divider()
        if let path = p.path {
            Button("在访达中显示") { NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "") }
            Button("拷贝路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
        Button("拷贝 PID \(p.pid)") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("\(p.pid)", forType: .string)
        }
    }
}

/// Alerts and toast for process actions; attached once, at the root view.
struct ProcessActionChrome: ViewModifier {
    @ObservedObject var runner = ProcessActionRunner.shared

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let t = runner.toast {
                    Text(t)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(Theme.panelHi))
                        .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.4)))
                        .shadow(color: Theme.accent.opacity(0.3), radius: 10)
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .alert(item: $runner.adminRequest) { r in
                Alert(title: Text("需要管理员权限"),
                      message: Text("\(r.name) (PID \(r.pid))：\(r.message)\n是否以管理员身份执行？"),
                      primaryButton: .default(Text("输入密码执行")) { runner.runAsAdmin(r) },
                      secondaryButton: .cancel(Text("取消")))
            }
            .alert("操作失败", isPresented: Binding(get: { runner.errorMessage != nil }, set: { if !$0 { runner.errorMessage = nil } })) {
                Button("好") { runner.errorMessage = nil }
            } message: {
                Text(runner.errorMessage ?? "")
            }
            .confirmationDialog("强制结束 \(runner.forceKillTarget?.name ?? "")？",
                                isPresented: Binding(get: { runner.forceKillTarget != nil }, set: { if !$0 { runner.forceKillTarget = nil } }),
                                titleVisibility: .visible) {
                Button("强制结束", role: .destructive) {
                    if let p = runner.forceKillTarget { runner.run(.forceKill, on: p) }
                    runner.forceKillTarget = nil
                }
            } message: {
                Text("进程会立即被终止，未保存的数据将丢失。")
            }
    }
}

// MARK: - Page

enum ProcessSort: String, CaseIterable, Identifiable {
    case cpu, memory, disk, threads, name, pid
    var id: String { rawValue }
}

struct ProcessesPage: View {
    @EnvironmentObject var store: MonitorStore
    @State private var query = ""
    @State private var onlyMine = false
    @State private var sortOrder = [KeyPathComparator(\ProcessSample.cpu, order: .reverse)]
    @State private var selection: Set<Int32> = []

    private var rows: [ProcessSample] {
        let me = getuid()
        var list = store.processes
        if onlyMine { list = list.filter { $0.uid == me } }
        if !query.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(query) || "\($0.pid)" == query || $0.user.localizedCaseInsensitiveContains(query) }
        }
        return list.sorted(using: sortOrder)
    }

    private var selected: ProcessSample? {
        guard selection.count == 1, let pid = selection.first else { return nil }
        return store.processes.first { $0.pid == pid }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            summary
            table
        }
        .padding(22)
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("进程管理").font(.system(size: 26, weight: .thin)).tracking(2).foregroundStyle(Theme.ink)
                Text("结束 · 暂停 · 限制到能效核 · 调整调度优先级").font(Theme.mono(11)).foregroundStyle(Theme.inkFaint)
            }
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkFaint)
                TextField("搜索名称 / PID / 用户", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 200)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
            Toggle("仅我的进程", isOn: $onlyMine)
                .toggleStyle(.switch).controlSize(.small)
                .font(.system(size: 12)).foregroundStyle(Theme.inkDim)
        }
    }

    private var summary: some View {
        let list = store.processes
        let suspended = list.filter(\.isSuspended).count
        let throttled = list.filter(\.isBackgrounded).count
        return HStack(spacing: 12) {
            StatTile(label: "进程", value: "\(list.count)")
            StatTile(label: "线程", value: "\(list.reduce(0) { $0 + $1.threads })")
            StatTile(label: "CPU 合计", value: Fmt.number(list.reduce(0) { $0 + $1.cpu } * 100, decimals: 0), unit: "%",
                     caption: "\(store.system.logicalCores) 核满载 = \(store.system.logicalCores * 100)%")
            StatTile(label: "已暂停", value: "\(suspended)")
            StatTile(label: "能效核限制", value: "\(throttled)")
            if let p = selected {
                actionBar(p)
            }
        }
    }

    private func actionBar(_ p: ProcessSample) -> some View {
        let runner = ProcessActionRunner.shared
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(nsImage: ProcessIcons.icon(for: p))
                Text(p.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text("\(p.pid)").font(Theme.mono(10)).foregroundStyle(Theme.inkFaint)
            }
            HStack(spacing: 6) {
                Button("结束") { runner.run(.terminate, on: p) }.buttonStyle(NeonButtonStyle(color: Theme.critical, prominent: false))
                Button(p.isSuspended ? "恢复" : "暂停") { runner.run(p.isSuspended ? .resume : .suspend, on: p) }
                    .buttonStyle(NeonButtonStyle(color: Theme.warning, prominent: false))
                Button(p.isBackgrounded ? "解除限制" : "能效核") { runner.run(.background(!p.isBackgrounded), on: p) }
                    .buttonStyle(NeonButtonStyle(color: Theme.s4, prominent: false))
                    .help("PRIO_DARWIN_BG：把进程限制在能效核并降低 I/O 优先级")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.accent.opacity(0.25)))
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("进程", value: \.name) { p in
                HStack(spacing: 7) {
                    Image(nsImage: ProcessIcons.icon(for: p))
                    Text(p.name).lineLimit(1).foregroundStyle(p.isSuspended ? Theme.inkFaint : Theme.ink)
                    if p.isSuspended { Tag(text: "暂停", color: Theme.warning) }
                    if p.isBackgrounded { Tag(text: "E-CORE", color: Theme.s4) }
                }
            }
            .width(min: 200, ideal: 260)
            TableColumn("PID", value: \.pid) { p in Text("\(p.pid)").font(Theme.mono(11)).foregroundStyle(Theme.inkDim) }
                .width(60)
            TableColumn("用户", value: \.user) { p in Text(p.user).font(.system(size: 11)).foregroundStyle(Theme.inkDim) }
                .width(min: 60, ideal: 80)
            TableColumn("CPU %", value: \.cpu) { p in
                HStack(spacing: 6) {
                    Text(String(format: "%.1f", p.cpu * 100)).font(Theme.mono(11)).foregroundStyle(Theme.ink)
                        .frame(width: 44, alignment: .trailing)
                    BarMeter(value: p.cpu / max(1, Double(store.system.logicalCores)) * 4, color: Theme.load(p.cpu), height: 3)
                }
            }
            .width(min: 90, ideal: 120)
            TableColumn("内存", value: \.memory) { p in Text(Fmt.bytes(p.memory)).font(Theme.mono(11)).foregroundStyle(Theme.ink) }
                .width(min: 70, ideal: 84)
            TableColumn("线程", value: \.threads) { p in Text("\(p.threads)").font(Theme.mono(11)).foregroundStyle(Theme.inkDim) }
                .width(48)
            TableColumn("磁盘读", value: \.diskReadPerSec) { p in Text(p.diskReadPerSec > 0 ? Fmt.rate(p.diskReadPerSec) : "—").font(Theme.mono(11)).foregroundStyle(Theme.inkDim) }
                .width(min: 70, ideal: 84)
            TableColumn("磁盘写", value: \.diskWritePerSec) { p in Text(p.diskWritePerSec > 0 ? Fmt.rate(p.diskWritePerSec) : "—").font(Theme.mono(11)).foregroundStyle(Theme.inkDim) }
                .width(min: 70, ideal: 84)
            TableColumn("Nice", value: \.nice) { p in Text("\(p.nice)").font(Theme.mono(11)).foregroundStyle(p.nice != 0 ? Theme.warning : Theme.inkFaint) }
                .width(40)
        }
        .contextMenu(forSelectionType: Int32.self) { ids in
            if ids.count == 1, let pid = ids.first, let p = store.processes.first(where: { $0.pid == pid }) {
                ProcessMenu(p: p)
            }
        }
        .scrollContentBackground(.hidden)
        .background(CardSurface())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Compact top list (overview, CPU and memory pages)

struct TopProcessesCard: View {
    @EnvironmentObject var store: MonitorStore
    var title: String
    var sort: ProcessSort
    var count = 6

    private var top: [ProcessSample] {
        switch sort {
        case .memory: Array(store.processes.sorted { $0.memory > $1.memory }.prefix(count))
        case .disk: Array(store.processes.sorted { $0.diskReadPerSec + $0.diskWritePerSec > $1.diskReadPerSec + $1.diskWritePerSec }.prefix(count))
        default: Array(store.processes.sorted { $0.cpu > $1.cpu }.prefix(count))
        }
    }

    var body: some View {
        GlassCard(title, symbol: "list.number") {
            Button("全部") { Navigator.shared.section = .processes }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.accent)
        } content: {
            VStack(spacing: 2) {
                ForEach(top) { p in
                    HStack(spacing: 8) {
                        Image(nsImage: ProcessIcons.icon(for: p))
                        Text(p.name).font(.system(size: 12)).foregroundStyle(Theme.ink).lineLimit(1)
                        if p.isBackgrounded { Tag(text: "E", color: Theme.s4) }
                        Spacer()
                        Text(value(p)).font(Theme.mono(11.5)).foregroundStyle(Theme.ink)
                    }
                    .padding(.vertical, 5).padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.0001)))
                    .contextMenu { ProcessMenu(p: p) }
                }
                if top.isEmpty {
                    Text("采集中…").font(.system(size: 12)).foregroundStyle(Theme.inkFaint)
                }
            }
        }
    }

    private func value(_ p: ProcessSample) -> String {
        switch sort {
        case .memory: Fmt.bytes(p.memory)
        case .disk: Fmt.rate(p.diskReadPerSec + p.diskWritePerSec)
        default: String(format: "%.1f%%", p.cpu * 100)
        }
    }
}
