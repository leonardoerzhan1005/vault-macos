import SwiftUI
import VaultAudit

/// "Load" in a session window: CPU, load average, memory, disks and the busiest
/// processes, refreshed every 5 seconds while the view is open.
struct LoadView: View {
    let model: SessionModel
    private var load: ServerLoadModel { model.load }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let stats = load.stats {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 12) {
                            GaugeCard(title: "CPU", value: stats.cpu ?? 0, status: stats.cpuStatus,
                                      detail: stats.ioWait.map { "I/O wait \(Self.percent($0))" } ?? "",
                                      history: load.cpuHistory)
                            GaugeCard(title: "Load", value: min(1, stats.loadPerCore / 2), status: stats.loadStatus,
                                      text: String(format: "%.2f", stats.load1),
                                      detail: String(format: "%.2f · %.2f · %d cores", stats.load5, stats.load15, stats.cores),
                                      history: [])
                            GaugeCard(title: "Memory", value: stats.memoryUsedFraction, status: stats.memoryStatus,
                                      detail: "\(Self.size(stats.memoryTotalKB - stats.memoryAvailableKB)) of \(Self.size(stats.memoryTotalKB))",
                                      history: load.memoryHistory)
                            GaugeCard(title: "Swap", value: stats.swapUsedFraction, status: stats.swapStatus,
                                      text: stats.swapTotalKB == 0 ? "off" : nil,
                                      detail: stats.swapTotalKB == 0 ? "no swap" : "\(Self.size(stats.swapTotalKB - stats.swapFreeKB)) of \(Self.size(stats.swapTotalKB))",
                                      history: [])
                        }
                        disks(stats)
                        processes(stats)
                        Text(explanation(stats))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                }
            } else if let error = load.error {
                ContentUnavailableView("Can’t read the load", systemImage: "exclamationmark.triangle", description: Text(error))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.state != .connected {
                ContentUnavailableView("Not connected", systemImage: "bolt.horizontal.circle",
                                       description: Text("The load appears once the connection is up."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Reading the load…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: model.state) { model.resumeLoadIfNeeded() }
        .onAppear { model.resumeLoadIfNeeded() }
    }

    private var header: some View {
        ClassicBar(height: 30) {
            Image(systemName: "gauge.with.dots.needle.33percent")
            Text("Server Load").font(.system(size: 12, weight: .semibold))
            if let uptime = load.stats?.uptimeSeconds {
                Text("up \(Self.duration(uptime))").foregroundStyle(.secondary)
            }
            Spacer()
            if let stats = load.stats {
                StatusDot(status: stats.overallStatus)
                Text("updated \(stats.date.formatted(date: .omitted, time: .standard)) · every 5 s")
                    .foregroundStyle(.secondary)
            }
            BackgroundChecksButton(model: model)
        }
    }

    private func disks(_ stats: ServerStats) -> some View {
        GroupBox("Disks") {
            VStack(spacing: 8) {
                if stats.disks.isEmpty { Text("No disks visible.").foregroundStyle(.secondary) }
                ForEach(stats.disks) { disk in
                    HStack(spacing: 10) {
                        StatusDot(status: ServerStats.diskStatus(disk))
                        Text(disk.mount).frame(width: 140, alignment: .leading).lineLimit(1).truncationMode(.middle)
                        Bar(value: disk.fraction, status: ServerStats.diskStatus(disk))
                        Text("\(Self.percent(disk.fraction)) · \(Self.size(disk.usedKB)) of \(Self.size(disk.totalKB))")
                            .monospacedDigit()
                            .frame(width: 170, alignment: .trailing)
                            .foregroundStyle(.secondary)
                    }
                    .help(disk.device)
                }
            }
            .padding(6)
        }
    }

    private func processes(_ stats: ServerStats) -> some View {
        GroupBox("Busiest processes") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("Process"); Text("User"); Text("CPU"); Text("Memory"); Text("PID")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                ForEach(stats.processes) { process in
                    GridRow {
                        Text(process.command).lineLimit(1)
                        Text(process.user).foregroundStyle(.secondary)
                        Text(String(format: "%.1f%%", process.cpu)).monospacedDigit()
                        Text(String(format: "%.1f%%", process.memory)).monospacedDigit()
                        Text("\(process.pid)").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private func explanation(_ stats: ServerStats) -> String {
        var lines = ["Load is the number of processes wanting a CPU; above \(stats.cores) (the cores) they queue and sites get slow."]
        if stats.memoryStatus != .ok { lines.append("Memory is nearly full: the server starts swapping or killing processes.") }
        if let disk = stats.fullestDisk, ServerStats.diskStatus(disk) != .ok {
            lines.append("\(disk.mount) is \(Self.percent(disk.fraction)) full: databases and uploads fail at 100%. Clean logs, backups or old Docker images (docker system df).")
        }
        return lines.joined(separator: " ")
    }

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    static func size(_ kb: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: kb * 1024, countStyle: .memory)
    }

    static func duration(_ seconds: Double) -> String {
        let days = Int(seconds) / 86_400
        let hours = Int(seconds) % 86_400 / 3600
        return days > 0 ? "\(days) d \(hours) h" : "\(hours) h \(Int(seconds) % 3600 / 60) min"
    }
}

private struct GaugeCard: View {
    let title: String
    let value: Double
    let status: AuditStatus
    var text: String?
    let detail: String
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                StatusDot(status: status)
            }
            Text(text ?? LoadView.percent(value))
                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(status == .ok ? Color.primary : StatusDot.color(status))
            if history.count > 1 {
                Sparkline(values: history, color: StatusDot.color(status))
                    .frame(height: 26)
            } else {
                Bar(value: value, status: status).frame(height: 26, alignment: .center)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.1)))
    }
}

private struct Bar: View {
    let value: Double
    let status: AuditStatus

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Capsule().fill(StatusDot.color(status))
                    .frame(width: max(4, geometry.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 8)
    }
}

/// 0…1 values as a filled line, oldest on the left.
private struct Sparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let step = geometry.size.width / CGFloat(max(1, ServerLoadModel.historyLength - 1))
            let offset = geometry.size.width - step * CGFloat(values.count - 1)
            let points = values.enumerated().map { index, value in
                CGPoint(x: offset + CGFloat(index) * step, y: geometry.size.height * (1 - CGFloat(min(1, max(0, value)))))
            }
            ZStack {
                Path { path in
                    guard let first = points.first, let last = points.last else { return }
                    path.move(to: CGPoint(x: first.x, y: geometry.size.height))
                    points.forEach { path.addLine(to: $0) }
                    path.addLine(to: CGPoint(x: last.x, y: geometry.size.height))
                    path.closeSubpath()
                }
                .fill(color.opacity(0.18))
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    points.dropFirst().forEach { path.addLine(to: $0) }
                }
                .stroke(color, lineWidth: 1.5)
            }
        }
    }
}
