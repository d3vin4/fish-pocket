import SwiftUI

// WQPoCView — search and download public PoC sources on the phone.

struct WQPoCView: View {
    @State private var query = ""
    @State private var results: [WQPoCResult] = []
    @State private var loading = false
    @State private var downloading: String?
    @State private var saved: [String] = []
    @State private var note: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WQScreen(title: "PoC Finder", subtitle: "CVE → public source on this iPhone", back: { dismiss() }) {
            WQSection(title: "Search") {
                WQSearchField(text: $query, placeholder: "CVE-2025-24201")
                WQPrimaryButton(title: loading ? "Searching…" : "Find PoC", icon: "magnifyingglass", disabled: loading || query.isEmpty) {
                    Task { await search() }
                }
                if let note { Text(note).font(.caption).foregroundStyle(.red) }
            }
            if !saved.isEmpty {
                WQSection(title: "Downloaded") {
                    ForEach(saved, id: \.self) { path in
                        Text(path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            WQSection(title: "Results") {
                if results.isEmpty {
                    Text("Search a CVE ID. Results are public GitHub repositories.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(results) { result in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(result.name).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("★ \(result.stars)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(result.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        HStack(spacing: 14) {
                            Button {
                                downloading = result.id
                                Task {
                                    do {
                                        let files = try await WQPoCFinder.download(result, cve: query)
                                        saved = files + saved
                                        note = files.isEmpty ? "No source files in repository." : nil
                                    } catch {
                                        note = error.localizedDescription
                                    }
                                    downloading = nil
                                }
                            } label: {
                                Label(downloading == result.id ? "Downloading…" : "Download", systemImage: "arrow.down.circle")
                                    .font(.caption.weight(.semibold))
                            }
                            .disabled(downloading != nil)
                            if let url = URL(string: result.url) {
                                Link(destination: url) {
                                    Label("Open", systemImage: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func search() async {
        loading = true
        note = nil
        defer { loading = false }
        do { results = try await WQPoCFinder.search(query) }
        catch { note = error.localizedDescription; results = [] }
    }
}

struct WQAuditView: View {
    @State private var findings: [WQAuditFinding] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WQScreen(title: "Device Audit", subtitle: "Local defensive checks", back: { dismiss() }) {
            WQPrimaryButton(title: "Run Audit", icon: "checkmark.shield") {
                findings = WQSecurityAudit.run()
            }
            ForEach(findings) { finding in
                WQCard {
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(color(finding.severity))
                            .frame(width: 8, height: 8)
                            .padding(.top, 6)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(finding.title).font(.subheadline.weight(.semibold))
                            Text(finding.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if findings.isEmpty {
                Text("Tap Run Audit to check this app and device.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .task { findings = WQSecurityAudit.run() }
    }

    private func color(_ severity: WQAuditFinding.Severity) -> Color {
        switch severity {
        case .info: return .green
        case .low: return .blue
        case .medium: return .orange
        case .high: return .red
        }
    }
}
