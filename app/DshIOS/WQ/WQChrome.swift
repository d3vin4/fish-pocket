import SwiftUI

// WQChrome — the app's own controls. No Form, List, NavigationStack or
// system sheets: every screen uses the same black background, hairline cards
// and white accent so Settings, Providers, MCP, Models and Chat look alike.

struct WQScreen<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var back: (() -> Void)? = nil
    var trailing: AnyView? = nil
    private let content: Content

    init(title: String, subtitle: String? = nil, back: (() -> Void)? = nil,
         trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.back = back
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        ZStack {
            WQTheme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if let back {
                        Button(action: back) {
                            Image(systemName: "chevron.left")
                                .font(.body.weight(.semibold))
                                .frame(width: 36, height: 36)
                                .background(Color.primary.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(WQTheme.sans(20, weight: .semibold))
                        if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if let trailing { trailing }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 10)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) { content }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 32)
                }
            }
        }
        
    }
}

struct WQSection<Content: View>: View {
    let title: String
    private let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            WQCard { content }
        }
    }
}

struct WQCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(WQTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }
}

struct WQField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var secure = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Group {
                if secure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                }
            }
            .font(.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(WQTheme.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        }
    }
}

struct WQPrimaryButton: View {
    let title: String
    var icon: String? = nil
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(disabled ? Color.secondary : Color.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(disabled ? Color.primary.opacity(0.12) : WQTheme.accent, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct WQToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(WQTheme.accent)
        }
    }
}

struct WQMenuRow: View {
    let title: String
    let options: [String]
    @Binding var selection: String
    var label: (String) -> String = { $0 }

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button(label(option)) { selection = option }
            }
        } label: {
            HStack {
                Text(title).font(.body)
                Spacer()
                Text(label(selection)).font(.subheadline).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
    }
}

struct WQRowButton: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon {
                    Image(systemName: icon)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .foregroundStyle(destructive ? .red : .primary)
        }
        .buttonStyle(.plain)
    }
}

struct WQSearchField: View {
    @Binding var text: String
    var placeholder = "Search"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(WQTheme.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
    }
}

struct WQChip: View {
    let title: String
    var selected = false

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(selected ? Color(UIColor.systemBackground) : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(selected ? WQTheme.accent : Color.primary.opacity(0.08), in: Capsule())
    }
}
