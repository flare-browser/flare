import Foundation

// Site Styles: user-written CSS (and, when the user turns it on, JavaScript) applied to every page of one exact web origin.
// This file is pure value logic (origin matching, validation, the versioned document, and the page script text).
// Nothing here touches WebKit; BoostModel owns installation into web views.

/// Why a Site Style action was refused. Every case carries text that can be shown to the user as is.
enum BoostError: Error, Equatable, CustomStringConvertible {
    case invalidName(String)
    case invalidOrigin(String)
    case invalidCSS(String)
    case invalidScript(String)
    case cssTooLarge(bytes: Int, limit: Int)
    case tooManyBoosts(limit: Int)
    case storageFull(limit: Int)
    case notFound
    case saveFailed(String)

    var description: String {
        switch self {
        case .invalidName(let reason), .invalidOrigin(let reason), .invalidCSS(let reason), .invalidScript(let reason): return reason
        case .cssTooLarge(let bytes, let limit):
            return "This CSS is \(Self.size(bytes)); a single Site Style can hold up to \(Self.size(limit)). Nothing was cut off."
        case .tooManyBoosts(let limit): return "Flare keeps at most \(limit) Site Styles. Delete one first."
        case .storageFull(let limit): return "All Site Styles together can hold up to \(Self.size(limit)) of CSS. Shorten or delete one first."
        case .notFound: return "That Site Style no longer exists."
        case .saveFailed(let reason): return "Couldn't save your Site Styles: \(reason)"
        }
    }

    private static func size(_ bytes: Int) -> String { bytes >= 1024 ? "\(bytes / 1024) KB" : "\(bytes) bytes" }
}

enum BoostLimits {
    static let maxNameLength = 80
    static let maxCSSBytes = 256 * 1024
    static let maxBoosts = 200
    /// Every enabled Site Style is embedded in the script each page load runs, so the total is bounded too.
    static let maxTotalCSSBytes = 2 * 1024 * 1024
}


struct Boost: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    /// Canonical `WebOrigin` text.
    var origin: String
    var css: String
    var enabled: Bool
    /// JavaScript run once per page load on this origin's main frame, in Flare's isolated Site Style world (page DOM, not the
    /// page's own variables). Stored even while `runsScript` is off so turning it off never loses code.
    var js: String = ""
    /// The user's explicit switch for `js`; off by default and independent of `enabled`.
    var runsScript: Bool = false

    init(id: UUID, name: String, origin: String, css: String, enabled: Bool, js: String = "", runsScript: Bool = false) {
        self.id = id; self.name = name; self.origin = origin; self.css = css; self.enabled = enabled
        self.js = js; self.runsScript = runsScript
    }

    private enum CodingKeys: String, CodingKey { case id, name, origin, css, enabled, js, runsScript }

    /// Files from before JavaScript Site Styles have neither key; they read as CSS-only Site Styles.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  origin: try c.decode(String.self, forKey: .origin), css: try c.decode(String.self, forKey: .css),
                  enabled: try c.decode(Bool.self, forKey: .enabled),
                  js: try c.decodeIfPresent(String.self, forKey: .js) ?? "",
                  runsScript: try c.decodeIfPresent(Bool.self, forKey: .runsScript) ?? false)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(origin, forKey: .origin)
        try c.encode(css, forKey: .css); try c.encode(enabled, forKey: .enabled)
        if !js.isEmpty { try c.encode(js, forKey: .js) }
        if runsScript { try c.encode(runsScript, forKey: .runsScript) }
    }

    /// css that would change nothing is never sent to pages.
    var appliesStyle: Bool { enabled && !css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var appliesScript: Bool { enabled && runsScript && !js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// What counts against the storage limits.
    var codeBytes: Int { css.utf8.count + js.utf8.count }
}

/// What the editor holds before it becomes a Site Style. Text is kept exactly as typed until validated.
struct BoostDraft: Equatable {
    var name = ""
    var origin = ""
    var css = ""
    var enabled = true
    var js = ""
    var runsScript = false

    init(name: String = "", origin: String = "", css: String = "", enabled: Bool = true, js: String = "", runsScript: Bool = false) {
        self.name = name; self.origin = origin; self.css = css; self.enabled = enabled; self.js = js; self.runsScript = runsScript
    }

    init(_ boost: Boost) {
        self.init(name: boost.name, origin: boost.origin, css: boost.css, enabled: boost.enabled, js: boost.js, runsScript: boost.runsScript)
    }
}

struct BoostDocument: VersionedDocument {
    static let fileName = "boosts.json"
    static let currentVersion = 1

    var version = BoostDocument.currentVersion
    var boosts: [Boost] = []

    // MARK: Validation

    static func cleanName(_ name: String) -> Result<String, BoostError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.invalidName("Give the Site Style a name.")) }
        guard trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return .failure(.invalidName("The name can't contain line breaks or control characters."))
        }
        guard trimmed.count <= BoostLimits.maxNameLength else {
            return .failure(.invalidName("The name can be at most \(BoostLimits.maxNameLength) characters."))
        }
        return .success(trimmed)
    }

    static func checkCSS(_ css: String) -> BoostError? {
        if css.unicodeScalars.contains("\u{0}") { return .invalidCSS("The CSS can't contain NUL characters.") }
        let bytes = css.utf8.count
        return bytes > BoostLimits.maxCSSBytes ? .cssTooLarge(bytes: bytes, limit: BoostLimits.maxCSSBytes) : nil
    }

    /// Size and NUL checks only; whether the code parses is checked by the engine (`BoostModel`), which owns JavaScript.
    static func checkJS(_ js: String) -> BoostError? {
        if js.unicodeScalars.contains("\u{0}") { return .invalidScript("The JavaScript can't contain NUL characters.") }
        let bytes = js.utf8.count
        return bytes > BoostLimits.maxCSSBytes ? .invalidScript("This JavaScript is \(bytes / 1024) KB; a single Site Style can hold up to \(BoostLimits.maxCSSBytes / 1024) KB. Nothing was cut off.") : nil
    }

    static func makeBoost(_ draft: BoostDraft, id: UUID) -> Result<Boost, BoostError> {
        switch cleanName(draft.name) {
        case .failure(let error): return .failure(error)
        case .success(let name):
            switch WebOrigin.parse(draft.origin) {
            case .failure(let error): return .failure(.invalidOrigin(error.description))
            case .success(let origin):
                if let error = checkCSS(draft.css) ?? checkJS(draft.js) { return .failure(error) }
                return .success(Boost(id: id, name: name, origin: origin.description, css: draft.css, enabled: draft.enabled,
                                      js: draft.js, runsScript: draft.runsScript))
            }
        }
    }

    // MARK: Edits (pure: the caller adopts the returned document only after it is saved)

    func adding(_ draft: BoostDraft, id: UUID = UUID()) -> Result<(BoostDocument, Boost), BoostError> {
        guard boosts.count < BoostLimits.maxBoosts else { return .failure(.tooManyBoosts(limit: BoostLimits.maxBoosts)) }
        return Self.makeBoost(draft, id: id).flatMap { boost in
            guard totalCSSBytes + boost.codeBytes <= BoostLimits.maxTotalCSSBytes else {
                return .failure(.storageFull(limit: BoostLimits.maxTotalCSSBytes))
            }
            var next = self
            next.boosts.append(boost)
            return .success((next, boost))
        }
    }

    func replacing(_ id: UUID, with draft: BoostDraft) -> Result<(BoostDocument, Boost), BoostError> {
        guard let index = boosts.firstIndex(where: { $0.id == id }) else { return .failure(.notFound) }
        return Self.makeBoost(draft, id: id).flatMap { boost in
            guard totalCSSBytes - boosts[index].codeBytes + boost.codeBytes <= BoostLimits.maxTotalCSSBytes else {
                return .failure(.storageFull(limit: BoostLimits.maxTotalCSSBytes))
            }
            var next = self
            next.boosts[index] = boost
            return .success((next, boost))
        }
    }

    func setting(enabled: Bool, for id: UUID) -> Result<(BoostDocument, Boost), BoostError> {
        guard let index = boosts.firstIndex(where: { $0.id == id }) else { return .failure(.notFound) }
        var next = self
        next.boosts[index].enabled = enabled
        return .success((next, next.boosts[index]))
    }

    func removing(_ id: UUID) -> Result<(BoostDocument, Boost), BoostError> {
        guard let index = boosts.firstIndex(where: { $0.id == id }) else { return .failure(.notFound) }
        var next = self
        let removed = next.boosts.remove(at: index)
        return .success((next, removed))
    }

    /// CSS and JavaScript together.
    var totalCSSBytes: Int { boosts.reduce(0) { $0 + $1.codeBytes } }

    func boosts(for origin: WebOrigin?) -> [Boost] {
        guard let origin else { return [] }
        let key = origin.description
        return boosts.filter { $0.origin == key }
    }

    /// Re-validates every field. A Site Style that can't be used safely is dropped; `DocumentStore.save` keeps a copy of
    /// the original file before it writes a document that differs from what was read.
    func sanitized() -> BoostDocument {
        var ids = Set<UUID>()
        var total = 0
        var kept: [Boost] = []
        for boost in boosts where kept.count < BoostLimits.maxBoosts && ids.insert(boost.id).inserted {
            guard case .success(let valid) = Self.makeBoost(BoostDraft(boost), id: boost.id),
                  total + valid.codeBytes <= BoostLimits.maxTotalCSSBytes else { continue }
            total += valid.codeBytes
            kept.append(valid)
        }
        return BoostDocument(boosts: kept)
    }
}

/// Builds the one script both the document-end user script and live updates run.
///
/// The script is the only interpreter of page state: it reads `location.origin` itself, so a script generated for a
/// page that has since navigated elsewhere removes its own styles and applies nothing. CSS and ids reach the page
/// only inside a JSON literal; they are never concatenated into code or markup. It runs in an isolated content
/// world, so the page cannot see or call it, and it removes exactly the `<style>` nodes it created. It also runs in
/// subframes, each matching its own origin. When a page removes one of Flare's `<style>` nodes (single-page apps that
/// rebuild `<head>`), an observer puts it back, up to `maxRestores` times per document so Flare never fights a page
/// without end.
enum BoostScript {
    struct Entry: Encodable, Equatable {
        let id: String
        let css: String
    }

    /// Identifies Flare's own user script among a controller's scripts.
    static let marker = "/*flare.boosts.owned*/"
    /// `Boost` ids are UUIDs; the live preview uses this id.
    static let previewID = "preview"
    static let maxRestores = 100

    struct Report: Decodable, Equatable {
        let origin: String
        let ids: [String]
        /// Entries the page refused (for example a policy that also forbids constructed style sheets).
        let blocked: [String]
    }

    /// `table` maps a canonical origin to the styles to apply on exactly that origin; an empty table only removes.
    static func source(table: [String: [Entry]]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(table)) ?? Data("{}".utf8)
        let json = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return """
        \(marker)
        (function () {
          "use strict";
          var table = \(json);
          var NS = "http://www.w3.org/1999/xhtml";
          var state = globalThis.__flareBoosts || (globalThis.__flareBoosts = {});
          if (state.observer) { state.observer.disconnect(); state.observer = null; }
          if (state.timer) { clearInterval(state.timer); state.timer = null; }
          state.restores = state.restores || 0;
          state.nodes = state.nodes || [];
          state.sheets = state.sheets || [];
          state.nodes.forEach(function (node) { if (node.parentNode) node.parentNode.removeChild(node); });
          state.nodes = [];
          if (state.sheets.length && "adoptedStyleSheets" in document) {
            var owned = state.sheets;
            document.adoptedStyleSheets = Array.prototype.filter.call(document.adoptedStyleSheets, function (sheet) { return owned.indexOf(sheet) < 0; });
          }
          state.sheets = [];
          var origin = String(location.origin);
          var ids = [];
          var blocked = [];
          var root = document.documentElement;
          var entries = Object.prototype.hasOwnProperty.call(table, origin) ? table[origin] : [];
          if (root && /^https?:$/.test(location.protocol)) {
            var parent = document.head || root;
            entries.forEach(function (entry) {
              var style = document.createElementNS(NS, "style");
              style.setAttribute("data-flare-boost", entry.id);
              style.textContent = entry.css;
              parent.appendChild(style);
              if (style.sheet) { state.nodes.push(style); ids.push(entry.id); return; }
              // A page policy such as style-src can refuse inline <style>; a constructed sheet is not subject to it.
              parent.removeChild(style);
              try {
                var sheet = new CSSStyleSheet();
                sheet.replaceSync(entry.css);
                document.adoptedStyleSheets = Array.prototype.concat.call(Array.prototype.slice.call(document.adoptedStyleSheets), [sheet]);
                state.sheets.push(sheet);
                ids.push(entry.id);
              } catch (error) { blocked.push(entry.id); }
            });
          }
          function restore() {
            if (state.restores >= \(maxRestores)) {
              if (state.observer) { state.observer.disconnect(); state.observer = null; }
              if (state.timer) { clearInterval(state.timer); state.timer = null; }
              return;
            }
            state.nodes.forEach(function (node) {
              if (node.isConnected || state.restores >= \(maxRestores)) return;
              state.restores += 1;
              (document.head || document.documentElement).appendChild(node);
            });
            if (state.sheets.length && "adoptedStyleSheets" in document) {
              var current = Array.prototype.slice.call(document.adoptedStyleSheets);
              state.sheets.forEach(function (sheet) {
                if (current.indexOf(sheet) >= 0 || state.restores >= \(maxRestores)) return;
                state.restores += 1; current.push(sheet);
              });
              // Avoid invoking the setter when nothing changed.
              if (current.length !== document.adoptedStyleSheets.length) document.adoptedStyleSheets = current;
            }
          }
          if ((state.nodes.length || state.sheets.length) && root && typeof MutationObserver === "function") {
            state.observer = new MutationObserver(restore);
            state.observer.observe(root, { childList: true, subtree: true });
          }
          // Constructed stylesheet assignment has no DOM mutation event. Poll only the fallback,
          // once a second, and stop after the same bounded restore budget or the next update.
          if (state.sheets.length) state.timer = setInterval(restore, 1000);
          return JSON.stringify({ origin: origin, ids: ids, blocked: blocked });
        })();
        """
    }
}

/// The user script for one JavaScript Site Style. The origin test is the first statement and throws, so nothing the user
/// wrote can run on another origin: no text placed after it can undo a statement that already ended the script.
/// The user's code follows inside `try`, so a runtime error is reported with the Site Style's id rather than lost.
enum BoostCodeScript {
    static let marker = "/*flare.boosts.code*/"
    static let errorHandler = "flareBoostError"
    /// The message thrown on other origins; the script's own skip, not a failure.
    static let skip = "flare.boost.skip"

    struct Failure: Decodable, Equatable {
        let id: String
        let message: String
    }

    static func source(for boost: Boost) -> String {
        let origin = jsonString(boost.origin), id = jsonString(boost.id.uuidString)
        return """
        \(marker)
        if (String(location.origin) !== \(origin) || !/^https?:$/.test(location.protocol)) { throw new Error("\(skip)"); }
        try {
        \(boost.js)
        } catch (error) {
          try { window.webkit.messageHandlers.\(errorHandler).postMessage({ id: \(id), message: String(error && error.message || error) }); } catch (ignored) {}
        }
        """
    }

    /// The wrapped body as the engine checks it for syntax: if this parses, the installed script parses.
    static func syntaxProbe(_ js: String) -> String { "try {\n\(js)\n} catch (error) {}" }

    private static func jsonString(_ text: String) -> String {
        let data = (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}

/// A Site Style shared as a file (`.flareboost`): name, site, CSS and any JavaScript, nothing else. A received Site Style is
/// always a new Site Style (fresh identity) and never runs JavaScript until the receiver turns it on after reading it.
enum BoostTransfer {
    static let formatName = "flare-boost"  // legacy file format id, kept: Site Style files already shared carry it
    static let currentVersion = 1
    static let fileExtension = "flareboost"
    static let maxFileBytes = 2 * BoostLimits.maxCSSBytes + 64 * 1024

    struct File: Codable, Equatable {
        var format: String
        var version: Int
        var name: String
        var origin: String
        var css: String
        var js: String?
    }

    struct Received: Equatable {
        var draft: BoostDraft
        /// The file carries JavaScript; it arrives switched off.
        var hasScript: Bool
    }

    static func export(_ boost: Boost) throws -> Data {
        let file = File(format: formatName, version: currentVersion, name: boost.name, origin: boost.origin, css: boost.css,
                        js: boost.js.isEmpty ? nil : boost.js)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(file)
    }

    static func suggestedFileName(for boost: Boost) -> String {
        let base = boost.name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        return "\(base.isEmpty ? "Site Style" : String(base.prefix(80))).\(fileExtension)"
    }

    /// Reads a shared Site Style. Everything is validated the way the editor validates input; JavaScript is kept but off.
    static func read(_ data: Data) -> Result<Received, BoostError> {
        guard data.count <= maxFileBytes else { return .failure(.invalidCSS("That file is too large to be a Site Style.")) }
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.format == formatName else {
            return .failure(.invalidCSS("That isn't a Flare Site Style file."))
        }
        guard file.version == currentVersion else {
            return .failure(.invalidCSS("This Site Style file uses format version \(file.version); this Flare reads version \(currentVersion)."))
        }
        let draft = BoostDraft(name: file.name, origin: file.origin, css: file.css, enabled: true, js: file.js ?? "", runsScript: false)
        return BoostDocument.makeBoost(draft, id: UUID()).map { boost in
            Received(draft: BoostDraft(boost), hasScript: !boost.js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
