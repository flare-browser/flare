import AppKit
import SwiftUI

// Site Styles as cards in the Library: the site's icon, the Site Style's name and site, an on/off switch and Edit. The layout owner
// keeps the Site Styles (`ChromiumBoostInfo`); switching and editing go back to it as Library row operations, and only the
// operations it declares (`ChromiumLibraryProjection.rowOperations`) are offered. No @State (use Flag/@StateObject); macOS 13.

struct BoostCard: Identifiable, Equatable {
    var id: UUID
    var name: String
    var site: String
    /// An address for the site's icon.
    var iconAddress: String?
    var enabled: Bool
    var badges: [String]
}

enum BoostsPageLogic {
    static func cards(_ boosts: [ChromiumBoostInfo], query: String) -> [BoostCard] {
        boosts.filter { SearchText.matches(query, in: [$0.name, $0.origin]) }
            .sorted { $0.enabled != $1.enabled ? $0.enabled : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(card)
    }

    static func card(_ boost: ChromiumBoostInfo) -> BoostCard {
        let address = boost.origin.contains("://") ? boost.origin : "https://\(boost.origin)"
        var badges: [String] = []
        if !boost.css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { badges.append("Styles") }
        if boost.hasScript { badges.append(boost.runsScript ? "Script on" : "Script off") }
        return BoostCard(id: boost.id, name: boost.name.isEmpty ? (LibraryHost.of(address) ?? boost.origin) : boost.name,
                         site: LibraryHost.of(address) ?? boost.origin, iconAddress: address, enabled: boost.enabled, badges: badges)
    }

    /// Library operations: `setBoostEnabled` (record, `enabled`), `editBoost` (record), `newBoost`.
    static let toggleOperation = "setBoostEnabled"
    static let editOperation = "editBoost"
}

struct BoostsPageActions {
    /// nil when the host cannot switch a Site Style from here.
    var toggle: ((UUID, Bool) -> Void)?
    /// nil when the host cannot open one Site Style's editor; the card then opens the Site Styles window.
    var edit: ((UUID) -> Void)?
    var openPanel: () -> Void
}

struct BoostsPage: View {
    let cards: [BoostCard]
    let filtering: Bool
    let actions: BoostsPageActions
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Group {
            if cards.isEmpty && !filtering {
                LibraryEmptyPage(art: .boosts, title: "No Site Styles yet",
                                 message: "A Site Style restyles one site the way you like it. Open a web page and choose New Site Style to make one.",
                                 button: "Open Site Styles", action: actions.openPanel)
            } else if cards.isEmpty {
                LibraryEmptyPage(art: .search, title: "No Site Styles match", message: "Try the Site Style's name or its site.")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 14)], spacing: 14) {
                        ForEach(cards) { card in BoostCardView(card: card, actions: actions) }
                    }
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
            }
        }
        .animation(LibraryMotion.fade(reduced), value: cards)
    }
}

private struct BoostCardView: View {
    let card: BoostCard
    let actions: BoostsPageActions
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                LibrarySiteIcon(address: card.iconAddress, size: 22)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.1)))
                Spacer(minLength: 0)
                toggle
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(card.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(card.site).font(.system(size: 11.5)).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
            }
            HStack(spacing: 6) {
                ForEach(card.badges, id: \.self) { badge in
                    Text(badge).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.primary.opacity(0.7))
                        .padding(.horizontal, 7).frame(height: 19).background(Capsule().fill(Color.primary.opacity(0.09)))
                }
                Spacer(minLength: 0)
                LibraryRoundButton(symbol: "pencil", label: "Edit \(card.name)") { (actions.edit ?? { _ in actions.openPanel() })(card.id) }
            }
        }
        .padding(14)
        .opacity(card.enabled ? 1 : 0.62)
        .librarySurface(radius: 14, hovered: hover.on)
        .onHover { hover.on = $0 }
        .animation(LibraryMotion.hover(reduced), value: hover.on)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(card.name), \(card.site), \(card.enabled ? "on" : "off")")
    }

    @ViewBuilder private var toggle: some View {
        if let toggle = actions.toggle {
            Toggle("", isOn: Binding(get: { card.enabled }, set: { toggle(card.id, $0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                .accessibilityLabel("\(card.name) on").help(card.enabled ? "Switch this Site Style off" : "Switch this Site Style on")
        } else {
            Text(card.enabled ? "On" : "Off").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.6))
        }
    }
}
