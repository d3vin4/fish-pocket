import SwiftUI

// WQActivityView — the visible timeline of what the AI actually did.
// It is fed by WQActivityCenter events emitted by the tool registry.

struct WQActivityTimeline: View {
    let activities: [WQActivity]
    @State private var expanded = false

    private var running: Bool { activities.contains { $0.status == .running } }
    private var failed: Int { activities.filter { $0.status == .failed }.count }
    private var tools: Int { activities.filter { $0.kind == .tool }.count }
    private var totalDuration: TimeInterval {
        activities.compactMap(\.duration).reduce(0, +)
    }

    var body: some View {
        if !activities.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.spring(duration: 0.3)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        if running {
                            ProgressView().controlSize(.small)
                        } else if failed > 0 {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        } else {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        Text(summary)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                if expanded {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(activities) { activity in
                            WQActivityRow(activity: activity)
                        }
                    }
                    .padding(.leading, 4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(WQTheme.card, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var summary: String {
        var parts: [String] = []
        if running { parts.append(activities.last(where: { $0.status == .running })?.title ?? "Working") }
        else { parts.append("Completed") }
        if tools > 0 { parts.append("\(tools) tool\(tools == 1 ? "" : "s")") }
        if failed > 0 { parts.append("\(failed) failed") }
        if totalDuration > 0 { parts.append(String(format: "%.1fs", totalDuration)) }
        return parts.joined(separator: " · ")
    }
}

struct WQActivityRow: View {
    let activity: WQActivity

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                switch activity.status {
                case .running:
                    ProgressView().controlSize(.mini)
                case .completed:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed:
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .font(.caption)
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(activity.title)
                        .font(.caption.weight(.semibold))
                    if let duration = activity.duration {
                        Text(String(format: "%.2fs", duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                if !activity.detail.isEmpty {
                    Text(activity.detail)
                        .font(.caption2.monospaced())
                        .foregroundStyle(activity.status == .failed ? .red : .secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
