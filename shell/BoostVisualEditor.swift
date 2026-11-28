import AppKit
import SwiftUI

/// Chromium uses the shared style values, CSS composition and native color well.
/// Controls edit a local draft; the existing saveBoost boundary owns validation and persistence.
/// Drawn with the themed panel kit (PanelKit.swift) over the active Space's theme: kit groups, a pill picker for Case and the
/// theme accent on the sliders and the chosen font; red only for removing a hidden selector.
struct ChromiumBoostVisualEditor: View {
    @ObservedObject var model: ChromiumBoostsModel
    let save: () -> Void

    /// Sheet size: inside the smallest Site Styles window (640 x 600), wide enough for the five-column font grid.
    static let size = CGSize(width: 460, height: 580)

    private var style: BoostStyle { model.editor?.composition.style ?? BoostStyle() }
    private func field(_ key: WritableKeyPath<ChromiumBoostDraft, String>) -> Binding<String> {
        Binding(get: { model.editor?[keyPath: key] ?? "" }, set: { model.editor?[keyPath: key] = $0 })
    }
    private func update(_ change: (inout BoostStyle) -> Void) { model.editor?.updateStyle(change) }
    private func color(_ value: BoostColor) -> Color {
        Color(.sRGB, red: Double(value.red) / 255, green: Double(value.green) / 255, blue: Double(value.blue) / 255)
    }
    private func colorBinding(_ key: WritableKeyPath<BoostStyle, BoostColor?>, fallback: Color) -> Binding<Color> {
        Binding(get: { style[keyPath: key].map(color) ?? fallback }, set: { chosen in
            guard let rgb = NSColor(chosen).usingColorSpace(.sRGB) else { return }
            func byte(_ value: CGFloat) -> UInt8 { UInt8(max(0, min(255, (value * 255).rounded()))) }
            let value = BoostColor(red: byte(rgb.redComponent), green: byte(rgb.greenComponent), blue: byte(rgb.blueComponent))
            update { $0[keyPath: key] = value }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
                    siteGroup
                    colorCanvas
                    PanelGroup(title: "Colors", accessory: {
                        Button("Clear colors") { update { $0.background = nil; $0.text = nil } }
                            .buttonStyle(PanelActionStyle(kind: .plain, compact: true))
                            .disabled(style.background == nil && style.text == nil)
                    }) {
                        slider("Brightness", key: \.brightness, range: BoostStyleLimits.brightness)
                        PanelGroupDivider(tiled: false)
                        slider("Contrast", key: \.contrast, range: BoostStyleLimits.contrast)
                    }
                    fontGroup
                    zapControls
                    codeControls
                    scriptControls
                }
                .padding(.horizontal, PanelKitMetric.gutter).padding(.bottom, PanelKitMetric.gutter)
            }
            footer
        }
        // The sheet fits inside the smallest Site Styles window, and its header and buttons stay put while the controls scroll.
        .panelSpaceThemedRoot()
        .frame(width: Self.size.width, height: Self.size.height)
        .panelAnimation(model.editor?.problem)
        .confirmationDialog("Discard unsaved Site Style changes?", isPresented: $model.confirmsDiscard) {
            Button("Discard Changes", role: .destructive) { model.editor = nil }
            Button("Keep Editing", role: .cancel) { }
        }
    }

    /// A sheet has no title bar, so the kit's title row is drawn here without the traffic-light inset.
    private var header: some View {
        HStack(spacing: 12) {
            PanelTile(symbol: "paintbrush.pointed", size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.editor?.boost == nil ? "New Site Style" : "Edit Site Style").font(PanelKitType.title).accessibilityAddTraits(.isHeader)
                PanelHelpText("Restyle a site with a few controls.")
            }
            Spacer(minLength: 12)
            Button { model.editor?.reset() } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(PanelActionStyle(kind: .plain))
                .help("Discard unsaved changes").accessibilityLabel("Reset Site Style")
                .disabled(model.editor?.isDirty != true)
        }
        .padding(.horizontal, PanelKitMetric.gutter).padding(.top, 18).padding(.bottom, 14)
    }

    private var siteGroup: some View {
        PanelGroup(title: "Site", footer: "Changes apply to this site after Save.") {
            VStack(alignment: .leading, spacing: 10) {
                PanelTextField(placeholder: "Name", text: field(\.name), label: "Site Style name")
                if let fixed = model.editor?.fixedSite {
                    Label(fixed, systemImage: "globe").font(PanelKitType.rowDetail).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    PanelTextField(placeholder: "Site, such as https://example.com", text: field(\.site), label: "Site Style site")
                }
            }.padding(PanelKitMetric.rowPadding)
        }
    }

    private var fontGroup: some View {
        PanelGroup(title: "Font", footer: "Text size scales relative sizes (rem, em, %); fixed pixel sizes stay as they are.") {
            fontGrid.padding(10)
            PanelGroupDivider(tiled: false)
            slider("Text size", key: \.textSize, range: BoostStyleLimits.textSize)
            PanelGroupDivider(tiled: false)
            PanelItemRow(title: "Case") {
                PanelPillPicker(label: "Text case", options: BoostCase.allCases.map { (title: $0.label, value: $0) },
                                selection: Binding(get: { style.textCase }, set: { value in update { $0.textCase = value } }))
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem = model.editor?.problem { PanelNotice(kind: .error, text: problem) }
            HStack(spacing: 8) {
                if model.editor?.isDirty == true { PanelTag(text: "Unsaved changes") }
                Spacer()
                Button("Cancel") {
                    // Escape (this button's shortcut) during a pick ends the pick only; the editor stays open.
                    if model.picking { ChromiumBoostsPanel.togglePick(); return }
                    if model.editor?.isDirty == true { model.confirmsDiscard = true }
                    else { model.editor = nil }
                }.buttonStyle(PanelActionStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button("Save") { save() }.buttonStyle(PanelActionStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, PanelKitMetric.gutter).padding(.vertical, 14)
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).accessibilityHidden(true) }
    }

    /// A hairline outside the colour well's white rim, so the well reads on a white canvas too (the well itself is shared).
    private var wellRing: some View {
        Circle().strokeBorder(Color.black.opacity(0.22), lineWidth: 0.5).padding(2).allowsHitTesting(false).accessibilityHidden(true)
    }

    private var colorCanvas: some View {
        let shape = RoundedRectangle(cornerRadius: PanelKitMetric.cardRadius, style: .continuous)
        return ZStack {
            shape.fill(style.background.map(color) ?? Color(nsColor: .textBackgroundColor))
            VStack(spacing: PanelSpace.s) {
                Text("Make it yours").font(.system(size: 26, weight: .semibold))
                Text("A fresh look for this site").font(.callout)
            }.foregroundStyle(style.text.map(color) ?? .primary)
            HStack(alignment: .bottom) {
                VStack(spacing: 2) {
                    BoostColorNode(color: colorBinding(\.background, fallback: .white), label: "Background color")
                        .frame(width: 52, height: 52).overlay(wellRing)
                    Text("Background").font(.caption2).foregroundStyle(style.text.map(color) ?? .primary)
                }
                Spacer()
                VStack(spacing: 2) {
                    BoostColorNode(color: colorBinding(\.text, fallback: .black), label: "Text color")
                        .frame(width: 52, height: 52).overlay(wellRing)
                    Text("Text").font(.caption2).foregroundStyle(style.text.map(color) ?? .primary)
                }
            }.padding(PanelSpace.m).frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: 190)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .accessibilityElement(children: .contain).accessibilityLabel("Site Style color canvas")
    }

    private func slider(_ label: String, key: WritableKeyPath<BoostStyle, Int>, range: ClosedRange<Int>) -> some View {
        VStack(spacing: PanelSpace.s) {
            HStack(spacing: PanelSpace.s) {
                Text(label).font(PanelKitType.rowTitle)
                Spacer()
                Text("\(style[keyPath: key])%").font(PanelKitType.rowDetail.monospacedDigit()).foregroundStyle(.secondary)
                Button("Reset") { update { $0[keyPath: key] = 100 } }.buttonStyle(PanelActionStyle(kind: .plain, compact: true))
                    .disabled(style[keyPath: key] == 100).accessibilityLabel("Reset \(label.lowercased())")
            }
            Slider(value: Binding(get: { Double(style[keyPath: key]) }, set: { value in update { $0[keyPath: key] = Int(value.rounded()) } }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: 1).accessibilityLabel(label)
        }
        // The kit root tints the native slider with the Space accent.
        .padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 10)
    }

    private var fontGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
            ForEach(BoostFont.allCases, id: \.self) { font in
                BoostFontSwatch(font: font, selected: style.font == font) { update { $0.font = style.font == font ? nil : font } }
            }
        }
    }

    private var zapControls: some View {
        PanelGroup(title: "Zap", footer: "Hide elements with CSS selectors, such as .ad-banner or #cookie-notice.", accessory: {
            if ChromiumBoostsPanel.canPick || model.picking {
                Button(model.picking ? "Stop Picking" : "Pick on Page") { ChromiumBoostsPanel.togglePick() }
                    .buttonStyle(PanelActionStyle(compact: true))
                    .accessibilityLabel(model.picking ? "Stop picking an element" : "Pick an element on the page")
            }
            Button("Undo") { model.editor?.undoLastZap() }.buttonStyle(PanelActionStyle(compact: true))
                .disabled(model.editor?.lastAdded.isEmpty != false)
        }) {
            VStack(alignment: .leading, spacing: PanelSpace.s) {
                if model.picking {
                    PanelNotice(kind: .info, text: "Click the element to hide on the page. Press Escape there to stop.")
                }
                HStack(spacing: PanelSpace.s) {
                    PanelTextField(placeholder: "CSS selector", text: field(\.selectorInput), label: "CSS selector", monospaced: true)
                        .onSubmit { model.editor?.addSelectors() }
                    Button("Add") { model.editor?.addSelectors() }.buttonStyle(PanelActionStyle(kind: .secondary))
                        .disabled(model.editor?.selectorInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                }
                if let problem = model.editor?.selectorProblem {
                    Text(problem).font(PanelKitType.help).foregroundStyle(PanelInk.danger).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(PanelKitMetric.rowPadding)
            ForEach(style.hidden, id: \.self) { selector in
                PanelGroupDivider(tiled: false)
                HStack(spacing: 8) {
                    Text(selector).font(PanelType.mono).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button { model.editor?.removeSelector(selector) } label: { Image(systemName: "xmark") }
                        .buttonStyle(PanelActionStyle(kind: .destructive, compact: true)).accessibilityLabel("Stop hiding \(selector)")
                }
                .padding(.horizontal, PanelKitMetric.rowPadding).frame(minHeight: 40)
            }
        }
    }

    /// A code editor in a field box: monospaced, scrolling, with the plain-text guard.
    private func codeEditor(_ text: Binding<String>, label: String) -> some View {
        TextEditor(text: text)
            .font(PanelType.mono).scrollContentBackground(.hidden)
            .frame(height: 150).padding(PanelSpace.xs)
            .panelFieldChrome()
            .accessibilityLabel(label)
            .background(BoostPlainText())
    }

    /// The Site Style's JavaScript. It is saved with the Site Style but runs only while the "JS" switch beside the Site Style in the Site Styles
    /// list is on (the receiver's own consent), at document start in an isolated world, on this Site Style's site only.
    private var scriptControls: some View {
        PanelGroup {
            DisclosureGroup("JavaScript") {
                VStack(alignment: .leading, spacing: PanelSpace.s) {
                    Text("Runs at document start on this site, in an isolated world, only while this Site Style and its JS switch in the Site Styles list are on.")
                        .font(PanelKitType.help).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    codeEditor(Binding(get: { model.editor?.js ?? "" }, set: { model.editor?.js = $0 }), label: "Site Style JavaScript")
                    if model.editor?.js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                        Text("Switch JS on beside this Site Style in the list after saving; it never runs before you do.")
                            .font(PanelKitType.help).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, PanelSpace.s)
            }.padding(PanelKitMetric.rowPadding)
        }
    }

    private var codeControls: some View {
        PanelGroup {
            DisclosureGroup("Code") {
                VStack(alignment: .leading, spacing: PanelSpace.s) {
                    PanelHelpText("Your own CSS follows the rules generated by these controls.")
                    codeEditor(Binding(get: { model.editor?.composition.userCSS ?? "" }, set: { model.editor?.composition.userCSS = $0 }), label: "Site Style CSS")
                    if !style.isEmpty {
                        DisclosureGroup("Generated CSS (read only)") {
                            Text(style.css).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(.top, PanelSpace.s)
            }.padding(PanelKitMetric.rowPadding)
        }
    }
}


/// One font choice: a neutral tile, raised when chosen, with a hairline in the Space accent (never the system accent).
private struct BoostFontSwatch: View {
    let font: BoostFont
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelAccent) private var accent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelKitMetric.controlRadius, style: .continuous)
        Button(action: action) {
            Text("Aa").font(font.sampleFamily.map { Font.custom($0, size: 19) } ?? .system(size: 19))
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(shape.fill(selected ? (scheme == .dark ? Color.white.opacity(0.2) : Color.white) : PanelInk.wash(scheme)))
                .overlay(shape.strokeBorder(selected ? PanelInk.accentText(accent, scheme) : Color.clear, lineWidth: 1.5))
                .shadow(color: .black.opacity(selected ? (scheme == .dark ? 0.3 : 0.1) : 0), radius: 1.5, y: 0.5)
                .contentShape(shape)
        }
        .buttonStyle(.plain).help(font.label).accessibilityLabel(font.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Code fields must keep exactly what is typed: macOS would otherwise turn straight quotes into curly ones (breaking the
/// JavaScript) and replace dashes. SwiftUI's TextEditor owns an NSTextView next to this view; it is found and its
/// substitutions switched off. It retries because SwiftUI may build the text view after this one.
private struct BoostPlainText: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { Self.configure(near: view, attempts: 6) }
    }
    private static func configure(near view: NSView, attempts: Int) {
        if apply(near: view) || attempts <= 1 { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { configure(near: view, attempts: attempts - 1) }
    }
    private static func apply(near view: NSView) -> Bool {
        var ancestor = view.superview
        for _ in 0..<4 {
            guard let current = ancestor else { return false }
            if let textView = firstTextView(in: current) {
                textView.isAutomaticQuoteSubstitutionEnabled = false
                textView.isAutomaticDashSubstitutionEnabled = false
                textView.isAutomaticTextReplacementEnabled = false
                textView.isAutomaticSpellingCorrectionEnabled = false
                textView.isAutomaticLinkDetectionEnabled = false
                textView.isAutomaticDataDetectionEnabled = false
                textView.isContinuousSpellCheckingEnabled = false
                textView.isGrammarCheckingEnabled = false
                textView.isRichText = false
                return true
            }
            ancestor = current.superview
        }
        return false
    }
    private static func firstTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        for child in view.subviews { if let found = firstTextView(in: child) { return found } }
        return nil
    }
}
