import AppKit
import SwiftUI

private typealias SettingsChromeState<Value> = SwiftUI.State<Value>

/// The Settings window in the coach's look: an off-white ground, a sidebar of capsule rows,
/// and each page as white cards under a display title.
struct SettingsSidebarLayout<Content: View>: View {
    @Binding var selection: SettingsPane?
    @SettingsChromeState private var search = ""
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 224)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Look.ground)
        .font(Look.text(14))
        .tint(Look.ink)
        .frame(minWidth: 760, idealWidth: 820, minHeight: 560, idealHeight: 620, alignment: .topLeading)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Look.secondary)
                TextField("Search", text: $search).textFieldStyle(.plain).font(Look.text(13))
                    .foregroundStyle(Look.ink)
                    .accessibilityLabel("Search settings")
            }
            .padding(.horizontal, 13).frame(height: 34)
            .background(Look.card, in: Capsule())
            .padding(.bottom, 22)
            group("Settings", panes: [.general, .shortcuts, .privacy])
            group("Connection", panes: [.apiKey])
            if !SettingsPane.allCases.contains(where: { $0.matches(search) }) {
                Text("No settings found").font(Look.text(13)).foregroundStyle(Look.secondary)
                    .padding(.horizontal, 12)
            }
            Spacer(minLength: 0)
        }
        // Clear of the window's traffic lights.
        .padding(.horizontal, 14).padding(.top, 52).padding(.bottom, 16)
    }

    @ViewBuilder private func group(_ title: String, panes: [SettingsPane]) -> some View {
        let matching = panes.filter { $0.matches(search) }
        if !matching.isEmpty {
            LookOverline(title).padding(.horizontal, 12).padding(.bottom, 6)
            VStack(spacing: 2) {
                ForEach(matching) { pane in row(pane) }
            }
            .padding(.bottom, 20)
        }
    }

    private func row(_ pane: SettingsPane) -> some View {
        let selected = (selection ?? .general) == pane
        return Button { selection = pane } label: {
            HStack(spacing: 10) {
                Image(systemName: pane.symbol).font(.system(size: 14, weight: .medium))
                    .frame(width: 20)
                    .foregroundStyle(selected ? Look.onSolid : Look.secondary)
                Text(pane.title).font(Look.text(14, selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Look.onSolid : Look.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(selected ? Look.solid : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A settings page: a display title, one line of context, then its cards, scrolling as one.
struct SettingsPage<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(Look.display(34)).foregroundStyle(Look.ink).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(Look.text(13)).foregroundStyle(Look.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 6).padding(.bottom, 22)
                VStack(alignment: .leading, spacing: 22) { content }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.leading, 18).padding(.trailing, 32).padding(.top, 44).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A titled white card of rows, with an optional note under it.
struct SettingsCard<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LookOverline(title).padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 22).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lookCard(radius: Look.innerRadius)
            if let footer {
                Text(footer).font(Look.text(12)).lineSpacing(2).foregroundStyle(Look.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6).padding(.top, 2)
            }
        }
    }
}

/// One row of a settings card: a title and a line of detail on the left, a control on the right.
struct SettingsRow<Accessory: View>: View {
    let title: String
    var detail: String? = nil
    /// Draws the hairline above every row but the first.
    var divider = true
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Look.text(14, .semibold)).foregroundStyle(Look.ink)
                if let detail {
                    Text(detail).font(Look.text(13)).lineSpacing(2).foregroundStyle(Look.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.vertical, 13)
        .overlay(alignment: .top) { if divider { Rectangle().fill(Look.line).frame(height: 1) } }
        .accessibilityElement(children: .contain)
    }
}

/// A small status word: lime when all is well.
struct SettingsStatus: View {
    let text: String
    var good: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: good ? "checkmark" : "exclamationmark").font(.system(size: 9, weight: .heavy))
            Text(text).font(Look.text(12, .bold))
        }
        .foregroundStyle(good ? Look.onLime : Look.secondary)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(good ? Look.lime : Look.inset, in: Capsule())
        .fixedSize()
    }
}

/// A plain text field on a soft capsule, for keys and other single-line input.
struct SettingsField<Field: View>: View {
    @ViewBuilder var field: Field

    var body: some View {
        field.textFieldStyle(.plain).font(Look.text(14)).foregroundStyle(Look.ink)
            .padding(.horizontal, 16).frame(height: 40)
            .background(Look.inset, in: Capsule())
    }
}

/// A problem on a settings page, with a way to try again.
struct SettingsBanner: View {
    let message: String
    var action: String = "Try again"
    var busy = false
    var onAction: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label(message, systemImage: "exclamationmark.triangle").font(Look.text(13)).foregroundStyle(Look.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action, action: onAction).buttonStyle(LookButtonStyle(kind: .outline, height: 32)).disabled(busy)
        }
        .padding(14)
        .background(Color(nsColor: .systemOrange).opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
