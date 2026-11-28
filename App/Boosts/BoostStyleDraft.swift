import Foundation

/// A save-only Chromium draft. The existing core owns managed CSS and selector interpretation.
/// Keeping the original CSS until a composition edit also preserves imported source byte-for-byte.
struct ChromiumBoostDraft: Identifiable {
    let id = UUID()
    let boost: UUID?
    let fixedSite: String?
    let hasScript: Bool
    private let initialName: String
    private let initialSite: String
    private let initialCSS: String
    private let initialJS: String
    private let initialComposition: BoostComposition
    var name: String
    var site: String
    var composition: BoostComposition
    /// The Site Style's JavaScript as edited; saved with the rest, and run only while the Site Style's own JavaScript switch is on.
    var js: String
    var problem: String?
    var selectorInput = ""
    var selectorProblem: String?
    var lastAdded: [String] = []

    init(boost: UUID? = nil, name: String = "My Site Style", site: String = "", css: String = "", js: String = "", hasScript: Bool = false,
         fixedSite: String? = nil) {
        self.boost = boost
        self.fixedSite = fixedSite ?? (boost == nil ? nil : site)
        self.hasScript = hasScript
        self.name = name; self.site = site
        initialName = name; initialSite = site; initialCSS = css
        initialJS = js; self.js = js
        let parts = BoostStyleBlock.split(css)
        initialComposition = parts; composition = parts
    }

    var css: String { composition == initialComposition ? initialCSS : BoostStyleBlock.compose(composition) }
    var saveSite: String { fixedSite ?? site }
    var isDirty: Bool { name != initialName || site != initialSite || composition != initialComposition || js != initialJS }

    mutating func reset() {
        name = initialName; site = initialSite; composition = initialComposition; js = initialJS
        problem = nil; selectorInput = ""; selectorProblem = nil; lastAdded = []
    }

    mutating func updateStyle(_ update: (inout BoostStyle) -> Void) {
        update(&composition.style)
        composition.style = composition.style.normalized()
        problem = nil
    }

    mutating func addSelectors() {
        switch BoostSelector.parse(selectorInput) {
        case .failure(let error): selectorProblem = error.description
        case .success(let selectors):
            let fresh = selectors.filter { !composition.style.hidden.contains($0) }
            guard composition.style.hidden.count + Set(fresh).count <= BoostStyleLimits.maxHidden else {
                selectorProblem = BoostStyleError.tooManySelectors(limit: BoostStyleLimits.maxHidden).description
                return
            }
            updateStyle { style in
                for selector in fresh where !style.hidden.contains(selector) { style.hidden.append(selector) }
            }
            lastAdded = fresh; selectorInput = ""; selectorProblem = nil
        }
    }

    /// A selector proposed by the page picker goes through the same validation as typed input.
    @discardableResult
    mutating func addPicked(_ selector: String) -> Bool {
        selectorInput = selector
        addSelectors()
        let added = selectorProblem == nil
        if !added { selectorInput = "" }
        return added
    }

    mutating func removeSelector(_ selector: String) {
        lastAdded.removeAll { $0 == selector }
        updateStyle { $0.hidden.removeAll { $0 == selector } }
    }

    mutating func undoLastZap() {
        let undone = lastAdded
        lastAdded = []
        updateStyle { $0.hidden.removeAll { undone.contains($0) } }
    }
}
