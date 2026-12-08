import SwiftUI

/// 设备监测：CPU / 内存 / 存储 / App 容器占用。
/// 与 3105 的文件管理能力共用内核状态；所有读取失败都静默降级为 "--"。
struct DeviceMonitorView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.appLanguage) private var language
    @StateObject private var monitor = MonitorService()
    @Environment(\.scenePhase) private var scenePhase

    private var isChinese: Bool { language == .simplifiedChinese }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                statusBanner
                cpuCard
                memoryCard
                storageCard
                containerCard
            }
            .padding(AppTheme.pageInset)
        }
        .background(AppTheme.pageBackground.ignoresSafeArea())
        .onAppear { monitor.start(); monitor.refreshStorage() }
        .onDisappear { monitor.stop() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { monitor.start() } else { monitor.stop() }
        }
    }

    // MARK: - 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(isChinese ? "设备监测" : "Device Monitor")
                .font(.largeTitle.bold())
            Text(isChinese ? "实时资源占用与 App 容器统计" : "Live resource usage and app container sizes")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var statusBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: appState.exploitStatus.isSuccess ? "checkmark.shield.fill" : "shield.slash")
                .foregroundStyle(appState.exploitStatus.isSuccess ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(appState.exploitStatus.isSuccess
                     ? (isChinese ? "内核访问已激活 · 可读取 App 容器" : "Kernel access active · app containers readable")
                     : (isChinese ? "内核访问未激活 · 容器统计可能受限" : "Kernel access inactive · container scan may be limited"))
                    .font(.subheadline.weight(.semibold))
                Text(appState.exploitStatus.displayText(language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(AppTheme.consoleBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.contentCardCornerRadius, style: .continuous))
        .overlay(AppCardBorder())
    }

    // MARK: - CPU

    private var cpuCard: some View {
        monitorCard(title: isChinese ? "处理器" : "CPU", icon: "cpu", tint: .purple) {
            HStack(alignment: .firstTextBaseline) {
                Text(percent(monitor.cpuUsage, digits: 1))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Spacer()
                Text(isChinese ? "近 90 秒" : "last 90s")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Sparkline(values: monitor.cpuHistory, color: .purple)
                .frame(height: 60)
            if !monitor.cpuPerCore.isEmpty {
                Divider().padding(.vertical, 2)
                Text(isChinese ? "每核心占用" : "Per-core usage")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(monitor.cpuPerCore.indices, id: \.self) { i in
                    HStack {
                        Text("\(isChinese ? "核心" : "Core") \(i + 1)")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(width: 58, alignment: .leading)
                        ProgressView(value: monitor.cpuPerCore[i])
                            .tint(monitor.cpuPerCore[i] > 0.85 ? .red : .purple)
                        Text(percent(monitor.cpuPerCore[i]))
                            .font(.caption).monospacedDigit()
                            .frame(width: 42, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: - 内存

    private var memoryCard: some View {
        monitorCard(title: isChinese ? "内存" : "Memory", icon: "memorychip", tint: .blue) {
            HStack(alignment: .firstTextBaseline) {
                Text(bytes(monitor.memUsed))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Spacer()
                Text("\(isChinese ? "共" : "of") \(bytes(monitor.memTotal))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Sparkline(values: monitor.memHistory, color: .blue)
                .frame(height: 60)
            Divider().padding(.vertical, 2)
            memRow(isChinese ? "活跃" : "Active", monitor.memActive, .blue)
            memRow(isChinese ? "压缩" : "Compressed", monitor.memCompressed, .teal)
            memRow(isChinese ? "有线" : "Wired", monitor.memWired, .indigo)
            memRow(isChinese ? "缓存（文件+非活跃）" : "Cached (file+inactive)", monitor.memCached, .orange)
            memRow(isChinese ? "空闲" : "Free", monitor.memFree, .green)
        }
    }

    // MARK: - 存储

    private var storageCard: some View {
        monitorCard(title: isChinese ? "存储" : "Storage", icon: "internaldrive", tint: .indigo) {
            HStack(alignment: .firstTextBaseline) {
                Text(bytes(Int64(monitor.storageUsed)))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Spacer()
                Text("\(isChinese ? "共" : "of") \(bytes(monitor.storageTotal))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ProgressView(value: monitor.storageRatio).tint(.indigo)
            Text("\(isChinese ? "可用" : "Available") \(bytes(monitor.storageFree))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - App 容器

    private var containerCard: some View {
        monitorCard(title: isChinese ? "App 容器占用" : "App Containers", icon: "folder.badge.gearshape", tint: AppTheme.accent) {
            HStack {
                Button {
                    monitor.scanContainers()
                } label: {
                    Label(monitor.scanningContainers
                          ? (isChinese ? "扫描中…" : "Scanning…")
                          : (isChinese ? "扫描容器" : "Scan containers"),
                          systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(monitor.scanningContainers)
                Spacer()
                if !monitor.appContainers.isEmpty {
                    Text("\(monitor.appContainers.count) \(isChinese ? "个" : "apps")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if monitor.appContainers.isEmpty {
                Text(isChinese
                     ? "点「扫描容器」统计每个 App 数据目录的真实占用。需要内核访问已激活；未激活时系统沙盒会挡住读取。"
                     : "Tap Scan to measure each app's data directory. Requires active kernel access; otherwise the sandbox blocks reads.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(monitor.appContainers.prefix(30)) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).font(.subheadline).lineLimit(1)
                            if !item.bundleID.isEmpty, item.bundleID != item.name {
                                Text(item.bundleID).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text(bytes(item.bytes)).font(.caption).monospacedDigit()
                    }
                    .padding(.vertical, 2)
                }
                if monitor.appContainers.count > 30 {
                    Text(isChinese ? "仅显示前 30 项" : "Showing top 30")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 通用组件

    private func monitorCard<Content: View>(title: String, icon: String, tint: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AppRowIcon(systemName: icon, tint: tint)
                Text(title).font(.headline)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppTheme.contentCardPadding)
        .background(AppTheme.consoleBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.contentCardCornerRadius, style: .continuous))
        .overlay(AppCardBorder())
    }

    private func memRow(_ label: String, _ value: UInt64, _ tint: Color) -> some View {
        HStack {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(bytes(value)).font(.caption).monospacedDigit()
        }
    }

    private func percent(_ v: Double, digits: Int = 0) -> String {
        String(format: "%.\(digits)f%%", v * 100)
    }

    private func bytes(_ v: UInt64) -> String { bytes(Int64(v)) }
    private func bytes(_ v: Int64) -> String {
        let x = Double(v)
        if x >= 1_000_000_000_000 { return String(format: "%.2f TB", x / 1_000_000_000_000) }
        if x >= 1_000_000_000 { return String(format: "%.2f GB", x / 1_000_000_000) }
        if x >= 1_000_000 { return String(format: "%.1f MB", x / 1_000_000) }
        if x >= 1_000 { return String(format: "%.1f KB", x / 1_000) }
        return "\(v) B"
    }
}

/// 轻量折线图
private struct Sparkline: View {
    let values: [Double]
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            var pts: [CGPoint] = []
            for (i, v) in values.enumerated() {
                let x = size.width * CGFloat(i) / CGFloat(values.count - 1)
                let y = size.height * CGFloat(1 - min(max(v, 0), 1))
                pts.append(CGPoint(x: x, y: y))
            }
            var line = Path(); line.addLines(pts)
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.28), color.opacity(0.02)]), startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}
