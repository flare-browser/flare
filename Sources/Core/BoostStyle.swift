import Foundation

// BoostStyle: the visual controls of the Site Style panel (colors, brightness, font, size, case, hidden elements)
// as plain values, and the one place that turns them into CSS and back.
//
// A Site Style still stores a single `css` string. The controls live in a managed block at the top of that string:
//
//     /* flare:style v1 {"background":"#112233",...} */
//     ...rules generated from the settings...
//     /* flare:style end */
//
// followed by the user's own CSS, which is never rewritten. The JSON in the header is the source of truth; the rules
// below it are derived and always regenerated. A block that does not decode, or has no end marker, is not managed:
// it stays in the user's CSS exactly as written. Nothing here runs page JavaScript.

enum BoostStyleError: Error, Equatable, CustomStringConvertible {
    case invalidSelector(String)
    case tooManySelectors(limit: Int)

    var description: String {
        switch self {
        case .invalidSelector(let reason): return reason
        case .tooManySelectors(let limit): return "A Site Style can hide at most \(limit) selectors. Remove one first."
        }
    }
}

enum BoostStyleLimits {
    static let brightness = 50...150
    static let contrast = 50...150
    static let textSize = 70...200
    static let maxHidden = 50
    static let maxSelectorLength = 200
}

// MARK: - Values

/// An opaque sRGB color. Persisted as `#rrggbb`.
struct BoostColor: Equatable, Codable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8

    var hex: String { String(format: "#%02x%02x%02x", red, green, blue) }

    static func parse(_ text: String) -> BoostColor? {
        let scalars = Array(text.utf8)
        guard scalars.count == 7, scalars[0] == UInt8(ascii: "#"), scalars.dropFirst().allSatisfy({ Unicode.Scalar($0).properties.isASCIIHexDigit }),
              let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        return BoostColor(red: UInt8(value >> 16 & 0xff), green: UInt8(value >> 8 & 0xff), blue: UInt8(value & 0xff))
    }

    init(red: UInt8, green: UInt8, blue: UInt8) { self.red = red; self.green = green; self.blue = blue }

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let color = Self.parse(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not #rrggbb"))
        }
        self = color
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }
}

/// The twenty families offered in the font grid. Each is a fixed CSS stack; no typed text reaches the stylesheet.
enum BoostFont: String, CaseIterable, Codable {
    case system, helvetica, avenir, gill, optima, futura, verdana, trebuchet, rounded, georgia
    case serif, palatino, baskerville, didot, times, mono, courier, typewriter, chalkboard, script

    var label: String {
        switch self {
        case .system: return "System"
        case .helvetica: return "Helvetica Neue"
        case .avenir: return "Avenir Next"
        case .gill: return "Gill Sans"
        case .optima: return "Optima"
        case .futura: return "Futura"
        case .verdana: return "Verdana"
        case .trebuchet: return "Trebuchet MS"
        case .rounded: return "Rounded"
        case .georgia: return "Georgia"
        case .serif: return "New York"
        case .palatino: return "Palatino"
        case .baskerville: return "Baskerville"
        case .didot: return "Didot"
        case .times: return "Times"
        case .mono: return "Monospace"
        case .courier: return "Courier New"
        case .typewriter: return "American Typewriter"
        case .chalkboard: return "Chalkboard"
        case .script: return "Script"
        }
    }

    /// The installed macOS family used to draw the grid sample; nil means the system font.
    var sampleFamily: String? {
        switch self {
        case .system: return nil
        case .helvetica: return "Helvetica Neue"
        case .avenir: return "Avenir Next"
        case .gill: return "Gill Sans"
        case .optima: return "Optima"
        case .futura: return "Futura"
        case .verdana: return "Verdana"
        case .trebuchet: return "Trebuchet MS"
        case .rounded: return "Arial Rounded MT Bold"
        case .georgia: return "Georgia"
        case .serif: return "New York"
        case .palatino: return "Palatino"
        case .baskerville: return "Baskerville"
        case .didot: return "Didot"
        case .times: return "Times New Roman"
        case .mono: return "Menlo"
        case .courier: return "Courier New"
        case .typewriter: return "American Typewriter"
        case .chalkboard: return "Chalkboard SE"
        case .script: return "Snell Roundhand"
        }
    }

    var stack: String {
        switch self {
        case .system: return "system-ui, -apple-system, sans-serif"
        case .helvetica: return "\"Helvetica Neue\", Helvetica, Arial, sans-serif"
        case .avenir: return "\"Avenir Next\", Avenir, sans-serif"
        case .gill: return "\"Gill Sans\", \"Gill Sans MT\", sans-serif"
        case .optima: return "Optima, Candara, sans-serif"
        case .futura: return "Futura, \"Century Gothic\", sans-serif"
        case .verdana: return "Verdana, Geneva, sans-serif"
        case .trebuchet: return "\"Trebuchet MS\", sans-serif"
        case .rounded: return "ui-rounded, \"SF Pro Rounded\", \"Arial Rounded MT Bold\", sans-serif"
        case .georgia: return "Georgia, serif"
        case .serif: return "ui-serif, \"New York\", Georgia, serif"
        case .palatino: return "Palatino, \"Palatino Linotype\", serif"
        case .baskerville: return "Baskerville, \"Baskerville Old Face\", serif"
        case .didot: return "Didot, \"Bodoni MT\", serif"
        case .times: return "\"Times New Roman\", Times, serif"
        case .mono: return "ui-monospace, \"SF Mono\", Menlo, monospace"
        case .courier: return "\"Courier New\", Courier, monospace"
        case .typewriter: return "\"American Typewriter\", \"Courier New\", serif"
        case .chalkboard: return "\"Chalkboard SE\", \"Comic Sans MS\", cursive"
        case .script: return "\"Snell Roundhand\", \"Apple Chancery\", cursive"
        }
    }
}

enum BoostCase: String, CaseIterable, Codable {
    case normal, upper, lower, capitalize

    var label: String {
        switch self {
        case .normal: return "Aa"
        case .upper: return "AA"
        case .lower: return "aa"
        case .capitalize: return "Ab"
        }
    }

    var cssValue: String? {
        switch self {
        case .normal: return nil
        case .upper: return "uppercase"
        case .lower: return "lowercase"
        case .capitalize: return "capitalize"
        }
    }
}

struct BoostStyle: Equatable, Codable {
    var background: BoostColor?
    var text: BoostColor?
    /// Percent; 100 leaves the page alone.
    var brightness = 100
    var contrast = 100
    /// Percent of the page's base text size; applies to text sized relative to it (rem, em, %).
    var textSize = 100
    var font: BoostFont?
    var textCase = BoostCase.normal
    /// Validated selectors (see `BoostSelector`), each hidden by its own rule.
    var hidden: [String] = []

    init() {}

    private enum Key: String, CodingKey { case background, text, brightness, contrast, textSize, font, textCase, hidden }

    /// Tolerant on purpose: an unknown or malformed field falls back to its default instead of discarding the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        background = (try? c.decodeIfPresent(BoostColor.self, forKey: .background)) ?? nil
        text = (try? c.decodeIfPresent(BoostColor.self, forKey: .text)) ?? nil
        brightness = (try? c.decodeIfPresent(Int.self, forKey: .brightness)) ?? 100
        contrast = (try? c.decodeIfPresent(Int.self, forKey: .contrast)) ?? 100
        textSize = (try? c.decodeIfPresent(Int.self, forKey: .textSize)) ?? 100
        font = (try? c.decodeIfPresent(String.self, forKey: .font)).flatMap { $0 }.flatMap(BoostFont.init(rawValue:))
        textCase = (try? c.decodeIfPresent(String.self, forKey: .textCase)).flatMap { $0 }.flatMap(BoostCase.init(rawValue:)) ?? .normal
        hidden = (try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? []
        self = normalized()
    }

    /// Only settings that differ from the defaults are written, so the header stays short.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encodeIfPresent(background, forKey: .background)
        try c.encodeIfPresent(text, forKey: .text)
        if brightness != 100 { try c.encode(brightness, forKey: .brightness) }
        if contrast != 100 { try c.encode(contrast, forKey: .contrast) }
        if textSize != 100 { try c.encode(textSize, forKey: .textSize) }
        try c.encodeIfPresent(font, forKey: .font)
        if textCase != .normal { try c.encode(textCase, forKey: .textCase) }
        if !hidden.isEmpty { try c.encode(hidden, forKey: .hidden) }
    }

    var isEmpty: Bool { self == BoostStyle() }

    /// Clamps ranges and keeps only selectors that pass `BoostSelector`, without duplicates, up to the limit.
    func normalized() -> BoostStyle {
        var next = self
        next.brightness = min(max(brightness, BoostStyleLimits.brightness.lowerBound), BoostStyleLimits.brightness.upperBound)
        next.contrast = min(max(contrast, BoostStyleLimits.contrast.lowerBound), BoostStyleLimits.contrast.upperBound)
        next.textSize = min(max(textSize, BoostStyleLimits.textSize.lowerBound), BoostStyleLimits.textSize.upperBound)
        var seen = Set<String>()
        next.hidden = hidden.compactMap { raw -> String? in
            guard case .success(let selector) = BoostSelector.validate(raw), seen.insert(selector).inserted else { return nil }
            return selector
        }
        next.hidden = Array(next.hidden.prefix(BoostStyleLimits.maxHidden))
        return next
    }

    /// The rules for these settings, one declaration group per control. Empty when nothing is set.
    var css: String {
        let style = normalized()
        // Skips vector art (colored through fill) and code, and the common icon-font markup, which a font swap would break.
        let fontScope = "body, body *:not(svg):not(svg *):not(code):not(pre):not(kbd):not(samp):not(i):not([class*=\"icon\" i])"
        var rules: [String] = []
        if let color = style.background { rules.append("html, body { background-color: \(color.hex) !important; }") }
        if let color = style.text { rules.append("body, body *:not(svg):not(svg *) { color: \(color.hex) !important; }") }
        var filters: [String] = []
        if style.brightness != 100 { filters.append("brightness(\(Self.ratio(style.brightness)))") }
        if style.contrast != 100 { filters.append("contrast(\(Self.ratio(style.contrast)))") }
        if !filters.isEmpty { rules.append("html { filter: \(filters.joined(separator: " ")) !important; }") }
        if style.textSize != 100 { rules.append("html { font-size: \(style.textSize)% !important; }") }
        if let font = style.font { rules.append("\(fontScope) { font-family: \(font.stack) !important; }") }
        if let value = style.textCase.cssValue { rules.append("\(fontScope) { text-transform: \(value) !important; }") }
        // One rule per selector: a selector this engine rejects can only drop its own rule.
        for selector in style.hidden { rules.append("\(selector) { display: none !important; }") }
        return rules.joined(separator: "\n")
    }

    private static func ratio(_ percent: Int) -> String { String(format: "%g", Double(percent) / 100) }
}

// MARK: - Managed block

/// The user's CSS and the settings, as the panel edits them separately.
struct BoostComposition: Equatable {
    var style: BoostStyle
    var userCSS: String
}

enum BoostStyleBlock {
    static let beginPrefix = "/* flare:style v1 "
    static let endMarker = "/* flare:style end */"

    /// The CSS a Site Style stores: the managed block (only when a setting is on) first, then the user's CSS unchanged.
    static func compose(_ composition: BoostComposition) -> String {
        let style = composition.style.normalized()
        guard !style.isEmpty else { return composition.userCSS }
        let block = render(style)
        return composition.userCSS.isEmpty ? block : block + "\n\n" + composition.userCSS
    }

    /// Finds the first managed block that decodes and is closed, and returns its settings and everything else.
    /// Text that merely resembles a block (bad JSON, no end marker) is left in `userCSS`.
    static func split(_ css: String) -> BoostComposition {
        var searchFrom = css.startIndex
        while let begin = css.range(of: beginPrefix, range: searchFrom..<css.endIndex) {
            searchFrom = begin.upperBound
            // JSON never contains "*/" (slashes are escaped), so the first one closes the header comment.
            guard let headerEnd = css.range(of: "*/", range: begin.upperBound..<css.endIndex),
                  let end = css.range(of: endMarker, range: headerEnd.upperBound..<css.endIndex) else { continue }
            var json = css[begin.upperBound..<headerEnd.lowerBound]
            if json.hasSuffix(" ") { json = json.dropLast() }
            guard let style = try? JSONDecoder().decode(BoostStyle.self, from: Data(json.utf8)) else { continue }
            let before = String(css[css.startIndex..<begin.lowerBound])
            var after = Substring(css[end.upperBound...])
            if before.isEmpty { for _ in 0..<2 where after.first == "\n" { after = after.dropFirst() } }
            return BoostComposition(style: style, userCSS: before + after)
        }
        return BoostComposition(style: BoostStyle(), userCSS: css)
    }

    private static func render(_ style: BoostStyle) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = (try? encoder.encode(style)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "\(beginPrefix)\(json) */\n\(style.css)\n\(endMarker)"
    }
}

// MARK: - Selector validation

/// Validates what the Zap field accepts. A selector is written into a stylesheet rule, so it is parsed against the
/// CSS selector grammar (and an allowlist of pseudo-classes and pseudo-elements) instead of being checked for
/// forbidden characters. Anything that could end the rule early (braces, semicolons, comments) is refused.
enum BoostSelector {
    /// One or more comma-separated selectors, each validated, returned trimmed and in order.
    static func parse(_ input: String) -> Result<[String], BoostStyleError> {
        let text = input.trimmingCharacters(in: .whitespaces)
        func fail(_ reason: String) -> Result<[String], BoostStyleError> { .failure(.invalidSelector(reason)) }
        guard !text.isEmpty else { return fail("Enter a CSS selector, for example .ad-banner or #cookie-notice.") }
        guard text.count <= BoostStyleLimits.maxSelectorLength * BoostStyleLimits.maxHidden else { return fail("That is too much text to add at once.") }
        if text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return fail("A selector must be on one line, without control characters.")
        }
        for banned in ["{", "}", ";", "/*", "*/"] where text.contains(banned) {
            return fail("A selector can't contain “\(banned)”.")
        }
        var parser = Parser(Array(text.unicodeScalars))
        do {
            let selectors = try parser.topLevelList()
            if let long = selectors.first(where: { $0.count > BoostStyleLimits.maxSelectorLength }) {
                return fail("A selector can be at most \(BoostStyleLimits.maxSelectorLength) characters; “\(long.prefix(24))…” is \(long.count).")
            }
            for selector in selectors where ["html", "body", "*", ":root"].contains(selector.lowercased()) {
                return fail("“\(selector)” would hide the whole page. Pick a more specific selector.")
            }
            return .success(selectors)
        } catch let failure as Parser.Failure {
            return fail("“\(text)” isn't a selector Flare can use: \(failure.reason).")
        } catch {
            return fail("“\(text)” isn't a selector Flare can use.")
        }
    }

    /// Exactly one selector.
    static func validate(_ input: String) -> Result<String, BoostStyleError> {
        parse(input).flatMap { list in
            list.count == 1 ? .success(list[0]) : .failure(.invalidSelector("Enter one selector at a time."))
        }
    }

    private static let pseudoClasses: Set<String> = [
        "hover", "focus", "focus-within", "focus-visible", "active", "first-child", "last-child", "only-child",
        "first-of-type", "last-of-type", "only-of-type", "empty", "checked", "disabled", "enabled", "link",
        "any-link", "target", "root", "required", "optional", "read-only", "placeholder-shown",
    ]
    private static let pseudoElements: Set<String> = ["before", "after", "first-line", "first-letter", "placeholder", "marker", "backdrop"]
    private static let selectorArgument: Set<String> = ["not", "is", "where"]
    private static let nthArgument: Set<String> = ["nth-child", "nth-last-child", "nth-of-type", "nth-last-of-type"]
    private static let maxNesting = 3

    private struct Parser {
        struct Failure: Error { let reason: String }

        let s: [Unicode.Scalar]
        var i = 0

        init(_ scalars: [Unicode.Scalar]) { s = scalars }

        var peek: Unicode.Scalar? { i < s.count ? s[i] : nil }

        func fail(_ reason: String) -> Failure { Failure(reason: reason) }

        func unexpected() -> Failure {
            peek.map { fail("unexpected “\(Character($0))” at position \(i + 1)") } ?? fail("it ends too early")
        }

        @discardableResult
        mutating func skipSpace() -> Bool {
            let start = i
            while let c = peek, c == " " || c == "\t" { i += 1 }
            return i > start
        }

        static func isCombinator(_ c: Unicode.Scalar) -> Bool { c == ">" || c == "+" || c == "~" }
        static func isHex(_ c: Unicode.Scalar) -> Bool { c.properties.isASCIIHexDigit }
        static func isIdentStart(_ c: Unicode.Scalar) -> Bool {
            (c.value < 128 && (CharacterSet.letters.contains(c) || c == "_")) || c.value >= 128
        }
        static func isIdentChar(_ c: Unicode.Scalar) -> Bool {
            isIdentStart(c) || c == "-" || (c.value < 128 && CharacterSet.decimalDigits.contains(c))
        }

        mutating func topLevelList() throws -> [String] {
            var out: [String] = []
            while true {
                skipSpace()
                let start = i
                try complex(depth: 0, relative: false)
                var view = String.UnicodeScalarView()
                view.append(contentsOf: s[start..<i])
                out.append(String(view).trimmingCharacters(in: .whitespaces))
                skipSpace()
                if peek == "," { i += 1; continue }
                guard peek == nil else { throw unexpected() }
                return out
            }
        }

        mutating func nestedList(depth: Int, relative: Bool) throws {
            guard depth <= BoostSelector.maxNesting else { throw fail("selectors are nested too deeply") }
            while true {
                skipSpace()
                try complex(depth: depth, relative: relative)
                skipSpace()
                if peek == "," { i += 1; continue }
                return
            }
        }

        mutating func complex(depth: Int, relative: Bool) throws {
            if relative, let c = peek, Self.isCombinator(c) { i += 1; skipSpace() }
            try compound(depth: depth)
            while true {
                let spaced = skipSpace()
                guard let c = peek, c != ",", c != ")" else { return }
                if Self.isCombinator(c) { i += 1; skipSpace(); try compound(depth: depth) }
                else if spaced { try compound(depth: depth) }
                else { throw unexpected() }
            }
        }

        mutating func compound(depth: Int) throws {
            var parts = 0
            if peek == "*" { i += 1; parts += 1 }
            else if let c = peek, Self.isIdentStart(c) || c == "\\" || c == "-" { try ident(); parts += 1 }
            loop: while let c = peek {
                switch c {
                case "#", ".": i += 1; try ident(); parts += 1
                case "[": try attribute(); parts += 1
                case ":":
                    parts += 1
                    if try pseudo(depth: depth) { break loop }   // a pseudo-element ends the compound
                default: break loop
                }
            }
            guard parts > 0 else { throw unexpected() }
        }

        mutating func ident() throws {
            guard let first = peek else { throw unexpected() }
            if first == "-" {
                i += 1
                guard let next = peek, next == "-" || next == "\\" || Self.isIdentStart(next) else { throw unexpected() }
                if next == "-" { i += 1 }
            } else {
                guard first == "\\" || Self.isIdentStart(first) else { throw unexpected() }
            }
            while let c = peek {
                if c == "\\" { try escape() }
                else if Self.isIdentChar(c) { i += 1 }
                else { break }
            }
        }

        mutating func escape() throws {
            i += 1   // the backslash
            guard let c = peek else { throw fail("a backslash needs a character after it") }
            if Self.isHex(c) {
                var count = 0
                while let h = peek, Self.isHex(h), count < 6 { i += 1; count += 1 }
                if let space = peek, space == " " || space == "\t" { i += 1 }
            } else { i += 1 }
        }

        mutating func string() throws {
            guard let quote = peek, quote == "\"" || quote == "'" else { throw unexpected() }
            i += 1
            while let c = peek {
                i += 1
                if c == quote { return }
                if c == "\\" { guard peek != nil else { break }; i += 1 }
            }
            throw fail("a quoted value is not closed")
        }

        mutating func attribute() throws {
            i += 1   // [
            skipSpace()
            try ident()
            skipSpace()
            if peek == "]" { i += 1; return }
            if let c = peek, "~|^$*".unicodeScalars.contains(c) { i += 1 }
            guard peek == "=" else { throw unexpected() }
            i += 1
            skipSpace()
            if peek == "\"" || peek == "'" { try string() } else { try ident() }
            if skipSpace(), let flag = peek, "iIsS".unicodeScalars.contains(flag) { i += 1; skipSpace() }
            guard peek == "]" else { throw unexpected() }
            i += 1
        }

        /// Returns true when it parsed a pseudo-element.
        mutating func pseudo(depth: Int) throws -> Bool {
            i += 1   // :
            let element = peek == ":"
            if element { i += 1 }
            let start = i
            while let c = peek, c.value < 128, CharacterSet.letters.contains(c) || c == "-" || CharacterSet.decimalDigits.contains(c) { i += 1 }
            var view = String.UnicodeScalarView()
            view.append(contentsOf: s[start..<i])
            let name = String(view).lowercased()
            guard !name.isEmpty else { throw unexpected() }
            let functional = peek == "("
            if element {
                guard BoostSelector.pseudoElements.contains(name), !functional else { throw fail("“::\(name)” isn't supported") }
                return true
            }
            if BoostSelector.pseudoClasses.contains(name), !functional { return false }
            guard functional else { throw fail("“:\(name)” isn't supported") }
            i += 1   // (
            if BoostSelector.selectorArgument.contains(name) || name == "has" {
                try nestedList(depth: depth + 1, relative: name == "has")
            } else if BoostSelector.nthArgument.contains(name) {
                let argument = try rawArgument()
                guard argument.range(of: "^\\s*(?:even|odd|[+-]?\\d+|[+-]?\\d*[nN](?:\\s*[+-]\\s*\\d+)?)\\s*$", options: [.regularExpression, .caseInsensitive]) != nil else {
                    throw fail("“:\(name)(\(argument))” isn't a valid position")
                }
                return false
            } else if name == "lang" || name == "dir" {
                let argument = try rawArgument()
                guard argument.range(of: "^\\s*[A-Za-z0-9*-]+\\s*$", options: .regularExpression) != nil else {
                    throw fail("“:\(name)(\(argument))” isn't valid")
                }
                return false
            } else { throw fail("“:\(name)(…)” isn't supported") }
            skipSpace()
            guard peek == ")" else { throw unexpected() }
            i += 1
            return false
        }

        /// Text up to the closing parenthesis, which it consumes.
        mutating func rawArgument() throws -> String {
            let start = i
            while let c = peek, c != ")" { i += 1 }
            guard peek == ")" else { throw fail("a parenthesis is not closed") }
            var view = String.UnicodeScalarView()
            view.append(contentsOf: s[start..<i])
            i += 1
            return String(view)
        }
    }
}

