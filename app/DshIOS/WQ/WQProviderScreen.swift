import SwiftUI

// WQProviderScreen — custom provider management. Profiles are independent
// (own endpoint, model, key, effort). No Form, List, or system navigation.

struct WQProviderScreen: View {
    @State private var registry = WQProviderRegistry.shared
    @State private var editing: WQProviderProfile?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WQScreen(title: "Providers", back: { dismiss() }) {
            WQSection(title: "Active") {
                if let selected = registry.selected {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(selected.displayName).font(.body.weight(.semibold))
                        Text(selected.endpoint).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(selected.model).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                    }
                } else {
                    Text("No provider selected").foregroundStyle(.secondary)
                }
            }
            WQSection(title: "All Providers") {
                ForEach(registry.profiles) { profile in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                registry.select(profile.id)
                            } label: {
                                Image(systemName: profile.id == registry.selectedID ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(profile.id == registry.selectedID ? .white : .secondary)
                            }
                            .buttonStyle(.plain)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.displayName).font(.body.weight(.semibold))
                                Text(profile.endpoint).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                Text(profile.model).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button { editing = profile } label: {
                                Image(systemName: "pencil").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            Button {
                                registry.delete(profile.id)
                            } label: {
                                Image(systemName: "trash").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            WQPrimaryButton(title: "Add Provider", icon: "plus") {
                editing = WQProviderProfile(kind: .custom, name: "Custom")
            }
        }
        .fullScreenCover(item: $editing) { profile in
            WQProviderEditor(profile: profile)
        }
    }
}

struct WQProviderEditor: View {
    @State private var profile: WQProviderProfile
    @State private var apiKey = ""
    @State private var models: [String] = []
    @State private var testing = false
    @State private var checkingEffort = false
    @State private var modelQuery = ""
    @State private var newModel = ""
    @State private var note: String?
    @Environment(\.dismiss) private var dismiss
    private let registry = WQProviderRegistry.shared

    init(profile: WQProviderProfile) {
        _profile = State(initialValue: profile)
        _apiKey = State(initialValue: WQKeychain.get(profile.id.uuidString) ?? "")
    }

    var body: some View {
        WQScreen(title: profile.displayName, back: { dismiss() }, trailing: AnyView(
            Button("Save") { save() }
                .font(.body.weight(.semibold))
                .foregroundStyle(WQTheme.accent)
        )) {
            WQSection(title: "Identity") {
                WQMenuRow(title: "Protocol", options: WQProviderKind.allCases.map(\.rawValue), selection: Binding(
                    get: { profile.kind.rawValue },
                    set: { profile.kind = WQProviderKind(rawValue: $0) ?? .custom; profile.endpoint = profile.kind.defaultEndpoint }
                )) { raw in WQProviderKind(rawValue: raw)?.label ?? raw }
                WQField(title: "Display name", placeholder: "My server", text: $profile.name)
                WQField(title: "Endpoint URL", placeholder: "https://host/v1", text: $profile.endpoint)
            }
            WQSection(title: "Models") {
                WQSearchField(text: $modelQuery, placeholder: "Search available models")
                WQPrimaryButton(title: testing ? "Loading…" : "Fetch models", icon: "arrow.triangle.2.circlepath", disabled: testing) {
                    Task { await testConnection() }
                }
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                ForEach(filteredAvailable, id: \.self) { model in
                    Button { addModel(model) } label: {
                        HStack {
                            Text(model).font(.caption.monospaced())
                            Spacer()
                            Image(systemName: "plus.circle").foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                if !savedModelList.isEmpty {
                    Divider().padding(.vertical, 4)
                    ForEach(savedModelList, id: \.self) { model in
                        HStack {
                            Text(model).font(.caption.monospaced())
                            Spacer()
                            if model == profile.model {
                                Image(systemName: "checkmark").foregroundStyle(WQTheme.accent)
                            }
                            Button { removeModel(model) } label: {
                                Image(systemName: "minus.circle").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                WQField(title: "Add model manually", placeholder: "model-id", text: $newModel)
                WQPrimaryButton(title: "Add Model", icon: "plus", disabled: newModel.isEmpty) {
                    addModel(newModel)
                    newModel = ""
                }
            }
            WQSection(title: "Authentication") {
                WQField(title: "API key", placeholder: "sk-…", text: $apiKey, secure: true)
                Text("Stored in the iOS Keychain, never in plain preferences.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            WQSection(title: "Reasoning effort") {
                if profile.model.isEmpty {
                    Text("Select a model first.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !registry.supportedEfforts(for: profile, model: profile.model).isEmpty {
                    WQMenuRow(title: "Effort", options: ["auto"] + registry.supportedEfforts(for: profile, model: profile.model),
                              selection: Binding(
                                get: { registry.effort(for: profile, model: profile.model) },
                                set: { registry.setEffort($0, for: profile, model: profile.model) }
                              )) { $0.capitalized }
                } else {
                    Text("No thinking levels detected for this model yet.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                WQPrimaryButton(title: checkingEffort ? "Checking…" : "Auto-check effort", icon: "gauge.with.dots.needle.33percent", disabled: checkingEffort || profile.model.isEmpty) {
                    Task { await checkEffort() }
                }
            }
        }
    }

    private func save() {
        if !apiKey.isEmpty { registry.setKey(apiKey, for: profile.id) }
        else { registry.clearKey(profile.id) }
        if registry.profiles.contains(where: { $0.id == profile.id }) { registry.update(profile) }
        else { _ = registry.add(profile) }
        dismiss()
    }

    private func testConnection() async {
        testing = true
        note = nil
        defer { testing = false }
        if !apiKey.isEmpty { registry.setKey(apiKey, for: profile.id) }
        do {
            models = try await registry.availableModels(for: profile)
            note = models.isEmpty ? "No models returned — check endpoint and key." : "\(models.count) models found"
        } catch {
            note = error.localizedDescription
        }
    }

    private func checkEffort() async {
        checkingEffort = true
        defer { checkingEffort = false }
        let supported = await registry.probeEffort(for: profile, model: profile.model)
        note = supported.isEmpty ? "No reasoning_effort value was accepted." : "Supported: \(supported.joined(separator: ", "))"
    }

    private var savedModelList: [String] {
        var list = profile.models ?? []
        if !profile.model.isEmpty && !list.contains(profile.model) { list.insert(profile.model, at: 0) }
        return list
    }

    private var filteredAvailable: [String] {
        let q = modelQuery.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return models }
        return models.filter { $0.lowercased().contains(q) }
    }

    private func addModel(_ model: String) {
        let trimmed = model.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        var list = profile.models ?? []
        if !list.contains(trimmed) { list.append(trimmed) }
        profile.models = list
        if profile.model.isEmpty { profile.model = trimmed }
    }

    private func removeModel(_ model: String) {
        profile.models?.removeAll { $0 == model }
        if profile.model == model { profile.model = profile.models?.first ?? "" }
    }
}
