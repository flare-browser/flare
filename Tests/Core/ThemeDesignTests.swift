import Foundation

private func decodeTheme(_ json: String) -> WorkspaceTheme? { try? FlareJSON.decoder().decode(WorkspaceTheme.self, from: Data(json.utf8)) }
private func themeObject(_ theme: WorkspaceTheme) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: FlareJSON.encoder().encode(theme))) as? [String: Any] ?? [:]
}
private func pointJSON(_ id: UUID, _ x: Double, _ y: Double, _ hex: String) -> String { "{\"id\":\"\(id.uuidString)\",\"x\":\(x),\"y\":\(y),\"hex\":\"\(hex)\"}" }

/// What an older build did with a stored theme: it only knew these five fields.
private struct LegacyThemeReader: Decodable {
    var primary: String, secondary: String, intensity: Double, finish: SidebarFinish, angle: Double
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        primary = try c.decode(String.self, forKey: .primary); secondary = try c.decode(String.self, forKey: .secondary)
        intensity = try c.decode(Double.self, forKey: .intensity); finish = try c.decode(SidebarFinish.self, forKey: .finish)
        angle = try c.decode(Double.self, forKey: .angle)
    }
    enum Keys: String, CodingKey { case primary, secondary, intensity, finish, angle }
}

func runThemeDesignTests(root: URL) {
    // Legacy construction and projections.
    let legacy = WorkspaceTheme(primary: "#123456", secondary: "#abcdef", intensity: 0.42, finish: .gradient, angle: -45)
    check(legacy.primary == "#123456" && legacy.secondary == "#ABCDEF" && legacy.intensity == 0.42 && legacy.finish == .gradient && legacy.angle == -45,
          "legacy initializer exposes legacy properties")
    check(legacy.points.count == 2 && legacy.pattern == .none && legacy.appearance == .system && legacy.textureStrength == 0.4,
          "legacy theme gets two points and additive defaults")
    check(legacy == WorkspaceTheme(primary: "#123456", secondary: "#ABCDEF", intensity: 0.42, finish: .gradient, angle: -45), "equal legacy inputs build equal themes (stable ids)")
    check(WorkspaceTheme() == WorkspaceTheme(primary: WorkspaceTheme.defaultPrimary, secondary: WorkspaceTheme.defaultSecondary), "default theme is the legacy default")
    let flat = WorkspaceTheme(primary: "#000000", secondary: "#FFFFFF", angle: 0)
    check(flat.points[0].x == 0 && flat.points[0].y == 0.5 && flat.points[1].x == 1 && flat.points[1].y == 0.5, "angle 0 places points on the horizontal axis")
    let defaults = WorkspaceTheme()
    check(abs(defaults.points[0].x - 0.8536) < 0.001 && abs(defaults.points[0].y - 0.1464) < 0.001, "default angle matches the legacy start point")
    var settable = legacy
    settable.primary = "bad"; settable.secondary = " 00ff00 "
    check(settable.primary == WorkspaceTheme.defaultPrimary && settable.secondary == "#00FF00" && settable.points.count == 2, "legacy setters validate into the point owner")

    // Legacy JSON (no points) loads and re-encodes with both views.
    let oldJSON = ##"{"primary":"#112233","secondary":"#445566","intensity":0.5,"finish":"solid","angle":90}"##
    let old = decodeTheme(oldJSON)
    check(old?.primary == "#112233" && old?.secondary == "#445566" && old?.intensity == 0.5 && old?.finish == .solid && old?.angle == 90, "legacy JSON keeps its fields")
    check(old?.points.count == 2 && old?.pattern == ThemePattern.none && old?.appearance == .system, "legacy JSON gains default points, pattern and appearance")
    check(old == WorkspaceTheme(primary: "#112233", secondary: "#445566", intensity: 0.5, finish: .solid, angle: 90), "legacy JSON equals the legacy initializer")
    check(decodeTheme("{}") == WorkspaceTheme(), "empty JSON object decodes to the default theme")
    check(decodeTheme(##"{"primary":5,"intensity":"x","finish":"holo","angle":null,"points":"nope"}"##) == WorkspaceTheme(), "wrong-typed legacy fields fall back to defaults")
    check(decodeTheme(##"{"primary":"nothex","secondary":"#12"}"##) == WorkspaceTheme(), "invalid legacy colors are repaired at decode")

    // New format round trip and older-reader compatibility.
    var rich = WorkspaceTheme(primary: "#102030", secondary: "#405060", intensity: 0.6, finish: .glass, angle: 20)
    rich.addPoint(hex: "#AA55CC"); rich.addPoint()
    rich.pattern = .waves; rich.textureStrength = 0.7; rich.appearance = .dark
    let encoded = try! FlareJSON.encoder().encode(rich)
    check(try! FlareJSON.decoder().decode(WorkspaceTheme.self, from: encoded) == rich, "four-point theme round-trips exactly, ids included")
    let object = themeObject(rich)
    check((object["points"] as? [Any])?.count == 4 && object["primary"] as? String == "#102030" && object["secondary"] as? String == "#405060", "stored form carries points plus derived legacy colors")
    check(object["pattern"] as? String == "waves" && object["appearance"] as? String == "dark" && object["texture"] as? Double == 0.7, "stored form names pattern, appearance and texture")
    let older = try? FlareJSON.decoder().decode(LegacyThemeReader.self, from: encoded)
    check(older?.primary == "#102030" && older?.secondary == "#405060" && older?.intensity == 0.6 && older?.finish == .glass && older?.angle == 20, "an older reader still decodes the new stored form")
    check(rich.sanitized() == rich && rich.sanitized().sanitized() == rich.sanitized(), "sanitizing a valid theme is idempotent")

    // Points win over legacy fields; malformed points repair; too many truncate; duplicates become unique.
    let a = UUID(), b = UUID()
    let conflicting = decodeTheme(##"{"primary":"#111111","secondary":"#222222","points":[\##(pointJSON(a, 0.1, 0.2, "#AAAAAA")),\##(pointJSON(b, 0.9, 0.8, "#BBBBBB"))]}"##)
    check(conflicting?.primary == "#AAAAAA" && conflicting?.secondary == "#BBBBBB" && conflicting?.points.map(\.id) == [a, b], "points are authoritative over legacy color fields")
    let single = decodeTheme(##"{"primary":"#111111","secondary":"#222222","points":[\##(pointJSON(a, 0.1, 0.2, "#AAAAAA"))]}"##)
    check(single?.primary == "#AAAAAA" && single?.points.count == 1, "a single stored point is a one-color theme")
    check(decodeTheme(##"{"primary":"#111111","secondary":"#222222","points":[]}"##)?.points.map(\.hex) == ["#111111", "#222222"], "no valid points fall back to legacy colors")
    let lossy = decodeTheme(##"{"points":[\##(pointJSON(a, 0.1, 0.2, "#AAAAAA")),7,{"id":"x","x":"y"},\##(pointJSON(b, 0.9, 0.8, "bad"))]}"##)
    check(lossy?.points.count == 3 && lossy?.points[0].id == a && lossy?.points[2].id == b && lossy?.points[2].hex == "#4F9DDE",
          "unusable point entries are skipped and bad colors repaired")
    let many = (0..<9).map { _ in pointJSON(UUID(), 0.5, 0.5, "#010203") }.joined(separator: ",")
    check(decodeTheme(##"{"points":[\##(many)]}"##)?.points.count == WorkspaceTheme.pointLimits.upperBound, "stored points beyond the limit are truncated")
    let dup = decodeTheme(##"{"points":[\##(pointJSON(a, 0, 0, "#010203")),\##(pointJSON(a, 1, 1, "#040506")),\##(pointJSON(a, 1, 0, "#070809"))]}"##)
    check(dup.map { Set($0.points.map(\.id)).count == $0.points.count && $0.points.count == 3 && $0.points[0].id == a } == true, "duplicate point ids are made unique")
    let outside = decodeTheme(##"{"points":[\##(pointJSON(a, -3, 7.5, "#010203")),\##(pointJSON(b, 0.25, 0.75, "#040506"))],"intensity":9,"angle":999,"texture":4}"##)
    check(outside?.points[0].x == 0 && outside?.points[0].y == 1 && outside?.intensity == 0.85 && outside?.angle == 180 && outside?.textureStrength == 1, "stored values are clamped to renderer bounds")
    let future = decodeTheme(##"{"pattern":"hologram","appearance":"sepia","finish":"holo"}"##)
    check(future?.pattern == ThemePattern.none && future?.appearance == .system && future?.finish == .glass, "unknown future enum values degrade to defaults")
    let weird = WorkspaceTheme(points: [ThemeColorPoint(id: a, x: .nan, y: .infinity, hex: "zz")], intensity: .nan, angle: .infinity, textureStrength: .nan)
    check(weird.points.count == 1 && weird.points.allSatisfy { $0.x.isFinite && $0.y.isFinite && WorkspaceTheme.normalizedHex($0.hex) != nil }, "non-finite coordinates and short lists are repaired")
    check(weird.intensity == 0.32 && weird.angle == 135 && weird.textureStrength == 0.4, "non-finite scalars fall back to defaults")
    check(WorkspaceTheme(primary: "bad", secondary: "#FFFFFF", intensity: .infinity, finish: .solid, angle: .nan).primary == "#8F61D9", "invalid legacy primary is repaired at construction")

    // Point count bounds and editing.
    var t = WorkspaceTheme()
    check(t.points.count == 2 && t.canRemovePoint && t.canAddPoint, "two points: can add and remove")
    var one = t
    check(one.removePoint(one.points[0].id) && one.points.count == 1 && !one.canRemovePoint, "one color is the lower bound")
    check(one.removePoint(one.points[0].id) == false && one.points.count == 1, "the lower bound refuses removal")
    var added: [UUID] = []
    while let id = t.addPoint() { added.append(id) }
    check(added.count == 3 && t.points.count == 5 && !t.canAddPoint, "adding stops at five points")
    check(t.addPoint(hex: "#FFFFFF") == nil && t.points.count == 5, "the upper bound refuses another point")
    check(Set(t.points.map(\.id)).count == 5 && Set(t.points.map(\.hex)).count == 5, "added points have unique ids and distinct default colors")
    let closest = t.points.indices.flatMap { i in t.points.indices.filter { $0 > i }.map { hypot(t.points[i].x - t.points[$0].x, t.points[i].y - t.points[$0].y) } }.min() ?? 0
    check(closest > 0.25, "added points spread out instead of stacking")
    while t.points.count > 1, let last = t.points.last { t.removePoint(last.id) }
    check(t.points.count == 1 && t.canAddPoint, "removing down to the lower bound works")
    t = WorkspaceTheme()
    var twin = WorkspaceTheme()
    t.addPoint(); twin.addPoint()
    check(t.points.last?.x == twin.points.last?.x && t.points.last?.y == twin.points.last?.y && t.points.last?.hex == twin.points.last?.hex, "point placement is deterministic")
    check(t.addPoint(hex: "not-a-color") == nil && t.points.count == 3, "adding with an invalid color is rejected without side effects")
    let first0 = t.points[0].id
    check(t.removePoint(UUID()) == false && t.points.count == 3, "removing an unknown point does nothing")
    check(t.removePoint(first0) && t.points.count == 2 && t.primary != WorkspaceTheme.defaultPrimary, "removing the first point promotes the next one in the legacy projection")

    var m = WorkspaceTheme()
    let id = m.points[0].id
    check(m.movePoint(id, x: -2, y: 5) && m.point(id)?.x == 0 && m.point(id)?.y == 1, "moves clamp to the unit square")
    let before = m
    check(m.movePoint(id, x: .nan, y: 0.5) == false && m.movePoint(id, x: 0.5, y: .infinity) == false && m == before, "non-finite moves are rejected")
    check(m.movePoint(UUID(), x: 0.5, y: 0.5) == false && m == before, "moving an unknown point does nothing")
    check(m.nudgePoint(id, dx: 0.25, dy: -0.25) && m.point(id)?.x == 0.25 && m.point(id)?.y == 0.75, "nudging moves relative to the current position")
    check(m.setPointColor(id, hex: "ff8800") && m.point(id)?.hex == "#FF8800" && m.primary == "#FF8800", "point color edits normalize and drive the legacy projection")
    check(m.setPointColor(id, hex: "orange") == false && m.point(id)?.hex == "#FF8800", "invalid point colors are rejected")

    check(ThemeCanvasGeometry.unit(50, extent: 200) == 0.25 && ThemeCanvasGeometry.unit(-5, extent: 200) == 0 && ThemeCanvasGeometry.unit(999, extent: 200) == 1, "canvas positions map into the unit range")
    check(ThemeCanvasGeometry.unit(10, extent: 0) == 0.5 && ThemeCanvasGeometry.unit(.nan, extent: 100) == 0.5 && ThemeCanvasGeometry.unit(5, extent: .infinity) == 0.5, "unknown canvas geometry maps to the center")

    // Presets.
    let presets = WorkspaceTheme.presets
    check(presets.count >= 6 && Set(presets.map(\.id)).count == presets.count && Set(presets.map(\.name)).count == presets.count, "presets have unique ids and names")
    check(presets.allSatisfy { $0.theme == $0.theme.sanitized() && WorkspaceTheme.pointLimits.contains($0.theme.points.count) }, "every preset is already valid and within point bounds")
    check(presets.allSatisfy { Set($0.theme.points.map(\.id)).count == $0.theme.points.count }, "preset points have unique ids")
    var applied = WorkspaceTheme(); applied.appearance = .light
    applied.apply(presets[2])
    check(applied.appearance == .light && applied.points == presets[2].theme.points && applied.pattern == presets[2].theme.pattern, "applying a preset keeps the chosen appearance")
    check(presets[0].theme.points.allSatisfy { p in WorkspaceTheme.rgb(p.hex).map { abs($0.r - $0.g) < 0.1 && abs($0.g - $0.b) < 0.15 } == true }, "the first preset is neutral")
    check(WorkspaceTheme.rgb("#FF8000")?.r == 1 && WorkspaceTheme.rgb("#FF8000")?.b == 0 && WorkspaceTheme.rgb("nope") == nil, "rgb parsing validates before converting")

    // Persistence through the session store.
    var model = BrowserModel.fresh()
    let home = model.selectedWorkspaceID
    let other = try! model.addWorkspace(name: "Other", icon: nil, color: .teal)
    try! model.setWorkspaceTheme(home, to: rich)
    check(model.workspace(home)?.theme == rich && model.workspace(other)?.theme == nil, "a designed theme belongs only to its workspace")
    let store = SessionStore(directory: root.appendingPathComponent("theme-design"))
    try! store.save(model)
    if case .restored(let loaded) = store.load() { check(loaded.workspace(home)?.theme == rich, "multi-point theme round-trips through the session file") }
    else { check(false, "designed theme restores") }
    var oldSession = model
    try! oldSession.setWorkspaceTheme(home, to: legacy)
    var sessionObject = (try! JSONSerialization.jsonObject(with: FlareJSON.encoder().encode(oldSession))) as! [String: Any]
    var workspaces = sessionObject["workspaces"] as! [[String: Any]]
    let homeIndex = workspaces.firstIndex { ($0["id"] as? String) == home.uuidString }!
    workspaces[homeIndex]["theme"] = ["primary": "#123456", "secondary": "#ABCDEF", "intensity": 0.42, "finish": "gradient", "angle": -45]
    sessionObject["workspaces"] = workspaces
    let migrated = try? FlareJSON.decoder().decode(BrowserModel.self, from: JSONSerialization.data(withJSONObject: sessionObject))
    check(migrated?.workspace(home)?.theme == legacy, "a session written with legacy theme fields loads as the same theme")
    check(model.sanitized().workspace(home)?.theme == rich, "session normalization keeps designed themes unchanged")
}

/// The color picker's field, noise dial and grain texture.
func runThemeColorFieldTests() {
    check(ThemeColorField.hex(atX: 0.5, y: 0.5) == ThemeColorField.hexFrom(hue: 0, saturation: 0, brightness: ThemeColorField.brightness),
          "the middle of the field is grey")
    check(ThemeColorField.hex(atX: 1, y: 0.5) == "#DB0000", "the right edge is fully saturated red")
    check(ThemeColorField.hex(atX: 5, y: 0.5) == ThemeColorField.hex(atX: 1, y: 0.5) && ThemeColorField.hex(atX: .nan, y: .infinity).hasPrefix("#"),
          "positions outside the field or not finite still give a color")
    for (x, y) in [(0.8, 0.3), (0.2, 0.7), (0.5, 0.1), (0.35, 0.35)] {
        let hex = ThemeColorField.hex(atX: x, y: y), back = ThemeColorField.position(of: hex)
        check(abs(back.x - x) < 0.02 && abs(back.y - y) < 0.02, "a color's position is where it was picked (\(x), \(y))")
    }
    check(ThemeColorField.position(of: "not a color") == (0.5, 0.5), "an unreadable color sits in the middle")
    check(ThemeColorField.presetPages.allSatisfy { $0.count == 9 && $0.allSatisfy { WorkspaceTheme.normalizedHex($0) == $0 } }, "presets are pages of nine valid colors")
    check(ThemeColorField.nextNoise(after: 0) == 0.25 && ThemeColorField.nextNoise(after: 0.6) == 0.75 && ThemeColorField.nextNoise(after: 1) == 0,
          "the noise dial steps up and wraps to none")
    var theme = WorkspaceTheme()
    theme.pattern = .grain
    let decoded = try? JSONDecoder().decode(WorkspaceTheme.self, from: JSONEncoder().encode(theme))
    check(decoded?.pattern == .grain, "grain round-trips")
}
