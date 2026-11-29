import AppKit
import SwiftUI

// The Powerups pane (Flare's name for its AI and power features; `ChromiumSettingsPane.powerups`).
// A drawn banner, a master row with Turn All On/Off, one row per Powerup with a code-drawn thumbnail and a switch, then the
// choices that refine them. Reads and writes the same flags as the menus. No @State; macOS 13.

/// A soft wave along the banner's lower edge.
private struct ChromiumBannerWave: Shape {
    var phase: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let base = rect.height * 0.74
        path.move(to: CGPoint(x: 0, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: base))
        var x: CGFloat = 0
        while x <= rect.width {
            let y = base + sin((x / rect.width) * .pi * 3 + phase) * rect.height * 0.07
            path.addLine(to: CGPoint(x: x, y: y))
            x += 4
        }
        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.closeSubpath()
        return path
    }
}

/// The banner's colours, from the Space accent (never red; the old red-to-orange brand wash is gone). Both stops are at
/// least as dark as the accent fill, so the white title and line read at 4.5:1 on either.
enum ChromiumPowerupBannerPalette {
    static func colors(accent: PanelRGB) -> [PanelRGB] {
        let fill = PanelPalette.fill(accent)
        return [fill, fill.mixed(with: .black, 0.18)]
    }
}

private struct ChromiumPowerupBanner: View {
    let monochrome: Bool
    @Environment(\.panelAccent) private var accent

    private var wash: [Color] {
        monochrome ? [Color.primary.opacity(0.12), Color.primary.opacity(0.04)]
                   : ChromiumPowerupBannerPalette.colors(accent: accent).map(\.color)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelKitMetric.cardRadius, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: wash, startPoint: .topLeading, endPoint: .bottomTrailing)
            ChromiumBannerWave(phase: 0.6).fill(Color.white.opacity(monochrome ? 0.05 : 0.1))
            ChromiumBannerWave(phase: 2.2).fill(Color.white.opacity(monochrome ? 0.03 : 0.06))
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Powerups").font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(monochrome ? Color.primary : Color.white)
                    Text("Small helpers that tidy, preview and search for you.").font(PanelKitType.rowDetail)
                        .foregroundStyle(monochrome ? Color.primary.opacity(0.68) : Color.white.opacity(0.92))
                }
                Spacer(minLength: 0)
                mark
            }
            .padding(20)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(height: 112)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var mark: some View {
        Image(systemName: "bolt.fill").font(.system(size: 26, weight: .semibold))
            .foregroundStyle(monochrome ? Color.primary.opacity(0.7) : Color.white)
            .frame(width: 56, height: 56)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(monochrome ? Color.primary.opacity(0.08) : Color.white.opacity(0.16)))
            .rotationEffect(.degrees(-6))
            .accessibilityHidden(true)
    }
}

/// Small scenes drawn in code so the thumbnails stay sharp in every appearance.
private struct ChromiumPowerupThumb: View {
    let feature: Powerup
    let monochrome: Bool

    private var ink: Color {
        if monochrome { return PanelColor.textPrimary }
        switch feature {
        case .tidyTabs: return Color(red: 0.48, green: 0.39, blue: 0.72)
        case .instantLinks: return Color(red: 0.12, green: 0.48, blue: 0.67)
        case .linkPreviews: return Color(red: 0.52, green: 0.38, blue: 0.64)
        case .tidyTitles: return Color(red: 0.67, green: 0.38, blue: 0.25)
        case .tidyDownloads: return Color(red: 0.25, green: 0.52, blue: 0.40)
        case .askPage: return Color(red: 0.53, green: 0.41, blue: 0.25)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelRadius.small + 2, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(ink.opacity(0.45)).frame(width: 4, height: 4) }
                Spacer()
            }
            scene.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
        .background(shape.fill(ink.opacity(0.12)))
        .overlay(shape.strokeBorder(ink.opacity(0.24), lineWidth: PanelMetric.hairline))
        .foregroundStyle(ink)
        .frame(width: 84, height: 70)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var scene: some View {
        switch feature {
        case .tidyTabs: tabsScene
        case .instantLinks: linksScene
        case .linkPreviews: previewScene
        case .tidyTitles: titlesScene
        case .tidyDownloads: downloadsScene
        case .askPage: Image(systemName: "text.bubble").font(.system(size: 28, weight: .light))
        }
    }

    private var tabsScene: some View {
        VStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(ink.opacity(index == 0 ? 0.7 : 0.3)).frame(width: 10, height: 9)
                    Capsule().fill(ink.opacity(0.3)).frame(height: 4)
                }
            }
        }
    }

    private var linksScene: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 14))
            Capsule().fill(ink.opacity(0.6)).frame(width: 44, height: 4)
            Capsule().fill(ink.opacity(0.25)).frame(height: 4)
        }
    }

    private var previewScene: some View {
        VStack(alignment: .leading, spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(ink.opacity(0.25)).frame(height: 18)
            Capsule().fill(ink.opacity(0.5)).frame(height: 3)
            Capsule().fill(ink.opacity(0.25)).frame(width: 38, height: 3)
        }
    }

    private var titlesScene: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("A long title…").font(.system(size: 8.5)).opacity(0.6)
            Image(systemName: "arrow.down").font(.system(size: 9))
            Text("Just enough").font(.system(size: 9.5, weight: .semibold))
        }
    }

    private var downloadsScene: some View {
        VStack(spacing: 3) {
            Image(systemName: "arrow.down.document").font(.system(size: 20))
            Text("Trip notes.pdf").font(.system(size: 7.5, weight: .medium))
        }
    }
}

/// What the master row and the page-level switches decide, pure.
enum ChromiumPowerupRules {
    static func anyEnabled(_ settings: AppSettings) -> Bool { Powerup.allCases.contains { settings[keyPath: $0.flag] } }
    /// Turn All Off when anything is on; otherwise Turn All On.
    static func masterTitle(_ settings: AppSettings) -> String { anyEnabled(settings) ? "Turn All Off" : "Turn All On" }
    static func enabledCount(_ settings: AppSettings) -> Int { Powerup.allCases.filter { settings[keyPath: $0.flag] }.count }

    static func masterSubtitle(_ settings: AppSettings) -> String {
        let count = enabledCount(settings), total = Powerup.allCases.count
        return count == 0 ? "No Powerups are on." : "\(count) of \(total) Powerups on."
    }

    /// A refinement's subtitle: its own line while its Powerup is on, else the reason it is unavailable (then its own line).
    static func dependentSubtitle(_ own: String?, requires feature: Powerup, in settings: AppSettings) -> String? {
        if settings[keyPath: feature.flag] { return own }
        return PanelReason.turnOn(feature.title) + (own.map { " " + $0 } ?? "")
    }

    /// Toggles one site in the automatic-preview list; unknown sites are dropped by the shared sanitizer.
    static func toggling(site id: String, on: Bool, in ids: [String]) -> [String] {
        var set = Set(ids)
        if on { set.insert(id) } else { set.remove(id) }
        return AutoLinkSummarySites.sanitized(Array(set))
    }
}

struct ChromiumPowerupsPane: View {
    @ObservedObject var model: ChromiumSettingsModel

    var body: some View {
        ChromiumSettingsScroll(model: model) {
            ChromiumPowerupBanner(monochrome: model.values.monochromeInterface)
            master
            ChromiumSettingsGroupTitle(title: "Helpers", detail: "Turn each one on or off.")
            features
            ChromiumSettingsGroupTitle(title: "Refinements", detail: "Extra choices for the helpers above.")
            linkPreviews
            smartNaming
            tidyOptions
            ChromiumSettingsGroupTitle(title: "AI provider", detail: "The model that powers previews, Ask on Page and topic grouping.")
            localModel
        }
    }

    private var master: some View {
        PanelGroup(footer: "Turning everything off keeps your model address, grouping choice and site list.") {
            PanelItemRow(title: "Enable Powerups", subtitle: ChromiumPowerupRules.masterSubtitle(model.values), symbol: "bolt") {
                Button(ChromiumPowerupRules.masterTitle(model.values)) {
                    let enable = !ChromiumPowerupRules.anyEnabled(model.values)
                    model.update { $0.setAllPowerups(enable) }
                }
                .buttonStyle(PanelActionStyle(kind: .secondary))
            }
            PanelGroupDivider(tiled: false)
            ChromiumSettingsToggle(title: "Master AI Switch", subtitle: "Immediately silences all local LLM operations (Ask on Page, Tidy by Topic, Link Summaries).", isOn: model.binding(\.aiMasterEnabled))
        }
    }

    private var features: some View {
        PanelGroup {
            ForEach(Array(Powerup.allCases.enumerated()), id: \.element.id) { index, feature in
                if index > 0 { PanelGroupDivider(tiled: false) }
                ChromiumPowerupRow(feature: feature, monochrome: model.values.monochromeInterface, isOn: model.binding(feature.flag))
            }
        }
    }

    private var linkPreviews: some View {
        PanelGroup(title: "Link Previews", footer: "Automatic previews wait for a short hover, never run in private windows, load the page without your cookies and stop after a few per page. Holding Shift over any link works on every site.") {
            ChromiumSettingsToggle(title: "Preview automatically on supported sites", subtitle: ChromiumPowerupRules.dependentSubtitle("Hover a link on the sites below, without holding Shift.", requires: .linkPreviews, in: model.values), isOn: model.binding(\.autoLinkSummaries))
                .disabled(!model.values.linkSummaries)
            if model.values.linkSummaries && model.values.autoLinkSummaries {
                ForEach(AutoLinkSummarySites.catalog) { site in
                    PanelGroupDivider(tiled: false)
                    ChromiumSettingsToggle(title: site.title, isOn: siteBinding(site))
                }
            }
        }
    }

    private func siteBinding(_ site: AutoLinkSummarySites.Site) -> Binding<Bool> {
        Binding(get: { model.values.autoLinkSummarySites.contains(site.id) },
                set: { on in model.update { $0.autoLinkSummarySites = ChromiumPowerupRules.toggling(site: site.id, on: on, in: $0.autoLinkSummarySites) } })
    }

    private var smartNaming: some View {
        PanelGroup(title: "Smart Naming", footer: "Only the page title and website name are sent to your AI model, never page contents. Your own names are never replaced.") {
            ChromiumSettingsToggle(title: "Refine pinned titles with your AI model", subtitle: ChromiumPowerupRules.dependentSubtitle("Tidy Pinned Titles asks the model for a short name when plain shortening can't improve a title.", requires: .tidyTitles, in: model.values), isOn: model.binding(\.tidyTitlesByModel))
                .disabled(!model.values.tidyTabTitles)
        }
    }

    private var tidyOptions: some View {
        PanelGroup(title: "Tidy Tabs options") {
            ChromiumSettingsToggle(title: "Group by topic", subtitle: ChromiumPowerupRules.dependentSubtitle("Use your AI model with tab titles and website names. If it is unavailable, tabs are grouped by website.", requires: .tidyTabs, in: model.values), isOn: model.binding(\.tidyByTopic))
                .disabled(!model.values.tidyTabsEnabled)
        }
    }

    private var localModel: some View {
        PanelGroup(footer: "Link Previews, Ask on Page and topic grouping use this model. Turning them on sends nothing; the model is contacted when you use them.") {
            ChromiumLocalModelFields(model: model)
        }
    }
}

/// One Powerup: its drawn thumbnail, name and explanation, and the switch. Off is shown by the switch alone; the thumbnail
/// and text keep full colour so the list stays readable. A click anywhere on the row flips it.
private struct ChromiumPowerupRow: View {
    let feature: Powerup
    let monochrome: Bool
    @Binding var isOn: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // The row is one Toggle: its label is the thumbnail and text, so a click anywhere flips it (a real control with the
        // switch's role, value and keyboard focus), not a gesture laid over a second control.
        Toggle(isOn: $isOn) {
            HStack(alignment: .center, spacing: 14) {
                ChromiumPowerupThumb(feature: feature, monochrome: monochrome)
                VStack(alignment: .leading, spacing: 4) {
                    Text(feature.title).font(.system(size: 13.5, weight: .semibold))
                    Text(feature.detail).font(PanelKitType.rowDetail).foregroundStyle(PanelInk.secondary(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(PanelKitSwitchStyle(fillsRow: true))
        .accessibilityLabel(feature.title)
        .accessibilityHint(feature.detail)
        .padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 12)
    }
}

/// The provider, endpoint, model name and API key. Endpoint and model are committed on Return or Set so a half-typed address
/// is never saved. The provider is derived from the stored endpoint; the key lives only in the Keychain, never in settings.
private struct ChromiumLocalModelFields: View {
    @ObservedObject var model: ChromiumSettingsModel
    @StateObject private var endpoint = ChromiumTextDraft()
    @StateObject private var name = ChromiumTextDraft()
    @StateObject private var apiKey = ChromiumTextDraft()
    @StateObject private var pickedCustom = ChromiumFlag()
    @StateObject private var keySaved = ChromiumFlag()

    private var provider: AssistantProvider { pickedCustom.value ? .custom : AssistantProvider.detect(model.values.assistantEndpoint) }
    private var providerBinding: Binding<AssistantProvider> {
        Binding(get: { provider }, set: { choose($0) })
    }
    // While Custom is picked with no endpoint stored yet, the stored provider's account must not receive the custom key.
    private var keyAccount: String? { pickedCustom.value ? nil : AssistantTarget.parse(model.values.assistantEndpoint).successValue?.keyAccount }

    var body: some View {
        VStack(spacing: 0) {
            PanelItemRow(title: "Provider", symbol: "sparkles") {
                Picker("Provider", selection: providerBinding) {
                    ForEach(AssistantProvider.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 220).accessibilityLabel("AI provider")
            }
            PanelGroupDivider()
            if provider == .local || provider == .custom { localServerRow; PanelGroupDivider() }
            modelRow
            if provider != .local { PanelGroupDivider(); keyRow; PanelGroupDivider(); keyNote }
        }
        .onAppear {
            endpoint.text = (provider == .local || provider == .custom) && !pickedCustom.value ? model.values.assistantEndpoint : ""
            name.text = model.values.assistantModel
            refreshKeySaved()
        }
    }

    private var keyNote: some View {
        Text("Your key is stored in the macOS Keychain and sent only to the provider you choose.")
            .font(PanelKitType.rowDetail).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 10)
    }

    private var keyRow: some View {
        PanelItemRow(title: "API key", subtitle: keySaved.value ? "A key is saved in the Keychain." : "No key saved.", symbol: "key") {
            HStack(spacing: 8) {
                SecureField("Paste API key", text: $apiKey.text).textFieldStyle(.roundedBorder).frame(width: 160)
                    .accessibilityLabel("API key")
                Button("Save") { saveKey() }.buttonStyle(PanelActionStyle(kind: .secondary))
                    .disabled(keyAccount == nil || apiKey.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Remove") { removeKey() }.buttonStyle(PanelActionStyle(kind: .secondary))
                    .disabled(keyAccount == nil || !keySaved.value)
            }
        }
    }

    private var modelRow: some View {
        PanelItemRow(title: provider == .local ? "Installed model" : "Model", symbol: "cpu", problem: modelProblem) {
            HStack(spacing: 8) {
                PanelTextField(placeholder: provider.defaultModel.isEmpty ? "model name" : provider.defaultModel, text: $name.text, label: "Model name", monospaced: true).frame(width: 220)
                    .onSubmit { if canSetModel { setModel() } }
                Button("Set") { setModel() }.buttonStyle(PanelActionStyle(kind: .secondary))
                    .disabled(!canSetModel).accessibilityLabel("Set model")
            }
        }
    }

    private func choose(_ next: AssistantProvider) {
        pickedCustom.value = next == .custom
        keySaved.value = false
        apiKey.text = ""
        if next == .custom { endpoint.text = ""; return }
        let address = next.baseURL ?? AssistantDefaults.endpoint
        model.update { $0.assistantEndpoint = address; $0.assistantModel = next.defaultModel }
        endpoint.text = model.values.assistantEndpoint
        name.text = model.values.assistantModel
        refreshKeySaved()
    }

    /// Looks up whether a key is saved on a background queue; Keychain calls can block for a moment.
    private func refreshKeySaved() {
        let account = keyAccount
        nonisolated(unsafe) let flag = keySaved
        DispatchQueue.global(qos: .userInitiated).async {
            let saved = account.map(Keychain.contains) ?? false
            DispatchQueue.main.async { flag.value = saved }
        }
    }

    private func saveKey() {
        guard let account = keyAccount else { return }
        let key = apiKey.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if Keychain.write(key, for: account) { apiKey.text = ""; keySaved.value = true; model.toasts.show("API key saved") }
        else { model.toasts.show("The Keychain refused the key") }
    }

    private func removeKey() {
        guard let account = keyAccount else { return }
        if Keychain.write(nil, for: account) { keySaved.value = false; model.toasts.show("API key removed") }
    }

    @ViewBuilder private var localServerRow: some View {
        VStack(spacing: 0) {
            PanelItemRow(title: provider == .custom ? "API URL" : "Local server", symbol: "server.rack", problem: endpointProblem) {
                HStack(spacing: 8) {
                    PanelTextField(placeholder: provider == .custom ? "https://api.example.com/v1" : "http://127.0.0.1:11434", text: $endpoint.text, label: "Model server", monospaced: true).frame(width: 220)
                        .onSubmit { if canSetEndpoint { setEndpoint() } }
                    Button("Set") { setEndpoint() }.buttonStyle(PanelActionStyle(kind: .secondary))
                        .disabled(!canSetEndpoint).accessibilityLabel("Set local server")
                }
            }
        }
    }

    private var endpointProblem: String? { ChromiumLocalModelRules.problem(ChromiumAssistantRules.endpoint(endpoint.text)) }
    private var modelProblem: String? { ChromiumLocalModelRules.problem(ChromiumAssistantRules.model(name.text)) }
    private var canSetEndpoint: Bool {
        ChromiumLocalModelRules.canSet(ChromiumAssistantRules.endpoint(endpoint.text), committed: model.values.assistantEndpoint)
    }
    private var canSetModel: Bool {
        ChromiumLocalModelRules.canSet(ChromiumAssistantRules.model(name.text), committed: model.values.assistantModel)
    }

    private func setEndpoint() {
        guard case .success(let value) = ChromiumAssistantRules.endpoint(endpoint.text) else { return }
        model.error = nil
        model.update { $0.assistantEndpoint = value }
        if model.error != nil { return }  // keep what the user typed
        endpoint.text = model.values.assistantEndpoint
        pickedCustom.value = false
        refreshKeySaved()
        if model.error == nil { model.toasts.show("Server set") }
    }

    private func setModel() {
        guard case .success(let value) = ChromiumAssistantRules.model(name.text) else { return }
        model.update { $0.assistantModel = value }
        name.text = model.values.assistantModel
        if model.error == nil { model.toasts.show("Model set") }
    }
}

/// A boolean the pane can flip from a view, in the `@StateObject` style the build uses instead of `@State`.
@MainActor
final class ChromiumFlag: ObservableObject {
    @Published var value = false
}

private extension Result {
    var successValue: Success? { if case .success(let value) = self { return value } else { return nil } }
}

/// When a Set button applies, pure: the draft parses and differs from what is stored.
enum ChromiumLocalModelRules {
    static func problem(_ parsed: Result<String, FailureReason>) -> String? {
        if case .failure(let reason) = parsed { return reason.description }
        return nil
    }

    static func canSet(_ parsed: Result<String, FailureReason>, committed: String) -> Bool {
        if case .success(let value) = parsed { return value != committed }
        return false
    }
}
