import SwiftUI

@MainActor
final class CleanerModel: ObservableObject {
    static let shared = CleanerModel()

    enum Phase: Equatable { case idle, scanning, ready, cleaning, done }

    @Published var phase: Phase = .idle
    @Published var categories: [CleanCategory] = []
    @Published var selected: Set<String> = []          // CleanItem ids
    @Published var expanded: Set<String> = []          // category ids
    @Published var scanningPath = ""
    @Published var report: CleanReport?
    @Published var lastScan: Date?

    private let cleaner = CacheCleaner()

    var selectedItems: [CleanItem] { categories.flatMap(\.items).filter { selected.contains($0.id) } }
    var selectedSize: UInt64 { selectedItems.reduce(0) { $0 + $1.size } }
    var totalSize: UInt64 { categories.reduce(0) { $0 + $1.totalSize } }

    func scan() async {
        phase = .scanning
        report = nil
        let cats = await cleaner.scan { path in
            Task { @MainActor in CleanerModel.shared.scanningPath = path }
        }
        categories = cats.sorted { ($0.risk, $1.totalSize) < ($1.risk, $0.totalSize) }
        // Preselect only what is regenerated automatically.
        selected = Set(cats.filter { $0.risk == .safe }.flatMap(\.items).map(\.id))
        lastScan = Date()
        phase = .ready
    }

    func clean() async {
        let items = selectedItems
        guard !items.isEmpty else { return }
        phase = .cleaning
        let r = await cleaner.clean(items)
        report = r
        phase = .done
        // Rescan so sizes reflect what is left.
        let cats = await cleaner.scan { _ in }
        categories = cats.sorted { ($0.risk, $1.totalSize) < ($1.risk, $0.totalSize) }
        selected = []
    }

    func toggle(category c: CleanCategory) {
        let ids = Set(c.items.map(\.id))
        if ids.isSubset(of: selected) { selected.subtract(ids) } else { selected.formUnion(ids) }
    }

    func state(of c: CleanCategory) -> Bool? {
        let ids = Set(c.items.map(\.id))
        let n = ids.intersection(selected).count
        return n == 0 ? false : n == ids.count ? true : nil
    }
}

struct CleanerPage: View {
    @ObservedObject var model = CleanerModel.shared
    @State private var confirm = false
    @State private var quickMessage: String?
    @State private var quickBusy = false

    var body: some View {
        PageScaffold(title: "缓存清理", subtitle: "扫描应用缓存、浏览器缓存、日志、开发工具缓存、临时文件与废纸篓") {
            HStack(alignment: .top, spacing: 16) {
                scanHero
                quickActions.frame(width: 300)
            }
            if let r = model.report { reportCard(r) }
            ForEach(model.categories) { c in categoryCard(c) }
            if model.phase == .ready && model.categories.isEmpty {
                GlassCard("结果") { Text("没有可清理的内容").foregroundStyle(Theme.inkDim) }
            }
        }
        .confirmationDialog("清理 \(model.selectedItems.count) 项，共 \(Fmt.bytes(model.selectedSize))？",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("永久删除", role: .destructive) { Task { await model.clean() } }
        } message: {
            Text(cautionNote)
        }
    }

    private var cautionNote: String {
        let risky = model.categories.filter { c in c.risk == .caution && c.items.contains { model.selected.contains($0.id) } }
        let base = "所选文件会被直接删除，不经过废纸篓。缓存会在需要时自动重建。"
        return risky.isEmpty ? base : base + "\n注意：包含「\(risky.map(\.name).joined(separator: "、"))」，删除后无法恢复。"
    }

    // MARK: Hero

    private var scanHero: some View {
        GlassCard("一键清理", symbol: "sparkles") {
            HStack(spacing: 26) {
                RadarView(active: model.phase == .scanning || model.phase == .cleaning)
                    .frame(width: 170, height: 170)
                VStack(alignment: .leading, spacing: 12) {
                    switch model.phase {
                    case .idle:
                        Text("尚未扫描").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.ink)
                        Text("扫描只读取大小，不会删除任何文件。").font(.system(size: 12)).foregroundStyle(Theme.inkDim)
                    case .scanning:
                        Text("正在扫描…").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.ink)
                        Text(model.scanningPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(Theme.mono(10.5)).foregroundStyle(Theme.inkFaint).lineLimit(1).truncationMode(.middle)
                    case .cleaning:
                        Text("正在清理…").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.ink)
                    case .ready, .done:
                        MetricLabel(text: "可清理")
                        BigNumber(value: Fmt.split(Fmt.bytes(model.totalSize)).0, unit: Fmt.split(Fmt.bytes(model.totalSize)).1, size: 40)
                        Text("已选 \(Fmt.bytes(model.selectedSize)) · \(model.selectedItems.count) 项")
                            .font(Theme.mono(11)).foregroundStyle(Theme.inkDim)
                    }
                    HStack(spacing: 10) {
                        Button {
                            Task { await model.scan() }
                        } label: {
                            Label(model.phase == .idle ? "开始扫描" : "重新扫描", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .buttonStyle(NeonButtonStyle(prominent: model.phase == .idle))
                        .disabled(model.phase == .scanning || model.phase == .cleaning)

                        Button {
                            confirm = true
                        } label: {
                            Label("清理所选", systemImage: "trash")
                        }
                        .buttonStyle(NeonButtonStyle(color: Theme.accent, prominent: true))
                        .disabled(model.selectedItems.isEmpty || model.phase == .scanning || model.phase == .cleaning)
                        .opacity(model.selectedItems.isEmpty ? 0.4 : 1)
                    }
                    .padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var quickActions: some View {
        GlassCard("快速操作", symbol: "bolt.circle") {
            VStack(alignment: .leading, spacing: 10) {
                quickButton("释放非活跃内存", "wind", "运行 purge，需要管理员密码") {
                    try await ProcessManager.shared.purgeMemory()
                    return "内存已释放"
                }
                quickButton("刷新 DNS 缓存", "network.badge.shield.half.filled", "dscacheutil + mDNSResponder，需要管理员密码") {
                    try await ProcessManager.shared.flushDNSCache()
                    return "DNS 缓存已刷新"
                }
                if let quickMessage {
                    Text(quickMessage).font(.system(size: 11)).foregroundStyle(Theme.inkDim)
                }
            }
        }
    }

    private func quickButton(_ title: String, _ symbol: String, _ help: String, _ work: @escaping () async throws -> String) -> some View {
        Button {
            quickBusy = true
            Task {
                do { quickMessage = try await work() } catch { quickMessage = error.localizedDescription }
                quickBusy = false
            }
        } label: {
            HStack {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.inkFaint)
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.ink)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(quickBusy)
        .help(help)
    }

    // MARK: Report

    private func reportCard(_ r: CleanReport) -> some View {
        GlassCard("清理完成", symbol: "checkmark.seal") {
            HStack(spacing: 12) {
                StatTile(label: "已释放", value: Fmt.split(Fmt.bytes(r.freedBytes)).0, unit: Fmt.split(Fmt.bytes(r.freedBytes)).1)
                StatTile(label: "已删除", value: "\(r.removedCount)", unit: "项")
                StatTile(label: "未能删除", value: "\(r.failures.count)", unit: "项")
            }
            if !r.failures.isEmpty {
                DisclosureGroup("查看未能删除的项目") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(r.failures.prefix(50)) { f in
                            HStack(alignment: .top) {
                                Text(f.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .font(Theme.mono(10)).foregroundStyle(Theme.inkDim).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(f.reason).font(.system(size: 10.5)).foregroundStyle(Theme.warning)
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkDim)
            }
        }
    }

    // MARK: Categories

    private func categoryCard(_ c: CleanCategory) -> some View {
        let state = model.state(of: c)
        let isOpen = model.expanded.contains(c.id)
        let selectedSize = c.items.filter { model.selected.contains($0.id) }.reduce(0) { $0 + $1.size }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                CheckBox(state: state) { model.toggle(category: c) }
                Image(systemName: c.symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.accent.opacity(0.1)))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(c.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                        riskTag(c.risk)
                        if c.accessDenied {
                            Tag(text: "部分位置需完全磁盘访问权限", color: Theme.warning)
                        }
                    }
                    Text(c.detail).font(.system(size: 11.5)).foregroundStyle(Theme.inkFaint).lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Fmt.bytes(c.totalSize)).font(Theme.mono(15)).foregroundStyle(Theme.ink)
                    Text(selectedSize > 0 ? "已选 \(Fmt.bytes(selectedSize))" : "\(c.items.count) 项")
                        .font(Theme.mono(10)).foregroundStyle(Theme.inkFaint)
                }
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        if isOpen { model.expanded.remove(c.id) } else { model.expanded.insert(c.id) }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                        .foregroundStyle(Theme.inkDim)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if isOpen {
                VStack(spacing: 1) {
                    ForEach(c.items.prefix(200)) { item in
                        HStack(spacing: 10) {
                            CheckBox(state: model.selected.contains(item.id)) {
                                if model.selected.contains(item.id) { model.selected.remove(item.id) } else { model.selected.insert(item.id) }
                            }
                            .scaleEffect(0.85)
                            Text(item.name).font(.system(size: 12)).foregroundStyle(Theme.inkDim).lineLimit(1)
                            Text(item.url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(Theme.mono(9.5)).foregroundStyle(Theme.inkFaint).lineLimit(1).truncationMode(.head)
                            Spacer()
                            if let d = item.modified {
                                Text(d, format: .dateTime.year().month().day()).font(Theme.mono(9.5)).foregroundStyle(Theme.inkFaint)
                            }
                            Text(Fmt.bytes(item.size)).font(Theme.mono(11)).foregroundStyle(Theme.ink).frame(width: 80, alignment: .trailing)
                        }
                        .padding(.vertical, 4).padding(.horizontal, 6)
                        .contextMenu {
                            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                        }
                    }
                    if c.items.count > 200 {
                        Text("另有 \(c.items.count - 200) 项未列出").font(.system(size: 11)).foregroundStyle(Theme.inkFaint).padding(6)
                    }
                }
                .padding(.top, 12)
                .padding(.leading, 34)
                .transition(.opacity)
            }
        }
        .padding(16)
        .background(CardSurface())
    }

    private func riskTag(_ r: CleanRisk) -> some View {
        switch r {
        case .safe: Tag(text: "安全", color: Theme.good)
        case .moderate: Tag(text: "需重建", color: Theme.s1)
        case .caution: Tag(text: "谨慎", color: Theme.warning)
        }
    }
}

struct CheckBox: View {
    var state: Bool?             // nil = mixed
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(state == false ? Color.clear : Theme.accent)
                    .frame(width: 18, height: 18)
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(state == false ? Theme.inkFaint : Theme.accent, lineWidth: 1.2)
                    .frame(width: 18, height: 18)
                if state == true {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Theme.void)
                } else if state == nil {
                    Rectangle().fill(Theme.void).frame(width: 8, height: 2)
                }
            }
            .shadow(color: state == false ? .clear : Theme.accent.opacity(0.5), radius: 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Rotating radar sweep used while scanning or cleaning.
struct RadarView: View {
    var active: Bool
    @State private var angle = 0.0

    var body: some View {
        ZStack {
            ForEach(1..<4) { i in
                Circle().stroke(Theme.accent.opacity(0.12), lineWidth: 1)
                    .scaleEffect(CGFloat(i) / 3)
            }
            Path { p in p.move(to: .init(x: 85, y: 0)); p.addLine(to: .init(x: 85, y: 170)) }
                .stroke(Theme.accent.opacity(0.08))
            Path { p in p.move(to: .init(x: 0, y: 85)); p.addLine(to: .init(x: 170, y: 85)) }
                .stroke(Theme.accent.opacity(0.08))
            Circle()
                .fill(AngularGradient(colors: [Theme.accent.opacity(0), Theme.accent.opacity(active ? 0.45 : 0.15)],
                                      center: .center, startAngle: .degrees(0), endAngle: .degrees(90)))
                .mask(Circle())
                .rotationEffect(.degrees(angle))
            Circle().fill(Theme.accent).frame(width: 8, height: 8).shadow(color: Theme.accent, radius: 8)
            Image(systemName: "sparkles")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(Theme.accent.opacity(0.8))
                .offset(y: 34)
                .opacity(active ? 0 : 1)
        }
        // Sweep only while working; an idle infinite animation keeps the window redrawing.
        .onChange(of: active, initial: true) { _, on in
            if on {
                withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) { angle = 360 }
            } else {
                withAnimation(.easeOut(duration: 0.3)) { angle = 0 }
            }
        }
    }
}
