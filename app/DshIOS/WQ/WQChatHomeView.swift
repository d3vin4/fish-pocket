import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

// WQChatHomeView — chat-first shell, in the shape of the Gemini app:
// a hamburger at the top left opens the session drawer, the model name at the
// top opens the model picker, and the composer sits at the bottom. No Mac, no
// iCloud, no Botan hardware anywhere in this flow.

struct WQChatHomeView: View {
    @State private var ai = WQAIState.shared
    @State private var drawerOpen = false
    @State private var showModels = false
    @State private var showSettings = false
    @State private var showProviders = false
    @State private var showMCP = false
    @State private var showPoC = false
    @State private var showAudit = false
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var selectingMessage: WQMessage?
    @State private var copiedID: UUID?
    @State private var stickToBottom = true
    @State private var activityCenter = WQActivityCenter.shared
    @State private var skills: [WQSkill] = []
    @State private var mentionQuery: String?
    @State private var dictation = Dictation()
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            WQTheme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                if ai.messages.isEmpty { welcome } else { conversation }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            if drawerOpen {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(.spring(duration: 0.35, bounce: 0.15)) { drawerOpen = false } }
                drawer
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .fullScreenCover(isPresented: $showModels) { WQModelPicker() }
        .fullScreenCover(isPresented: $showSettings) { WQSettingsView() }
        .fullScreenCover(isPresented: $showProviders) { WQProviderScreen() }
        .fullScreenCover(isPresented: $showMCP) { WQMCPScreen() }
        .fullScreenCover(isPresented: $showPoC) { WQPoCView() }
        .fullScreenCover(isPresented: $showAudit) { WQAuditView() }
        .onReceive(NotificationCenter.default.publisher(for: .wqOpenProviders)) { _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                showProviders = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .wqOpenMCP)) { _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                showMCP = true
            }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, matching: .images)
        .onChange(of: photoItems) { _, items in
            Task { await loadPhotos(items) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            importFiles(urls)
        }
        .fullScreenCover(item: $selectingMessage) { message in
            WQTextSelectionView(text: message.text)
        }
        .overlay {
            if let summary = ai.pendingConfirmation {
                WQConfirmView(summary: summary) { ai.answer($0) }
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.15), value: drawerOpen)
        .task { WQMCPClient.shared.reconnectAll() }
        .task { skills = await WQSkillRunner.shared.list() }
        .task(id: ai.modelName) { ensureEffort() }
        .onChange(of: ai.text) { _, _ in updateMention() }
        .onChange(of: dictation.transcript) { _, words in
            if dictation.isRecording { ai.text = dictation.prefix + words }
        }
        .onChange(of: currentProfile?.id) { _, _ in ensureEffort() }
        .onChange(of: drawerOpen) { _, open in
            // Never let the keyboard fight the drawer: close it first, so the
            // chat layout doesn't jump when the sidebar opens or navigates.
            if open { focused = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { ai.saveCurrent() }
        }
    }

    private var currentProfile: WQProviderProfile? { WQProviderRegistry.shared.selected }
    private var currentEffort: String {
        guard let profile = currentProfile else { return "auto" }
        return WQProviderRegistry.shared.effort(for: profile, model: ai.modelName)
    }
    private var supportedEfforts: [String] {
        guard let profile = currentProfile else { return [] }
        return WQProviderRegistry.shared.supportedEfforts(for: profile, model: ai.modelName)
    }
    private func setEffort(_ effort: String) {
        guard let profile = currentProfile else { return }
        WQProviderRegistry.shared.setEffort(effort, for: profile, model: ai.modelName)
    }

    private func ensureEffort() {
        guard let profile = currentProfile, !ai.modelName.isEmpty else { return }
        WQProviderRegistry.shared.ensureEffortProbed(for: profile, model: ai.modelName)
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button {
                focused = false
                withAnimation(.spring(duration: 0.35, bounce: 0.15)) { drawerOpen.toggle() }
            } label: {
                Image(systemName: drawerOpen ? "xmark" : "line.3.horizontal")
                    .font(.title3.weight(.semibold))
                    .frame(width: 42, height: 42)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            Button { showModels = true } label: {
                HStack(spacing: 5) {
                    Text(ai.modelName.isEmpty ? "Model" : ai.modelName)
                        .font(WQTheme.sans(14, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .foregroundStyle(.primary)
            }
            Menu {
                Button("Auto") { setEffort("auto") }
                ForEach(supportedEfforts, id: \.self) { effort in
                    Button(effort.capitalized) { setEffort(effort) }
                }
            } label: {
                Text(currentEffort == "auto" ? "Thinking" : currentEffort.capitalized)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
            .opacity(supportedEfforts.isEmpty ? 0 : 1)
            .disabled(supportedEfforts.isEmpty)
            Spacer()
            Button { ai.newChat() } label: {
                Image(systemName: "square.and.pencil")
                    .font(.body.weight(.semibold))
                    .frame(width: 42, height: 42)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Spacer()
            WQAvatar(mood: ai.mood, size: 96)
                .padding(12)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 26))
            Text("WQ Chat").font(.title2.weight(.semibold))
            Spacer()
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = false }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            trackedScroll {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(ai.messages) { message in
                        VStack(alignment: .leading, spacing: 4) {
                            let activities = activities(for: message)
                            if !activities.isEmpty {
                                WQActivityTimeline(activities: activities)
                                    .padding(.leading, 34)
                            }
                            HStack(alignment: .bottom, spacing: 8) {
                                if message.role == .you { Spacer(minLength: 56) }
                                if message.role == .ai { WQAvatar(mood: ai.mood, size: 26) }
                                if message.role == .ai {
                                    WQMarkdownView(message.text)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 9)
                                        .background(WQTheme.card, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 19, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                        )
                                        .contentShape(Rectangle())
                                } else {
                                    Text(message.text)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 9)
                                        .background(WQTheme.accent.opacity(0.22), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 19, style: .continuous)
                                                .strokeBorder(WQTheme.accent.opacity(0.45), lineWidth: 0.5)
                                        )
                                }
                                if message.role != .you { Spacer(minLength: 32) }
                            }
                            .contentShape(Rectangle())
                            .contextMenu {
                                Button {
                                    ai.revert(to: message)
                                } label: {
                                    Label("Revert", systemImage: "arrow.uturn.backward")
                                }
                                Button {
                                    UIPasteboard.general.string = message.text
                                } label: {
                                    Label("Copy", systemImage: "doc.on.doc")
                                }
                                Button {
                                    selectingMessage = message
                                } label: {
                                    Label("Select", systemImage: "selection.pin.in.out")
                                }
                                if message.role == .you {
                                    Button {
                                        ai.edit(message)
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                } else {
                                    Button {
                                        ai.regenerate(message)
                                    } label: {
                                        Label("Regenerate", systemImage: "arrow.clockwise")
                                    }
                                }
                            }
                            if message.role == .ai {
                                actionBar(message)
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 16)
            }
            .onChange(of: ai.messages.count) { _, _ in
                if stickToBottom { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .onChange(of: ai.messages.last?.text) { _, _ in
                if stickToBottom { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    /// iOS 18 reports scroll geometry; on iOS 17 the view keeps the default
    /// stick-to-bottom behaviour and still follows new messages.
    @ViewBuilder
    private func trackedScroll(@ViewBuilder content: () -> some View) -> some View {
        if #available(iOS 18.0, *) {
            ScrollView { content() }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 60
                } action: { _, nearBottom in
                    stickToBottom = nearBottom
                }
        } else {
            ScrollView { content() }
        }
    }

    private func activities(for message: WQMessage) -> [WQActivity] {
        guard message.role == .ai else { return [] }
        if ai.answering, message.id == ai.messages.last?.id {
            return activityCenter.activities
        }
        return message.activities ?? []
    }

    private func actionBar(_ message: WQMessage) -> some View {
        HStack(spacing: 14) {
            Button {
                UIPasteboard.general.string = message.text
                copiedID = message.id
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    if copiedID == message.id { copiedID = nil }
                }
            } label: {
                Label(copiedID == message.id ? "Copied" : "Copy",
                      systemImage: copiedID == message.id ? "checkmark" : "doc.on.doc")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            if message.interrupted == true {
                Text("Interrupted").font(.caption2).foregroundStyle(.orange)
            } else if message.failed {
                Text("Failed").font(.caption2).foregroundStyle(.red)
            }
            Spacer()
        }
        .padding(.leading, 42)
    }

    private func updateMention() {
        guard let at = ai.text.lastIndex(of: "@") else { mentionQuery = nil; return }
        let suffix = ai.text[ai.text.index(after: at)...]
        mentionQuery = suffix.contains(where: { $0.isWhitespace }) ? nil : String(suffix)
    }

    private func insertSkill(_ name: String) {
        if let at = ai.text.lastIndex(of: "@") {
            ai.text.replaceSubrange(at..<ai.text.endIndex, with: "@" + name + " ")
        } else {
            ai.text += "@" + name + " "
        }
        mentionQuery = nil
    }

    private func tokenLabel(_ count: Int) -> String {
        count >= 1000 ? String(format: "%.1fk", Double(count) / 1000) : "\(count)"
    }

    private var composer: some View {
        let empty = ai.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 6) {
            if let query = mentionQuery {
                let matches = skills.filter { query.isEmpty || $0.name.lowercased().contains(query.lowercased()) }.prefix(6)
                if !matches.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(matches), id: \.name) { skill in
                            Button {
                                insertSkill(skill.name)
                            } label: {
                                HStack {
                                    Image(systemName: "at").foregroundStyle(.secondary)
                                    Text(skill.name).font(.callout.weight(.medium))
                                    Spacer()
                                    Text(skill.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 12)
                }
            }
            if ai.contextUsed > 0 {
                HStack(spacing: 8) {
                    Text("Context \(tokenLabel(ai.contextUsed)) / \(tokenLabel(ai.contextWindow))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    ProgressView(value: ai.contextFraction)
                        .frame(width: 70)
                        .tint(ai.contextFraction > 0.8 ? .red : .white)
                    Spacer()
                    if ai.contextFraction > 0.5 {
                        Button("Compact") { Task { await ai.compact() } }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            if ai.answering {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(activityCenter.activities.last(where: { $0.status == .running })?.title ?? "Thinking")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text("Working").font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            if !ai.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ai.pendingAttachments) { attachment in
                            HStack(spacing: 6) {
                                if attachment.isImage, let image = UIImage(data: attachment.data) {
                                    Image(uiImage: image)
                                        .resizable().scaledToFill()
                                        .frame(width: 30, height: 30)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                } else {
                                    Image(systemName: "doc")
                                        .frame(width: 30, height: 30)
                                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                                }
                                Text(attachment.name)
                                    .font(.caption).lineLimit(1)
                                    .frame(maxWidth: 120)
                                Button { ai.removeAttachment(attachment.id) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            HStack(alignment: .bottom, spacing: 0) {
                Menu {
                    Button { showPhotos = true } label: { Label("Photo Library", systemImage: "photo") }
                    Button { showFiles = true } label: { Label("Choose File", systemImage: "doc") }
                } label: {
                    Image(systemName: "plus").font(.body.weight(.semibold))
                        .foregroundStyle(.secondary).frame(width: 40, height: 42)
                }
                TextField("Ask WQ Chat", text: $ai.text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.vertical, 11)
                if ai.answering {
                    Button { ai.interrupt() } label: {
                        Image(systemName: "stop.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(WQTheme.accent, in: Circle())
                            .padding(5)
                    }
                    .buttonStyle(PressableButtonStyle())
                } else if empty && ai.pendingAttachments.isEmpty {
                    Button {
                        Task { await dictation.toggle(startingFrom: ai.text) }
                    } label: {
                        Image(systemName: dictation.isRecording ? "waveform" : "mic.fill")
                            .foregroundStyle(dictation.isRecording ? Color.red : Color.secondary)
                            .symbolEffect(.variableColor.iterative, isActive: dictation.isRecording)
                            .frame(width: 40, height: 42)
                    }
                } else {
                    Button { dictation.stop(); ai.send() } label: {
                        Image(systemName: "arrow.up")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(WQTheme.accent, in: Circle())
                            .padding(5)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .glassPill(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let type = item.supportedContentTypes.first
                let ext = type?.preferredFilenameExtension ?? "jpg"
                let mime = type?.preferredMIMEType ?? "image/jpeg"
                ai.addAttachments([WQAttachment(name: "photo-\((item.itemIdentifier ?? "image").prefix(8)).\(ext)", mime: mime, data: data)])
            }
        }
        photoItems = []
    }

    private func importFiles(_ urls: [URL]) {
        for url in urls {
            guard url.startAccessingSecurityScopedResource() else { continue }
            defer { url.stopAccessingSecurityScopedResource() }
            guard let data = try? Data(contentsOf: url) else { continue }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            ai.addAttachments([WQAttachment(name: url.lastPathComponent, mime: mime, data: data)])
        }
    }

    private var drawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Sessions").font(.title3.weight(.bold))
                Spacer()
                Button { ai.newChat(); drawerOpen = false } label: {
                    Image(systemName: "plus.circle.fill").font(.title3)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 60)
            .padding(.bottom, 12)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(ai.sessions) { session in
                        Button {
                            ai.openSession(session)
                            drawerOpen = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(session.title).font(.callout.weight(.medium)).lineLimit(1)
                                    Text(session.created, format: .relative(presentation: .named))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(session.id == ai.currentID ? Color.primary.opacity(0.10) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { ai.deleteSession(session.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    if ai.sessions.isEmpty {
                        Text("No saved chats yet. Start one and it appears here.")
                            .font(.callout).foregroundStyle(.secondary)
                            .padding(24)
                    }
                }
            }
            Button {
                drawerOpen = false
                showProviders = true
            } label: {
                drawerLink(icon: "server.rack", title: "Providers")
            }
            .buttonStyle(.plain)
            Button {
                drawerOpen = false
                showMCP = true
            } label: {
                drawerLink(icon: "network", title: "MCP Servers")
            }
            .buttonStyle(.plain)
            Button {
                drawerOpen = false
                showPoC = true
            } label: {
                drawerLink(icon: "shield.lefthalf.filled", title: "PoC Finder")
            }
            .buttonStyle(.plain)
            Button {
                drawerOpen = false
                showAudit = true
            } label: {
                drawerLink(icon: "checkmark.shield", title: "Device Audit")
            }
            .buttonStyle(.plain)
            Button { showSettings = true; drawerOpen = false } label: {
                drawerLink(icon: "gearshape", title: "Settings")
            }
            .buttonStyle(.plain)
        }
        .frame(width: 300, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(UIColor.secondarySystemBackground).ignoresSafeArea())
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func drawerLink(icon: String, title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
            Text(title).font(.body.weight(.semibold))
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}

struct WQTextSelectionView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WQScreen(title: "Select Text", back: { dismiss() }) {
            WQCard {
                Text(text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Model picker

struct WQModelPicker: View {
    @State private var ai = WQAIState.shared
    @State private var registry = WQProviderRegistry.shared
    @State private var query = ""
    @State private var newModel = ""
    @State private var addProviderID = ""
    @Environment(\.dismiss) private var dismiss

    private struct Row: Identifiable {
        let id: String
        let model: String
        let profile: WQProviderProfile
    }

    private var rows: [Row] {
        var seen = Set<String>()
        var result: [Row] = []
        for profile in registry.profiles {
            for model in registry.savedModels(for: profile) {
                let trimmed = model.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                let key = profile.id.uuidString + "|" + trimmed
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                result.append(Row(id: key, model: trimmed, profile: profile))
            }
        }
        return result
    }

    private var filtered: [Row] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.model.lowercased().contains(q) || $0.profile.displayName.lowercased().contains(q) }
    }

    var body: some View {
        WQScreen(title: "Model", subtitle: "Saved models", back: { dismiss() }) {
            WQSearchField(text: $query, placeholder: "Search models")
            WQSection(title: "Model Available") {
                ForEach(filtered) { row in
                    HStack(spacing: 10) {
                        Button {
                            registry.select(row.profile.id)
                            ai.modelName = row.model
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.model).font(.body.monospaced())
                                Text(row.profile.displayName).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if row.profile.id == registry.selectedID && row.model == ai.modelName {
                                Image(systemName: "checkmark").foregroundStyle(WQTheme.accent)
                            }
                        }
                        .buttonStyle(.plain)
                        if !registry.supportedEfforts(for: row.profile, model: row.model).isEmpty {
                            Menu {
                                Button("Auto") { registry.setEffort("auto", for: row.profile, model: row.model) }
                                ForEach(registry.supportedEfforts(for: row.profile, model: row.model), id: \.self) { effort in
                                    Button(effort.capitalized) { registry.setEffort(effort, for: row.profile, model: row.model) }
                                }
                            } label: {
                                WQChip(title: effortLabel(for: row))
                            }
                        }
                    }
                }
                if filtered.isEmpty {
                    Text(query.isEmpty ? "No models saved yet. Add one in Providers." : "No model matches \(query).")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            WQSection(title: "Add Model") {
                if registry.profiles.isEmpty {
                    Text("Add a provider first.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    WQMenuRow(title: "Provider",
                              options: registry.profiles.map { $0.id.uuidString },
                              selection: $addProviderID) { id in
                        registry.profiles.first { $0.id.uuidString == id }?.displayName ?? id
                    }
                    WQField(title: "Model ID", placeholder: "model-id", text: $newModel)
                    WQPrimaryButton(title: "Save Model", icon: "plus", disabled: newModel.isEmpty) {
                        guard let id = UUID(uuidString: addProviderID) else { return }
                        registry.addModel(newModel, to: id)
                        newModel = ""
                    }
                }
            }
            WQSection(title: "Manage") {
                WQRowButton(title: "Providers", subtitle: "Endpoints, keys, models and effort", icon: "server.rack") {
                    dismiss()
                    NotificationCenter.default.post(name: .wqOpenProviders, object: nil)
                }
            }
        }
        .task {
            if addProviderID.isEmpty { addProviderID = registry.profiles.first?.id.uuidString ?? "" }
            for row in rows { registry.ensureEffortProbed(for: row.profile, model: row.model) }
        }
    }

    private func effortLabel(for row: Row) -> String {
        let effort = registry.effort(for: row.profile, model: row.model)
        return effort == "auto" ? "Thinking" : effort.capitalized
    }
}

struct WQSettingsView: View {
    @State private var ai = WQAIState.shared
    @State private var skills: [WQSkill] = []
    @State private var exports: [String] = []
    @State private var importSkills = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WQScreen(title: "Settings", back: { dismiss() }) {
            WQSection(title: "Model") {
                WQMenuRow(title: "Language", options: WQLanguage.codes, selection: $ai.language,
                          label: WQLanguage.display)
                WQRowButton(title: "Providers", subtitle: "Add, edit and choose models", icon: "server.rack") {
                    dismiss()
                    NotificationCenter.default.post(name: .wqOpenProviders, object: nil)
                }
                WQRowButton(title: "MCP Servers", subtitle: "Connect tools from remote servers", icon: "network") {
                    dismiss()
                    NotificationCenter.default.post(name: .wqOpenMCP, object: nil)
                }
            }
            WQSection(title: "Skills") {
                WQPrimaryButton(title: "Import Skills (.js)", icon: "square.and.arrow.down") {
                    importSkills = true
                }
                ForEach(skills, id: \.name) { skill in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skill.name).font(.subheadline.weight(.semibold))
                            Text(skill.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !skill.builtIn {
                            Button { deleteSkill(skill) } label: {
                                Image(systemName: "trash").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            WQSection(title: "Files") {
                if exports.isEmpty {
                    Text("No exports yet. Ask AI to fs_export a file.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(exports, id: \.self) { path in
                        HStack {
                            Text((path as NSString).lastPathComponent).font(.callout).lineLimit(1)
                            Spacer()
                            ShareLink(item: URL(fileURLWithPath: path)) {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                    }
                }
            }
            WQSection(title: "Permissions") {
                WQToggleRow(title: "Allow AI writes", subtitle: "Each write still asks for confirmation", isOn: $ai.allowWrites)
            }
        }
        .task { await reloadSkills(); exports = WQEscape.shared.exportedFiles() }
        .fileImporter(isPresented: $importSkills, allowedContentTypes: [.plainText]) { result in
            guard case .success(let url) = result else { return }
            importFiles([url])
        }
    }

    private func reloadSkills() async { skills = await WQSkillRunner.shared.list() }

    private func deleteSkill(_ skill: WQSkill) {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = docs.appendingPathComponent("Skills").appendingPathComponent(skill.name).appendingPathExtension("js")
        try? FileManager.default.removeItem(at: url)
        Task { await reloadSkills() }
    }

    private func importFiles(_ urls: [URL]) {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("Skills", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for url in urls {
            guard url.startAccessingSecurityScopedResource() else { continue }
            defer { url.stopAccessingSecurityScopedResource() }
            guard url.pathExtension.lowercased() == "js" else { continue }
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            try? fm.copyItem(at: url, to: dest)
        }
        Task { await reloadSkills() }
    }
}

extension Notification.Name {
    static let wqOpenProviders = Notification.Name("wq.open.providers")
    static let wqOpenMCP = Notification.Name("wq.open.mcp")
}
