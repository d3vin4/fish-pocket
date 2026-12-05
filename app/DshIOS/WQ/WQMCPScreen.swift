import SwiftUI

// WQMCPScreen — custom MCP server management. Real connect/test, per-server
// tools, enable/disable, no Form/List/system navigation.

struct WQMCPScreen: View {
    @State private var client = WQMCPClient.shared
    @State private var editing: WQMCPServerConfig?
    @State private var expanded: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WQScreen(title: "MCP Servers", back: { dismiss() }) {
            WQSection(title: "Servers") {
                ForEach(client.configs) { config in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: client.status[config.id]?.hasPrefix("connected") == true ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(client.status[config.id]?.hasPrefix("connected") == true ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(config.name).font(.body.weight(.semibold))
                                Text(config.url).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { config.enabled },
                                set: { client.setEnabled(config, $0) }
                            ))
                            .labelsHidden()
                            .tint(WQTheme.accent)
                            Button { editing = config } label: {
                                Image(systemName: "pencil").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            Button { client.delete(config.id) } label: {
                                Image(systemName: "trash").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        Text(client.status[config.id] ?? "idle")
                            .font(.caption2).foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            Button("Test") { Task { await client.connect(config) } }
                                .font(.caption.weight(.semibold))
                                .disabled(client.connecting.contains(config.id))
                            Button(expanded == config.id ? "Hide tools" : "Tools") {
                                expanded = expanded == config.id ? nil : config.id
                            }
                            .font(.caption.weight(.semibold))
                        }
                        if expanded == config.id {
                            let tools = client.tools[config.id] ?? []
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(tools) { tool in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(tool.exposedName).font(.caption2.monospaced())
                                        Text(tool.description).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                if tools.isEmpty {
                                    Text("No tools loaded yet.").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            WQPrimaryButton(title: "Add MCP Server", icon: "plus") {
                editing = WQMCPServerConfig(name: "New server", url: "http://127.0.0.1:8787/mcp")
            }
        }
        .fullScreenCover(item: $editing) { config in
            WQMCPEditor(config: config)
        }
    }
}

struct WQMCPEditor: View {
    @State private var config: WQMCPServerConfig
    @State private var token = ""
    @State private var headerName = ""
    @State private var headerValue = ""
    @Environment(\.dismiss) private var dismiss
    private let client = WQMCPClient.shared

    init(config: WQMCPServerConfig) {
        _config = State(initialValue: config)
        _token = State(initialValue: WQKeychain.get("mcp-\(config.id.uuidString)") ?? "")
    }

    private func maskedHeader(_ key: String, _ value: String) -> String {
        let lower = key.lowercased()
        return (lower.contains("auth") || lower.contains("token") || lower.contains("key") || lower.contains("secret")) ? "••••••••" : value
    }

    var body: some View {
        WQScreen(title: config.name, back: { dismiss() }, trailing: AnyView(
            Button("Save") { save() }
                .font(.body.weight(.semibold))
                .foregroundStyle(WQTheme.accent)
        )) {
            WQSection(title: "Server") {
                WQField(title: "Name", placeholder: "My MCP", text: $config.name)
                WQField(title: "Endpoint URL", placeholder: "http://host/mcp", text: $config.url)
            }
            WQSection(title: "Authentication") {
                WQField(title: "Bearer token", placeholder: "token", text: $token, secure: true)
                Text("Token is stored in the Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            WQSection(title: "Extra Headers") {
                ForEach(config.headers.sorted(by: { $0.key < $1.key }), id: \.key) { pair in
                    HStack {
                        Text(pair.key).font(.caption.monospaced())
                        Spacer()
                        Text(maskedHeader(pair.key, pair.value)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                WQField(title: "Header name", placeholder: "X-Header", text: $headerName)
                WQField(title: "Header value", placeholder: "value", text: $headerValue)
                WQPrimaryButton(title: "Add Header", icon: "plus") {
                    guard !headerName.isEmpty else { return }
                    config.headers[headerName] = headerValue
                    headerName = ""; headerValue = ""
                }
            }
        }
    }

    private func save() {
        if !token.isEmpty { client.setToken(token, for: config.id) }
        if let index = client.configs.firstIndex(where: { $0.id == config.id }) {
            let old = client.configs[index]
            client.disconnect(old)
            client.update(config)
            if config.enabled { Task { await client.connect(config) } }
        } else {
            client.add(config)
            if config.enabled { Task { await client.connect(config) } }
        }
        dismiss()
    }
}
