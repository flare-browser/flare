import Foundation

/// The JavaScript of one Site Style as Chromium runs it. With the patched engine (cef-patches 0020) it is registered once per page through
/// `flare_add_document_start_script_for_all_frames` and runs in an isolated world at document start (the document element exists, nothing
/// else does), before the document's own scripts, in the main frame and in same-site and cross-site frames, so the page's
/// Content-Security-Policy does not apply to it. The DevTools registration (`Page.addScriptToEvaluateOnNewDocument`, isolated world
/// `world`) remains for the document that is already open and as the route when the engine export is missing; it runs before the
/// document element exists, so a script that needs `document.documentElement` fails there. Pure value logic; native code only registers the text this returns.
enum BoostDocumentStart {
    /// The isolated world every Site Style script runs in. The page cannot see its variables.
    static let world = "flare-boost"
    /// Scripts the layout owner will hand out at once, so a corrupt store cannot grow the registration without bound.
    static let maxScripts = 64

    struct Script: Encodable, Equatable {
        let id: String
        let source: String
    }

    /// One registration is global (it runs in every frame of every page), so the guard compares the frame's own
    /// `location` with the Site Style's site and returns before anything else happens. The user's text never appears as
    /// code: it is a JSON string run by an indirect eval inside `try`, so unbalanced braces, comments, `</script>` or
    /// a missing final newline cannot reach the guard or the error report.
    static func source(for boost: Boost) -> String {
        """
        /*flare.boosts.document-start*/
        (function () {
          if (String(location.origin) !== \(literal(boost.origin)) || !/^https?:$/.test(location.protocol)) return;
          var mark = \(literal(guardMark(for: boost)));
          try { if (performance.getEntriesByName(mark, "mark").length) return; } catch (ignored) {}
          try {
            (0, eval)(\(literal(boost.js)));
            try { performance.mark(mark); } catch (ignored) {}
          } catch (error) { try { console.error("Flare Site Style " + \(literal(boost.name)) + ":", error); } catch (ignored) {} }
        })();
        """
    }

    /// A document the DevTools registration reaches may also be reached by the engine's all-frames registration (cef-patches
    /// 0020), in a different isolated world, so a world-local flag cannot stop the second run. A performance mark is state of the
    /// document itself, shared by every world, so the first script of a document that completes leaves it and the second returns. The mark
    /// is left only after the Site Style's JavaScript finished: the DevTools route can run before the document element exists, and a run that
    /// failed there (a Site Style that needs the DOM) must not stop the engine route from running it when the document element is there.
    /// The mark names the Site Style and a digest of its JavaScript, so an edited Site Style still runs once in a document that ran the old text.
    static func guardMark(for boost: Boost) -> String { "flare-boost:\(boost.id.uuidString):\(digest(boost.js))" }

    /// FNV-1a, 64 bits, of the UTF-8 text: a stable marker, not a security boundary.
    static func digest(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return String(hash, radix: 16)
    }

    /// Site Styles whose JavaScript runs: the global switch on, the Site Style on, its JavaScript switched on and not empty.
    static func scripts(in document: BoostDocument, boostsEnabled: Bool) -> [Script] {
        guard boostsEnabled else { return [] }
        return document.boosts.filter(\.appliesScript).prefix(maxScripts).map { Script(id: $0.id.uuidString, source: source(for: $0)) }
    }

    /// A JSON string literal that is also valid inside any script or markup context.
    static func literal(_ text: String) -> String {
        let data = (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            .replacingOccurrences(of: "</", with: "<\\/").replacingOccurrences(of: "<!--", with: "<\\!--")
    }
}
