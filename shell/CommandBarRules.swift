import Foundation

// Command bar rules that need no view: which ranked results belong to the typed text, and how the field splits
// the typed text from an inline completion. Pure so the layout suite can check them. No @State; macOS 13.

/// The layout's ranked results, tagged with the exact text they were ranked for.
struct ChromiumPaletteResults: Decodable {
    var query: String
    var items: [ChromiumPaletteItem]
}

enum ChromiumCommandBarRules {
    /// Results are shown only for the text now in the field; a reply for earlier text is stale and dropped.
    static func accepts(resultsQuery: String, typed: String) -> Bool { resultsQuery == typed }

    /// The inline completion to draw: only while the shown results were ranked for the typed text.
    static func completionSuffix(_ suffix: String?, resultsQuery: String?, typed: String) -> String? {
        guard let suffix, !suffix.isEmpty, resultsQuery == typed else { return nil }
        return suffix
    }

    /// With nothing typed the engine lists the first extension commands before everything else, so an extension's many
    /// commands fill the screen. The list is the engine's own (built-in commands, Favorites, open tabs, Spaces) with the
    /// extensions' commands after it; once text is typed the engine's ranking decides.
    static func emptyQueryResults(_ sources: PaletteSources) -> [PaletteResult] {
        var base = sources
        base.extensionCommands = []
        let isExtension: (PaletteResult) -> Bool = { if case .performExtension = $0.action { return true }; return false }
        return Palette.results(for: "", sources: base) + Palette.results(for: "", sources: sources).filter(isExtension)
    }
}

extension ChromiumSidebarModel {
    /// Takes a ranked result list unless it was ranked for text other than the field's now. True when shown.
    @discardableResult
    func acceptPalette(_ results: ChromiumPaletteResults) -> Bool {
        guard ChromiumCommandBarRules.accepts(resultsQuery: results.query, typed: paletteQuery) else { return false }
        paletteResultsQuery = results.query
        palette = results.items
        paletteSelection = min(paletteSelection, max(0, results.items.count - 1))
        return true
    }
}
