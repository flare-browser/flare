import SwiftUI

// Building blocks of the Settings panes: a scrolling pane, titled groups drawn as one rounded card, and rows with a
// title, an optional explanation and a trailing control. Rows in a group are separated by hairlines.

enum SettingsMetrics {
    static let paneWidth: CGFloat = 620
    static let rowInset: CGFloat = 16
}

struct SettingsPane<Content: View>: View {
    var height: CGFloat = 560
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .padding(.horizontal, 28).padding(.vertical, 24)
                .frame(width: SettingsMetrics.paneWidth, alignment: .leading)
        }
        .frame(width: SettingsMetrics.paneWidth, height: height)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SettingsGroup<Content: View>: View {
    var title: String?
    var symbol: String?
    var footer: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if symbol == nil, let title {
                Text(title).font(.system(size: 14, weight: .semibold)).padding(.leading, 2)
            }
            VStack(spacing: 0) {
                if let symbol, let title {
                    HStack(spacing: 16) {
                        SettingsFeatureArtwork(symbol: symbol)
                            .frame(width: 64, height: 64).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(title).font(.system(size: 14, weight: .semibold))
                            if let footer {
                                Text(footer).font(.system(size: 12)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    Divider().padding(.horizontal, 16)
                }
                content
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            if symbol == nil, let footer {
                Text(footer).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
            }
        }
    }

}

/// Small feature drawings echo the illustrated Powerups rows without adding bitmap assets.
private struct SettingsFeatureArtwork: View {
    let symbol: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(.tint).opacity(0.08)
            RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 1)
                .opacity(0.2).frame(width: 43, height: 43).rotationEffect(.degrees(-8))
            RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor))
                .frame(width: 43, height: 43).rotationEffect(.degrees(5))
            RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 1)
                .opacity(0.35).frame(width: 43, height: 43).rotationEffect(.degrees(5))
            Image(systemName: symbol).font(.system(size: 23, weight: .light)).foregroundStyle(.tint)
        }
    }
}

/// A hairline between rows of a group, inset like the rows' text.
struct SettingsDivider: View {
    var body: some View { Divider().padding(.leading, SettingsMetrics.rowInset) }
}

struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, SettingsMetrics.rowInset).padding(.vertical, 13)
        .frame(minHeight: 52)
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
    }
}

/// A row whose trailing control is a menu picker.
struct SettingsPickerRow<Value: Hashable, Options: View>: View {
    let title: String
    var subtitle: String?
    @Binding var selection: Value
    var width: CGFloat = 170
    @ViewBuilder let options: Options

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Picker(title, selection: $selection) { options }.labelsHidden().fixedSize().frame(minWidth: 0, maxWidth: width, alignment: .trailing)
        }
    }
}

/// A small browser illustration and heading, shared by the Settings panes.
/// Uses the window's tint, so monochrome and custom Space themes follow the same rules.
struct SettingsHero: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            SettingsIllustration(symbol: symbol)
                .frame(width: 88, height: 82).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 26, weight: .bold, design: .rounded))
                Text(message).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct SettingsIllustration: View {
    let symbol: String

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(0..<3) { _ in Circle().fill(.tint).opacity(0.45).frame(width: 4, height: 4) }
                Spacer()
                Capsule().fill(.tint).opacity(0.18).frame(width: 24, height: 4)
            }
            HStack(spacing: 8) {
                VStack(spacing: 4) {
                    ForEach(0..<3) { index in
                        RoundedRectangle(cornerRadius: 2).fill(.tint).opacity(index == 0 ? 0.4 : 0.15)
                            .frame(width: 12, height: 9)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: symbol).font(.system(size: 25, weight: .light)).foregroundStyle(.tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.tint).opacity(0.09))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.tint).opacity(0.22))
    }
}

/// A shortcut drawn as key caps, e.g. "⇧⌘L".
struct KeyCaps: View {
    let shortcut: String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(KeyCaps.keys(shortcut).enumerated()), id: \.offset) { _, key in
                Text(key).font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .frame(minWidth: 20, minHeight: 20).padding(.horizontal, key.count > 1 ? 5 : 0)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut)
    }

    /// Modifier symbols become their own caps; the rest of the hint is one key ("⌘[", "⌃Tab", "⌥⌘↓").
    static func keys(_ shortcut: String) -> [String] {
        let modifiers: Set<Character> = ["⌘", "⇧", "⌥", "⌃"]
        var caps: [String] = []
        var rest = Substring(shortcut)
        while let first = rest.first, modifiers.contains(first), rest.count > 1 {
            caps.append(String(first))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { caps.append(String(rest)) }
        return caps
    }
}
