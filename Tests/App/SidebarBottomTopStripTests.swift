import Foundation

// The top strip's address breadcrumb and star. Windowless: pure rules and request mapping.

@MainActor
func runSidebarBottomTopStripTests() {
    typealias Crumbs = ChromiumAddressCrumbs
    // Breadcrumb parsing.
    check(Crumbs.parse(url: "https://www.example.com/docs/guide/intro?x=1#top") == Crumbs(host: "example.com", segments: ["docs", "guide", "intro"]), "host drops www; path splits; query and fragment never show")
    check(Crumbs.parse(url: "https://example.com/")?.segments == [], "a bare slash has no segments")
    check(Crumbs.parse(url: "http://Example.COM:8080//a//b/")?.segments == ["a", "b"] && Crumbs.parse(url: "http://Example.COM:8080/a")?.host == "example.com", "empty segments are dropped and the host is lowercased")
    check(Crumbs.parse(url: "https://example.com/a%20b/c")?.segments == ["a b", "c"], "segments are percent-decoded for display")
    check(Crumbs.parse(url: nil) == nil && Crumbs.parse(url: "about:blank") == nil && Crumbs.parse(url: "chrome://settings") == nil, "a new page and an internal page have no breadcrumb")
    check(Crumbs.parse(url: "file:///tmp/a.txt") == nil && Crumbs.parse(url: "not a url") == nil, "a non-web address keeps its plain text")
    // Truncation.
    let deep = Crumbs(host: "example.com", segments: ["one", "two", "three", "four"])
    check(deep.parts(budget: 200, fade: false).count == 5, "a roomy pill shows every part")
    let tight = deep.parts(budget: 26, fade: false)
    check(tight.first == .host("example.com") && tight.last == .segment("four") && tight.contains(.ellipsis), "a tight pill keeps the host and last segment and elides the middle")
    check(deep.parts(budget: 1, fade: false) == [.host("example.com"), .ellipsis, .segment("four")], "below the minimum, host and last segment remain for the view to truncate")
    check(deep.parts(budget: 1, fade: true).count == 5, "a narrow split pane keeps every part and fades instead of eliding")
    check(Crumbs(host: "a.com", segments: ["x"]).parts(budget: 1, fade: false).count == 2, "one segment is never elided")
    check(Crumbs(host: "a.com", segments: []).parts(budget: 0, fade: false) == [.host("a.com")], "a bare host is one part")
    check(deep.spoken == "example.com / one / two / three / four", "the spoken form joins host and segments")
    check(ChromiumTopStripRule.fadesTrailing(split: true, width: 200) && !ChromiumTopStripRule.fadesTrailing(split: false, width: 200), "the narrow-pane fade rule is unchanged")

    // Star.
    typealias Star = ChromiumAddressStar
    let rec = UUID()
    func star(record: UUID? = rec, canSave: Bool = true, fav: Bool = false, priv: Bool = false, new: Bool = false, width: CGFloat = 300) -> Star {
        Star.state(record: record, canSave: canSave, isFavorite: fav, isPrivate: priv, newPage: new, width: width)
    }
    check(star() == .add && star().enabled, "a savable page offers Add to Favorites")
    check(star(fav: true) == .remove && star(fav: true).symbol == "star.fill", "a Favorite offers Remove, drawn filled")
    check(star(canSave: false) == .disabled && star(record: nil) == .disabled, "an unsaveable page's star is disabled")
    check(star(priv: true) == .disabled, "a private window cannot favourite")
    check(star(new: true) == .hidden && star(width: 120) == .hidden, "a new page and a too-narrow pill have no star")
    check(Star.budget(width: 300, star: true) < Star.budget(width: 300, star: false), "the star takes address room")
}
