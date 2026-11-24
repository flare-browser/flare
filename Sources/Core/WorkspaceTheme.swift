import Foundation

/// A color anchor on the unit square (origin top-left, y grows downward). Only `WorkspaceTheme` creates or edits these,
/// so the count, uniqueness, range and color syntax of a theme's points hold wherever a theme is read.
struct ThemeColorPoint: Codable, Equatable, Identifiable {
    var id: UUID
    var x: Double
    var y: Double
    var hex: String
}

enum ThemePattern: String, Codable, CaseIterable {
    case none, dots, grid, diagonal, waves
    /// Fine film grain (the color picker's noise dial).
    case grain
    var title: String { rawValue.capitalized }
}

/// A named starting point in the designer. Applying one replaces colors, layout and texture, never the appearance.
struct ThemePreset: Identifiable, Equatable {
    let id: String
    let name: String
    let theme: WorkspaceTheme
}

/// Optional per-workspace appearance; a nil theme inherits the app's monochrome chrome.
///
/// `points` is the only owner of colors and their positions. `primary`/`secondary` are projections of the first two
/// points kept for older callers and older readers. `angle` is the legacy gradient axis: it places the first two points
/// of a theme created without explicit points and sets the direction of the diagonal texture.
struct WorkspaceTheme: Codable, Equatable {
    /// One color is a complete theme (the color picker's default); the designer allows up to five.
    static let pointLimits = 1...5
    static let intensityRange: ClosedRange<Double> = 0...0.85
    static let defaultPrimary = "#8F61D9"
    static let defaultSecondary = "#DB7093"
    static let defaultIntensity = 0.32
    static let defaultAngle = 135.0
    static let defaultTextureStrength = 0.4

    private(set) var points: [ThemeColorPoint]
    var intensity: Double
    var finish: SidebarFinish
    var angle: Double
    var pattern: ThemePattern
    var textureStrength: Double
    var appearance: Appearance

    init() { self.init(primary: Self.defaultPrimary, secondary: Self.defaultSecondary) }

    /// Legacy constructor: two points on the gradient axis. Everything is normalized, so the result is always valid.
    init(primary: String, secondary: String, intensity: Double = 0.32, finish: SidebarFinish = .glass, angle: Double = 135) {
        let axis = Self.axisEnds(angle: Self.cleanAngle(angle))
        self.init(points: [ThemeColorPoint(id: Self.slotID(0), x: axis.start.x, y: axis.start.y, hex: primary),
                           ThemeColorPoint(id: Self.slotID(1), x: axis.end.x, y: axis.end.y, hex: secondary)],
                  intensity: intensity, finish: finish, angle: angle)
    }

    init(points: [ThemeColorPoint], intensity: Double = 0.32, finish: SidebarFinish = .glass, angle: Double = 135,
         pattern: ThemePattern = .none, textureStrength: Double = 0.4, appearance: Appearance = .system) {
        self.points = Self.normalized(points)
        self.intensity = Self.cleanIntensity(intensity)
        self.finish = finish
        self.angle = Self.cleanAngle(angle)
        self.pattern = pattern
        self.textureStrength = Self.cleanTexture(textureStrength)
        self.appearance = appearance
    }

    // MARK: Legacy projections

    var primary: String {
        get { points.first?.hex ?? Self.defaultPrimary }
        set { recolor(slot: 0, newValue) }
    }
    var secondary: String {
        get { points.count > 1 ? points[1].hex : Self.defaultSecondary }
        set { recolor(slot: 1, newValue) }
    }
    private mutating func recolor(slot: Int, _ hex: String) {
        guard points.indices.contains(slot) else { return }
        points[slot].hex = Self.normalizedHex(hex) ?? Self.defaultHex(slot: slot)
    }

    // MARK: Validation

    static func normalizedHex(_ value: String) -> String? {
        var s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.utf8.count == 6, s.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        return "#" + s.uppercased()
    }

    /// Normalized 0...1 channels of a valid hex color, or nil. Renderers parse once here instead of re-reading strings.
    static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        guard let normalized = normalizedHex(hex), let value = UInt32(normalized.dropFirst(), radix: 16) else { return nil }
        return (Double((value >> 16) & 255) / 255, Double((value >> 8) & 255) / 255, Double(value & 255) / 255)
    }

    /// Idempotent; every constructor and decoder already returns normalized values, this repairs later field edits.
    func sanitized() -> WorkspaceTheme {
        WorkspaceTheme(points: points, intensity: intensity, finish: finish, angle: angle, pattern: pattern,
                       textureStrength: textureStrength, appearance: appearance)
    }

    private static func cleanIntensity(_ v: Double) -> Double { v.isFinite ? min(intensityRange.upperBound, max(intensityRange.lowerBound, v)) : defaultIntensity }
    private static func cleanAngle(_ v: Double) -> Double { v.isFinite ? min(180, max(-180, v)) : defaultAngle }
    private static func cleanTexture(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : defaultTextureStrength }
    private static func unit(_ v: Double) -> Double { min(1, max(0, v)) }

    // MARK: Points

    /// Deterministic ids for the first slots, so a theme built twice from the same legacy values is equal.
    private static func slotID(_ slot: Int) -> UUID { UUID(uuidString: String(format: "52415954-0000-4000-8000-%012d", slot)) ?? UUID() }
    private static let slotPositions: [(x: Double, y: Double)] = {
        let axis = axisEnds(angle: defaultAngle)
        return [(axis.start.x, axis.start.y), (axis.end.x, axis.end.y), (0.85, 0.85), (0.15, 0.15), (0.5, 0.5)]
    }()
    private static let slotColors = [defaultPrimary, defaultSecondary, "#4F9DDE", "#E8A33D", "#5BBF8A"]
    private static func defaultHex(slot: Int) -> String { slotColors[min(max(slot, 0), slotColors.count - 1)] }
    private static func defaultPosition(slot: Int) -> (x: Double, y: Double) { slotPositions[min(max(slot, 0), slotPositions.count - 1)] }

    /// The two ends of the legacy gradient axis for `angle` degrees.
    static func axisEnds(angle: Double) -> (start: (x: Double, y: Double), end: (x: Double, y: Double)) {
        let r = angle * .pi / 180
        return ((unit((1 - cos(r)) / 2), unit((1 - sin(r)) / 2)), (unit((1 + cos(r)) / 2), unit((1 + sin(r)) / 2)))
    }

    private static func normalized(_ raw: [ThemeColorPoint]) -> [ThemeColorPoint] {
        var seen = Set<UUID>()
        var out: [ThemeColorPoint] = []
        for (slot, point) in raw.prefix(pointLimits.upperBound).enumerated() {
            let fallback = defaultPosition(slot: slot)
            let id = seen.contains(point.id) ? UUID() : point.id
            seen.insert(id)
            out.append(ThemeColorPoint(id: id, x: point.x.isFinite ? unit(point.x) : fallback.x, y: point.y.isFinite ? unit(point.y) : fallback.y,
                                       hex: normalizedHex(point.hex) ?? defaultHex(slot: slot)))
        }
        while out.count < pointLimits.lowerBound {
            let slot = out.count
            var id = slotID(slot)
            if seen.contains(id) { id = UUID() }
            seen.insert(id)
            let position = defaultPosition(slot: slot)
            out.append(ThemeColorPoint(id: id, x: position.x, y: position.y, hex: defaultHex(slot: slot)))
        }
        return out
    }

    var canAddPoint: Bool { points.count < Self.pointLimits.upperBound }
    var canRemovePoint: Bool { points.count > Self.pointLimits.lowerBound }
    func point(_ id: UUID) -> ThemeColorPoint? { points.first { $0.id == id } }

    /// Adds a point where it is farthest from the existing ones. Returns its id, or nil at the limit or for a bad color.
    @discardableResult
    mutating func addPoint(hex: String? = nil) -> UUID? {
        guard canAddPoint else { return nil }
        let color: String
        if let hex { guard let valid = Self.normalizedHex(hex) else { return nil }; color = valid }
        else { color = Self.slotColors.first { candidate in !points.contains { $0.hex == candidate } } ?? Self.defaultHex(slot: points.count) }
        var best = (x: 0.5, y: 0.5), bestDistance = -1.0
        for gx in [0.1, 0.3, 0.5, 0.7, 0.9] {
            for gy in [0.1, 0.3, 0.5, 0.7, 0.9] {
                let nearest = points.map { hypot($0.x - gx, $0.y - gy) }.min() ?? 1
                if nearest > bestDistance + 1e-9 { bestDistance = nearest; best = (gx, gy) }
            }
        }
        let point = ThemeColorPoint(id: UUID(), x: best.x, y: best.y, hex: color)
        points.append(point)
        return point.id
    }

    @discardableResult
    mutating func removePoint(_ id: UUID) -> Bool {
        guard canRemovePoint, let index = points.firstIndex(where: { $0.id == id }) else { return false }
        points.remove(at: index)
        return true
    }

    /// Moves a point, clamping to the unit square. Non-finite coordinates are rejected rather than guessed.
    @discardableResult
    mutating func movePoint(_ id: UUID, x: Double, y: Double) -> Bool {
        guard x.isFinite, y.isFinite, let index = points.firstIndex(where: { $0.id == id }) else { return false }
        points[index].x = Self.unit(x); points[index].y = Self.unit(y)
        return true
    }

    @discardableResult
    mutating func nudgePoint(_ id: UUID, dx: Double, dy: Double) -> Bool {
        guard let p = point(id) else { return false }
        return movePoint(id, x: p.x + dx, y: p.y + dy)
    }

    @discardableResult
    mutating func setPointColor(_ id: UUID, hex: String) -> Bool {
        guard let valid = Self.normalizedHex(hex), let index = points.firstIndex(where: { $0.id == id }) else { return false }
        points[index].hex = valid
        return true
    }

    /// Replaces colors, layout, finish and texture with the preset's; the chosen appearance is kept.
    mutating func apply(_ preset: ThemePreset) {
        let keep = appearance
        self = preset.theme
        appearance = keep
    }

    // MARK: Codable (additive; legacy readers keep seeing primary/secondary/intensity/finish/angle)

    private enum CodingKeys: String, CodingKey { case points, primary, secondary, intensity, finish, angle, pattern, texture, appearance }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    private struct StoredPoint: Decodable {
        var id: UUID?, x: Double?, y: Double?, hex: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            id = try? c.decode(UUID.self, forKey: .id); x = try? c.decode(Double.self, forKey: .x)
            y = try? c.decode(Double.self, forKey: .y); hex = try? c.decode(String.self, forKey: .hex)
        }
        enum Keys: String, CodingKey { case id, x, y, hex }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let intensity = (try? c.decode(Double.self, forKey: .intensity)) ?? Self.defaultIntensity
        let finish = (try? c.decode(SidebarFinish.self, forKey: .finish)) ?? .glass
        let angle = (try? c.decode(Double.self, forKey: .angle)) ?? Self.defaultAngle
        let pattern = (try? c.decode(ThemePattern.self, forKey: .pattern)) ?? .none
        let texture = (try? c.decode(Double.self, forKey: .texture)) ?? Self.defaultTextureStrength
        let appearance = (try? c.decode(Appearance.self, forKey: .appearance)) ?? .system
        let stored = ((try? c.decode([Lossy<StoredPoint>].self, forKey: .points)) ?? []).compactMap(\.value)
        if stored.count >= Self.pointLimits.lowerBound {
            let points = stored.enumerated().map { slot, p in
                ThemeColorPoint(id: p.id ?? Self.slotID(slot), x: p.x ?? Self.defaultPosition(slot: slot).x, y: p.y ?? Self.defaultPosition(slot: slot).y,
                                hex: p.hex ?? Self.defaultHex(slot: slot))
            }
            self.init(points: points, intensity: intensity, finish: finish, angle: angle, pattern: pattern, textureStrength: texture, appearance: appearance)
        } else {
            let axis = Self.axisEnds(angle: Self.cleanAngle(angle))
            let primary = (try? c.decode(String.self, forKey: .primary)) ?? Self.defaultPrimary
            let secondary = (try? c.decode(String.self, forKey: .secondary)) ?? Self.defaultSecondary
            self.init(points: [ThemeColorPoint(id: Self.slotID(0), x: axis.start.x, y: axis.start.y, hex: primary),
                               ThemeColorPoint(id: Self.slotID(1), x: axis.end.x, y: axis.end.y, hex: secondary)],
                      intensity: intensity, finish: finish, angle: angle, pattern: pattern, textureStrength: texture, appearance: appearance)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(points, forKey: .points)
        try c.encode(primary, forKey: .primary)
        try c.encode(secondary, forKey: .secondary)
        try c.encode(intensity, forKey: .intensity)
        try c.encode(finish, forKey: .finish)
        try c.encode(angle, forKey: .angle)
        try c.encode(pattern, forKey: .pattern)
        try c.encode(textureStrength, forKey: .texture)
        try c.encode(appearance, forKey: .appearance)
    }
}

/// Maps pointer positions on a canvas to the unit square. Zero or non-finite extents mean "unknown", not "edge".
enum ThemeCanvasGeometry {
    static func unit(_ location: Double, extent: Double) -> Double {
        guard location.isFinite, extent.isFinite, extent > 0 else { return 0.5 }
        return min(1, max(0, location / extent))
    }
}

extension WorkspaceTheme {
    /// Neutral monochrome preset first; the rest are opt-in color. Names and values are original to Flare.
    static let presets: [ThemePreset] = {
        func preset(_ id: String, _ name: String, _ stops: [(String, Double, Double)], intensity: Double, finish: SidebarFinish = .gradient,
                    pattern: ThemePattern = .none, texture: Double = 0.4) -> ThemePreset {
            let points = stops.enumerated().map { ThemeColorPoint(id: slotID($0.offset), x: $0.element.1, y: $0.element.2, hex: $0.element.0) }
            return ThemePreset(id: id, name: name, theme: WorkspaceTheme(points: points, intensity: intensity, finish: finish, pattern: pattern, textureStrength: texture))
        }
        return [
            preset("graphite", "Graphite", [("#3A3F4B", 0.2, 0.2), ("#8C93A3", 0.8, 0.85)], intensity: 0.3),
            preset("radiant", "Radiant", [("#A8133C", 0.15, 0.2), ("#FF5722", 0.85, 0.25), ("#FFB300", 0.5, 0.85)], intensity: 0.42, finish: .gradient, pattern: .none, texture: 0.25),
            preset("dune", "Dune", [("#E9B872", 0.15, 0.2), ("#C8714B", 0.85, 0.3), ("#F3E1C0", 0.5, 0.9)], intensity: 0.4),
            preset("fjord", "Fjord", [("#5B8DB8", 0.2, 0.25), ("#2E4A6B", 0.8, 0.2), ("#A7D3E6", 0.55, 0.85)], intensity: 0.42, pattern: .dots),
            preset("moss", "Moss", [("#6F8F5F", 0.2, 0.3), ("#2F4A3A", 0.85, 0.25), ("#C2D9A0", 0.5, 0.85)], intensity: 0.38),
            preset("ember", "Ember", [("#D9603B", 0.2, 0.2), ("#8A2E4D", 0.85, 0.35), ("#F2A65A", 0.45, 0.9)], intensity: 0.45, pattern: .diagonal, texture: 0.3),
            preset("lilac", "Lilac", [("#9C7BD8", 0.2, 0.2), ("#E59ACB", 0.85, 0.3), ("#6C86E0", 0.4, 0.9)], intensity: 0.42, pattern: .waves, texture: 0.35),
            preset("slate", "Slate", [("#51606E", 0.15, 0.15), ("#9AA7B3", 0.85, 0.85)], intensity: 0.35, pattern: .grid, texture: 0.3),
            preset("paper", "Paper", [("#D8CFC0", 0.2, 0.2), ("#B9AFA0", 0.8, 0.8)], intensity: 0.5, finish: .solid),
        ]
    }()
}

extension BrowserModel {
    mutating func setWorkspaceTheme(_ id: UUID, to theme: WorkspaceTheme?) throws {
        guard let index = index(of: id) else { throw ModelError.unknownWorkspace }
        workspaces[index].theme = theme?.sanitized()
    }
}

extension WorkspaceColor {
    /// Desaturated chrome companions; the theme designer retains the full RGB picker.
    var chromeHex: String {
        switch self {
        case .blue: return "#66788A"
        case .purple: return "#80718B"
        case .pink: return "#997B88"
        case .red: return "#986D70"
        case .orange: return "#A28C7B"
        case .yellow: return "#A29A75"
        case .green: return "#74877C"
        case .teal: return "#69878A"
        case .gray: return "#858587"
        }
    }
}

/// "Let websites read your Space colors": the current Space's colors as CSS custom properties on the page's root
/// element (`--flare-palette-primary`, `--flare-palette-secondary`, `--flare-palette-appearance`). Off removes them.
enum ThemeVariables {
    static let names = ["--flare-palette-primary", "--flare-palette-secondary", "--flare-palette-appearance"]

    static func palette(for workspace: Workspace) -> [String: String] {
        let primary = workspace.theme?.primary ?? workspace.color.chromeHex
        return ["--flare-palette-primary": primary,
                "--flare-palette-secondary": workspace.theme?.secondary ?? primary,
                "--flare-palette-appearance": (workspace.theme?.appearance ?? .system).rawValue]
    }

    /// A script that sets (or, for nil, removes) exactly these properties. Values are validated colors and enum
    /// names, quoted as JSON.
    static func script(_ palette: [String: String]?) -> String {
        let pairs = (try? JSONSerialization.data(withJSONObject: palette ?? [:], options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let all = (try? JSONSerialization.data(withJSONObject: names)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "(function(){var s=document.documentElement&&document.documentElement.style;if(!s)return false;var p=\(pairs);\(all).forEach(function(n){if(p[n])s.setProperty(n,p[n]);else s.removeProperty(n);});return true;})()"
    }
}
