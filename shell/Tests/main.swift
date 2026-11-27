import Foundation
import Darwin
import AppKit

// A visual edit must preserve imported CSS until its composition actually changes.
var visualDraft = ChromiumBoostDraft(site: "https://example.com", css: "/* user CSS */\nbody { color: red; }\n", fixedSite: "https://example.com")
let originalVisualCSS = visualDraft.css
check(!visualDraft.isDirty, "visual Site Style starts with an unchanged draft")
visualDraft.name = "Renamed"
check(visualDraft.css == originalVisualCSS, "renaming a visual Site Style preserves CSS byte for byte")
visualDraft.site = "https://other.example"
check(visualDraft.saveSite == "https://example.com", "a site-specific visual draft retains its captured origin")
visualDraft.updateStyle { $0.textSize = 150 }
check(BoostStyleBlock.split(visualDraft.css).style.textSize == 150, "visual edits round-trip through the shared managed CSS parser")
check(visualDraft.css.hasSuffix(originalVisualCSS), "visual edits retain the original user CSS after the managed rules")
visualDraft.reset()
check(!visualDraft.isDirty && visualDraft.css == originalVisualCSS, "reset restores the original visual Site Style draft and source")

// Chromium must use the same center/edge interpretation as the native Flare sidebar.
check(SidebarDropAction.at(y: 17, height: 34, folder: false, copy: false) == .split(.right), "Chromium shared drop policy splits the row center")
check(SidebarDropAction.at(y: 0, height: 34, folder: false, copy: false) == .place(.before), "Chromium shared drop policy preserves the upper reorder edge")
check(SidebarDropAction.at(y: 34, height: 34, folder: false, copy: false) == .place(.after), "Chromium shared drop policy preserves the lower reorder edge")
check(SidebarDropAction.at(y: .nan, height: 34, folder: false, copy: false) == nil, "Chromium shared drop policy refuses invalid geometry")

final class Bridge {
    private var handle: UnsafeMutableRawPointer?
    init(_ directory: URL) {
        handle = Array(directory.path.utf8).withUnsafeBufferPointer { flareLayoutCreate($0.baseAddress, $0.count) }
        precondition(handle != nil)
    }
    deinit { flareLayoutDestroy(handle) }
    func raw(_ bytes: [UInt8], count: Int? = nil) -> [String: Any] {
        bytes.withUnsafeBufferPointer { buffer in
            guard let text = flareLayoutExecute(handle, buffer.baseAddress, count ?? buffer.count) else { fatalError("No bridge response") }
            defer { flareLayoutFreeString(text) }
            return try! JSONSerialization.jsonObject(with: Data(String(cString: text).utf8)) as! [String: Any]
        }
    }
    func request(_ operation: String, _ window: UUID, _ fields: [String: Any] = [:]) -> [String: Any] {
        var input = fields
        input["operation"] = operation; input["window"] = window.uuidString
        return raw(Array(try! JSONSerialization.data(withJSONObject: input)))
    }
}
func model(_ response: [String: Any]) -> BrowserModel {
    try! FlareJSON.decoder().decode(BrowserModel.self, from: JSONSerialization.data(withJSONObject: response["layout"]!))
}
func id(_ response: [String: Any]) -> UUID { UUID(uuidString: response["id"] as! String)! }
func ok(_ response: [String: Any]) -> Bool { response["ok"] as? Bool == true }
func code(_ response: [String: Any]) -> String? { (response["error"] as? [String: Any])?["code"] as? String }

let root = FileManager.default.temporaryDirectory.appendingPathComponent("flare-layout-\(UUID())", isDirectory: true)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { if failures == 0 { try? FileManager.default.removeItem(at: root) } else { print("Retained failing fixtures: \(root.path)") } }
let directory = root.appendingPathComponent("layout", isDirectory: true)
let a = UUID(), b = UUID()
var bridge: Bridge? = Bridge(directory)
check(!exists(directory), "connecting to a fresh layout writes nothing")
check(code(bridge!.request("snapshot", a)) == "window", "unregistered windows cannot access layout")
let home = model(bridge!.request("openWindow", a)).selectedWorkspaceID
check(exists(directory.appendingPathComponent(SharedBrowserDocument.fileName)), "first window registration persists the initial Space identity")
check(ok(bridge!.request("openWindow", b)), "second window joins the same owner")
let work = id(bridge!.request("createWorkspace", a, ["name": "Work"]))
check(model(bridge!.request("snapshot", a)).selectedWorkspaceID == work, "creating a Space selects it in the originating window")
check(model(bridge!.request("snapshot", b)).selectedWorkspaceID == home, "another window retains independent Space selection")
check(model(bridge!.request("snapshot", b)).workspaces.count == 2, "Spaces are shared across windows")
let first = id(bridge!.request("createTab", a, ["url":"https://user:secret@example.com/a?q=1#frag", "title":"First\nPage"]))
let second = id(bridge!.request("createTab", a, ["url":"https://example.com/b", "title":"Second"]))
var view = model(bridge!.request("snapshot", a))
check(view.currentWorkspace.tabs[0].url == "https://example.com/a?q=1#frag", "saved URLs remove credentials and retain page identity")
check(view.currentWorkspace.tabs[0].title == "FirstPage", "the domain cleans live titles")
check(ok(bridge!.request("selectTab", a, ["id": first.uuidString])), "select an owned page")
check(ok(bridge!.request("selectWorkspace", b, ["id": work.uuidString])), "second window can select a shared Space")
check(ok(bridge!.request("selectTab", b, ["id": second.uuidString])), "second window selects a different shared page")
check(model(bridge!.request("snapshot", a)).currentWorkspace.selectedID == first, "tab selection remains window-owned")
check(model(bridge!.request("snapshot", b)).currentWorkspace.selectedID == second, "other window retains its own selected page")
check(ok(bridge!.request("favorite", a, ["id":first.uuidString,"url":"https://example.com/a"])), "favorite uses the existing domain action")
check(model(bridge!.request("snapshot", a)).currentFavorites.map(\.id) == [first], "favorites belong to their Space")
_ = bridge!.request("selectWorkspace", b, ["id":home.uuidString])
check(model(bridge!.request("snapshot", b)).currentFavorites.isEmpty, "other Spaces have independent favorite tiles")
check(ok(bridge!.request("move", a, ["id":first.uuidString,"target":home.uuidString])), "moving a favorite uses its domain owner")
check(model(bridge!.request("snapshot", b)).currentFavorites.map(\.id) == [first], "favorite identity and ownership move together")
check(ok(bridge!.request("pin", a, ["id":second.uuidString,"url":"https://example.com/b"])), "pinning reuses the existing pin tree")
check(model(bridge!.request("snapshot", a)).currentWorkspace.pinnedPages.map(\.id) == [second], "pinned page is stored in its Space tree")
let third = id(bridge!.request("createTab", a, ["url":"https://example.com/c"]))
check(ok(bridge!.request("closeTab", a, ["id":third.uuidString])), "regular close archives the page")
view = model(bridge!.request("snapshot", a))
check(view.archive.map(\.id) == [third] && view.location(of:third) == .archived, "archive preserves the page UUID")
check(!ok(bridge!.request("createTab", a, ["url":"javascript:alert(1)"])), "unsupported saved addresses are refused")
check(!ok(bridge!.request("createTab", a, ["url":"https://example.com/"+String(repeating:"a",count:9000)])), "domain URL bound is enforced")
check(code(bridge!.request("invented", a)) == "request", "unknown operations fail explicitly")
check(code(bridge!.raw(Array("not JSON".utf8))) == "request", "malformed requests fail explicitly")
check(code(bridge!.raw([0],count:1_048_577)) == "request", "oversized requests are refused before dereferencing the byte range")
check(code(bridge!.request("selectTab", a, ["id":first.uuidString])) == "page", "a Space cannot select another Space's favorite")

// Independent connections for a canonical path must never cache divergent files.
var peer: Bridge? = Bridge(directory.appendingPathComponent("../layout"))
check(ok(peer!.request("renameWorkspace", b, ["id":home.uuidString,"name":"Personal"])), "another connection reuses the same registered windows")
check(model(bridge!.request("snapshot", a)).workspace(home)?.name == "Personal", "connection writes publish through one document owner")
check(ok(bridge!.request("renameWorkspace", a, ["id":work.uuidString,"name":"Projects"])), "first connection can edit after a peer write")
check(model(peer!.request("snapshot", b)).workspace(work)?.name == "Projects", "interleaved writes retain both edits")
check(ok(bridge!.request("closeWindow", a)) && ok(peer!.request("closeWindow", b)), "closing windows saves presentation without closing shared pages")
peer = nil; bridge = nil
bridge = Bridge(directory)
let restored = model(bridge!.request("openWindow", a))
check(restored.workspace(home)?.name == "Personal" && restored.workspace(work)?.name == "Projects", "shared Spaces survive owner release and restart")
check(restored.currentWorkspace.id == work, "window Space selection survives restart")
check(restored.workspace(home)?.favorites.first?.id == first && restored.workspace(work)?.pinnedPages.first?.id == second, "saved page placement and identity survive restart")
check(model(bridge!.request("snapshot", a)).archive.first?.id == third, "archive survives restart (the full snapshot carries the Archive)")
_ = bridge!.request("openWindow", b)
check(model(bridge!.request("snapshot", b)).currentWorkspace.id == home, "second window restores its independent selection")

// A failed shared write never publishes a candidate to either connection.
let failing = freshDirectory(root,"failed-save")
let f = Bridge(failing), fw = UUID()
_ = f.request("openWindow",fw)
let baseline = model(f.request("snapshot",fw))
try FileManager.default.removeItem(at:failing.appendingPathComponent(SharedBrowserDocument.fileName))
try FileManager.default.createDirectory(at:failing.appendingPathComponent(SharedBrowserDocument.fileName),withIntermediateDirectories:true)
check(!ok(f.request("createWorkspace",fw,["name":"Lost"])), "failed shared save reports failure")
check(model(f.request("snapshot",fw)) == baseline, "failed shared save leaves memory unchanged")

// Selection failure after a committed shared edit is a warning, not a false rollback.
let warningDir = freshDirectory(root,"selection-warning"), warningWindow = UUID()
let warning = Bridge(warningDir)
_ = warning.request("openWindow",warningWindow)
try FileManager.default.removeItem(at:warningDir.appendingPathComponent("windows"))
write("blocked",to:warningDir.appendingPathComponent("windows"))
let committed = warning.request("createWorkspace",warningWindow,["name":"Saved"])
check(ok(committed) && (committed["warnings"] as? [String])?.count == 1, "partial presentation-save failure reports the committed shared result")
let disk = try FlareJSON.decoder().decode(SharedBrowserDocument.self,from:Data(contentsOf:warningDir.appendingPathComponent(SharedBrowserDocument.fileName)))
check(disk.layout.workspaces.last?.name == "Saved", "warning still corresponds to actual committed shared facts")
let beforeSelect = model(warning.request("snapshot",warningWindow)).selectedWorkspaceID
check(!ok(warning.request("selectWorkspace",warningWindow,["id":disk.layout.workspaces.first!.id.uuidString])), "failed window-only selection save is refused")
check(model(warning.request("snapshot",warningWindow)).selectedWorkspaceID == beforeSelect, "failed window selection leaves presentation unchanged")

let brokenDir = freshDirectory(root,"unreadable"), original = Data("{not a document".utf8)
try original.write(to:brokenDir.appendingPathComponent(SharedBrowserDocument.fileName))
let broken = Bridge(brokenDir)
check(code(broken.request("openWindow",UUID())) == "unreadable", "unreadable shared layout blocks mutations")
let retainedOriginal = try Data(contentsOf:brokenDir.appendingPathComponent(SharedBrowserDocument.fileName))
check(retainedOriginal == original, "unreadable original remains byte-identical")
check(files(in:brokenDir) == [SharedBrowserDocument.fileName], "blocked load creates no preservation copy or replacement")

let futureDir = freshDirectory(root,"future-version")
var futureObject = try JSONSerialization.jsonObject(with:FlareJSON.encoder().encode(disk)) as! [String:Any]
futureObject["version"] = 99
let futureBytes = try JSONSerialization.data(withJSONObject:futureObject)
try futureBytes.write(to:futureDir.appendingPathComponent(SharedBrowserDocument.fileName))
let future = Bridge(futureDir)
check(code(future.request("openWindow",UUID())) == "unreadable", "a future document version blocks edits")
check(bytes(futureDir.appendingPathComponent(SharedBrowserDocument.fileName)) == futureBytes, "a future document remains byte-identical")

let corruptSelectionDir = root.appendingPathComponent("corrupt-selection"), corruptWindow = UUID()
let corruptSelection = Bridge(corruptSelectionDir)
_ = corruptSelection.request("openWindow",corruptWindow)
_ = corruptSelection.request("closeWindow",corruptWindow)
let selectionFile = corruptSelectionDir.appendingPathComponent("windows").appendingPathComponent(corruptWindow.uuidString).appendingPathComponent(WindowSelectionDocument.fileName)
write("broken selection",to:selectionFile)
check(code(corruptSelection.request("openWindow",corruptWindow)) == "unreadable", "an unreadable window selection cannot be replaced by defaults")
check(bytes(selectionFile) == Data("broken selection".utf8), "unreadable window selection is preserved byte-for-byte")
check(ok(corruptSelection.request("openWindow",UUID())), "one damaged window selection does not block another window")

let blank = id(bridge!.request("createTab",a))
check(ok(bridge!.request("closeTab",a,["id":blank.uuidString])), "blank tabs close without a fabricated archive URL")
check(model(bridge!.request("snapshot",a)).location(of:blank) == nil, "blank close removes the placeholder record")
check(code(bridge!.request("updateTab",a,["id":third.uuidString,"url":"https://example.com/resurrect"])) == "page", "late updates cannot revive an archived tab")
check(ok(bridge!.request("updateTab",a,["id":second.uuidString,"url":"https://example.com/current","title":"Updated\nTitle"])), "live pinned titles can update")
check(model(bridge!.request("snapshot",a)).savedPage(second)?.title == "UpdatedTitle", "memory and disk use the same clean live title")
let beforeActivity = Date()
_ = bridge!.request("selectWorkspace",a,["id":work.uuidString])
let activePage = id(bridge!.request("createTab",a,["url":"https://example.com/activity"]))
_ = bridge!.request("selectTab",a,["id":activePage.uuidString])
let activityDisk = try FlareJSON.decoder().decode(SharedBrowserDocument.self,from:Data(contentsOf:directory.appendingPathComponent(SharedBrowserDocument.fileName)))
check(activityDisk.layout.workspace(work)!.tabs.first(where:{$0.id == activePage})!.lastActiveAt >= beforeActivity, "selection activity reaches the shared document for auto-archive")

let initialDir = root.appendingPathComponent("initial-selection"), initialA = UUID(), initialB = UUID()
var initialOwner: Bridge? = Bridge(initialDir)
let initialHome = model(initialOwner!.request("openWindow",initialA)).selectedWorkspaceID
_ = initialOwner!.request("openWindow",initialB)
_ = initialOwner!.request("createWorkspace",initialA,["name":"Changed elsewhere"])
initialOwner = nil
initialOwner = Bridge(initialDir)
check(model(initialOwner!.request("openWindow",initialB)).selectedWorkspaceID == initialHome, "an untouched window retains its initial Space after owner release without closeWindow")

let capacity = Bridge(root.appendingPathComponent("capacity")), cw = UUID()
_ = capacity.request("openWindow",cw)
for n in 1..<BrowserModel.maxWorkspaces { check(ok(capacity.request("createWorkspace",cw,["name":"Space \(n)"])), "Space below the domain cap saves") }
check(!ok(capacity.request("createWorkspace",cw,["name":"Over cap"])), "Space cap cannot be bypassed through the bridge")
check(model(capacity.request("snapshot",cw)).workspaces.count == BrowserModel.maxWorkspaces, "refused Space creation changes nothing")
for _ in 1..<WindowDocument.maxWindows { check(ok(capacity.request("openWindow",UUID())), "window below capacity opens") }
check(code(capacity.request("openWindow",UUID())) == "capacity", "live window bound is enforced")
// Native presentation owns only identifiers and a current-Space projection.
let nativeDir = root.appendingPathComponent("native-presentation"), candidate = UUID()
var nativeOwner: Bridge? = Bridge(nativeDir)
let nativeWindow = id(nativeOwner!.request("nativeWindow",candidate,["primary":true]))
check(nativeWindow == candidate,"first native window persists its supplied identity")
let nativeHome = model(nativeOwner!.request("snapshot",nativeWindow)).selectedWorkspaceID
let visible = id(nativeOwner!.request("createTab",nativeWindow,["url":"https://example.com/visible"]))
let otherSpace = id(nativeOwner!.request("createWorkspace",nativeWindow,["name":"Other"]))
_ = nativeOwner!.request("selectWorkspace",nativeWindow,["id":nativeHome.uuidString])
let background = id(nativeOwner!.request("createTab",nativeWindow,["url":"https://example.com/background","target":otherSpace.uuidString,"select":false]))
let unchanged = model(nativeOwner!.request("snapshot",nativeWindow))
check(unchanged.selectedWorkspaceID == nativeHome && unchanged.currentWorkspace.selectedID == visible,"background registration preserves the window's Space and tab selection")
check(unchanged.workspace(otherSpace)?.tabs.contains(where:{$0.id == background}) == true,"background registration uses the explicit destination Space")
let pageInfo = nativeOwner!.request("pageInfo",nativeWindow,["id":background.uuidString])["page"] as! [String:Any]
check(pageInfo["workspace"] as? String == otherSpace.uuidString && pageInfo["canLoad"] as? Bool == true,"page lookup returns the domain owner's identity and load capability")
let projection = nativeOwner!.request("snapshot",nativeWindow,["sidebar":true])
check(projection["layout"] == nil && projection["splits"] != nil,"sidebar projection omits the full page model while retaining canonical split identities")
let encodedProjection = String(data:try JSONSerialization.data(withJSONObject:projection),encoding:.utf8)!
check(!encodedProjection.contains("https://example.com/background") && encodedProjection.contains("Other"),"sidebar receives other Space names without their page addresses")
let sidebarFacts = projection["sidebar"] as? [String:Any] ?? projection
let previewData = try JSONSerialization.data(withJSONObject: sidebarFacts)
if let presentation = try? JSONDecoder().decode(ChromiumSidebarLayout.self, from: previewData) {
    check(presentation.neighbors.map(\.id) == [otherSpace], "swipe presentation includes only adjacent Spaces")
    check(presentation.neighbors.first?.tabs.map(\.id) == [background], "swipe presentation preserves inactive page identities")
    check(presentation.neighbors.first?.tabs.first?.host == "example.com", "swipe presentation carries display host without navigation address")
} else { check(false, "sidebar projection decodes as the pager presentation") }
_ = nativeOwner!.request("pin",nativeWindow,["id":visible.uuidString,"url":"https://example.com/visible"])
check(ok(nativeOwner!.request("unpin",nativeWindow,["id":visible.uuidString])),"unpin uses the existing domain operation")
check(model(nativeOwner!.request("snapshot",nativeWindow)).currentWorkspace.tabs.contains(where:{$0.id == visible}),"unpin preserves the stored page identity")
_ = nativeOwner!.request("favorite",nativeWindow,["id":visible.uuidString,"url":"https://example.com/visible"])
func livePageSpaces() -> [String: String]? {
    nativeOwner!.request("pageWorkspaces", nativeWindow, [
        "ids": [visible, background, UUID()].map(\.uuidString),
    ])["pageWorkspaces"] as? [String: String]
}
check(livePageSpaces() == [visible.uuidString: nativeHome.uuidString, background.uuidString: otherSpace.uuidString],
      "one sidebar lookup resolves both a Favorite and a background tab in their owning Spaces")
check(ok(nativeOwner!.request("unfavorite",nativeWindow,["id":visible.uuidString])),"unfavorite uses the existing domain operation")
_ = nativeOwner!.request("closeTab",nativeWindow,["id":visible.uuidString])
check(code(nativeOwner!.request("pageInfo",nativeWindow,["id":visible.uuidString])) == "missingPage","archived pages cannot be loaded as current stored pages")
check(livePageSpaces() == [background.uuidString: otherSpace.uuidString], "the sidebar lookup omits archived and unknown records")
_ = nativeOwner!.request("closeWindow",nativeWindow)
nativeOwner = nil
nativeOwner = Bridge(nativeDir)
check(id(nativeOwner!.request("nativeWindow",UUID(),["primary":true])) == nativeWindow,"primary native identity survives bridge destruction and restart")
let auxiliary = UUID()
check(id(nativeOwner!.request("nativeWindow",auxiliary,["primary":false])) == auxiliary,"additional windows keep their own selection identity")
// Browser transfer uses the same parsers, plan and export renderer as WebKit.
let transferDir = root.appendingPathComponent("browser-transfer"), importA = UUID(), importB = UUID()
var transfer:Bridge? = Bridge(transferDir)
let transferHome = model(transfer!.request("openWindow",importA)).selectedWorkspaceID
_ = transfer!.request("openWindow",importB)
let beforeImport = bytes(transferDir.appendingPathComponent(SharedBrowserDocument.fileName))
let bookmarkFile = root.appendingPathComponent("Bookmarks")
let chromeBookmarks = Data(#"{"roots":{"bookmark_bar":{"type":"folder","name":"Bar & Work","children":[{"type":"url","name":"A <B>","url":"https://user:secret@example.com/a?q=1&b=2#frag"},{"type":"url","name":"Unsafe","url":"javascript:alert(1)"}]}}}"#.utf8)
try chromeBookmarks.write(to:bookmarkFile)
let brokenHistory = root.appendingPathComponent("unsupported-history")
write("not a history database",to:brokenHistory)
let bookmarkOnlyProfile = BrowserImportProfile(source:.chrome,name:"Fixture",directory:root,structure:bookmarkFile,history:brokenHistory)
check(BrowserImporter.preview(bookmarkOnlyProfile,includeHistory:false).problems.isEmpty,"bookmark-only profile preview does not try to read the history database")
check(!BrowserImporter.preview(bookmarkOnlyProfile).problems.isEmpty,"the same invalid history is reported when history reading is requested")
let stagedReply = transfer!.request("previewImportFile",importA,["path":bookmarkFile.path])
let staged = stagedReply["importPreview"] as! [String:Any], token = staged["token"] as! String
check(staged["spaces"] as? Int == 1 && staged["pages"] as? Int == 1 && staged["skipped"] as? Int == 1,"bookmark preview counts accepted and refused addresses")
check(bytes(transferDir.appendingPathComponent(SharedBrowserDocument.fileName)) == beforeImport,"preview never writes the shared layout")
check(bytes(bookmarkFile) == chromeBookmarks,"preview leaves the source bookmark file byte-identical")
check(code(transfer!.request("commitImport",importB,["token":token])) == "preview","another window cannot commit an import preview")
write("source changed after preview",to:bookmarkFile)
let imported = transfer!.request("commitImport",importA,["token":token])
let importReport = imported["importReport"] as! [String:Any]
check(importReport["spaces"] as? Int == 1 && importReport["pages"] as? Int == 1,"commit uses the selected preview facts rather than rereading a changed file")
let importedModel = model(imported)
check(importedModel.selectedWorkspaceID == transferHome,"import preserves the originating window's current Space")
check(model(transfer!.request("snapshot",importB)).workspaces.count == 2,"import publishes new Spaces to the other window")
let importedPage = importedModel.workspaces.last!.pinnedPages.first!
check(importedPage.url == "https://example.com/a?q=1&b=2#frag","import sanitizes credentials and preserves query and fragment")
check(importedPage.title == "A <B>" && importedModel.workspaces.last!.pinTree.count == 1,"import retains folder structure and source titles")
check(code(transfer!.request("commitImport",importA,["token":token])) == "preview","a committed import token cannot duplicate its pages")
let exportReply = transfer!.request("exportBookmarks",importA)
let html = exportReply["bookmarksHTML"] as! String
check(html.contains("q=1&amp;b=2#frag") && html.contains("A &lt;B&gt;") && !html.contains("user:secret"),"bookmark export escapes markup and excludes credentials")
if case .success(let parsed) = BookmarkFile.html(Data(html.utf8)) {
    check(parsed.reduce(0) { $0 + $1.pageCount } == 1,"exported HTML round-trips through the actual bookmark reader")
} else { check(false,"exported bookmark HTML can be read") }
try chromeBookmarks.write(to:bookmarkFile)
let cancelToken = (transfer!.request("previewImportFile",importA,["path":bookmarkFile.path])["importPreview"] as! [String:Any])["token"] as! String
_ = transfer!.request("cancelImport",importA)
check(code(transfer!.request("commitImport",importA,["token":cancelToken])) == "preview","cancel drops the preview's commit authority")
let retryToken = (transfer!.request("previewImportFile",importA,["path":bookmarkFile.path])["importPreview"] as! [String:Any])["token"] as! String
let transferFile = transferDir.appendingPathComponent(SharedBrowserDocument.fileName)
let transferBackup = transferDir.appendingPathComponent("document.fixture-backup")
try FileManager.default.moveItem(at:transferFile,to:transferBackup)
try FileManager.default.createDirectory(at:transferFile,withIntermediateDirectories:false)
let failedImport = transfer!.request("commitImport",importA,["token":retryToken])
check(!ok(failedImport) && model(transfer!.request("snapshot",importB)).workspaces.count == 2,"failed import persistence changes no window's shared document")
try FileManager.default.removeItem(at:transferFile)
try FileManager.default.moveItem(at:transferBackup,to:transferFile)
check(ok(transfer!.request("commitImport",importA,["token":retryToken])),"a failed save retains the preview for a successful retry")
_ = transfer!.request("closeWindow",importA); _ = transfer!.request("closeWindow",importB)
transfer = nil; transfer = Bridge(transferDir)
let importedRestart = model(transfer!.request("openWindow",importA))
check(importedRestart.workspaces.count == 3 && importedRestart.workspaces[1].pinnedPages.first?.id == importedPage.id,"imported page identity survives owner destruction and restart")
check(code(transfer!.request("previewImportFile",importA,["path":"relative-bookmarks"])) == "path","import refuses ambiguous relative paths")
let replan = Bridge(root.appendingPathComponent("import-replan")), replanA = UUID(), replanB = UUID()
_ = replan.request("openWindow",replanA); _ = replan.request("openWindow",replanB)
for n in 1..<(BrowserModel.maxWorkspaces-1) { precondition(ok(replan.request("createWorkspace",replanB,["name":"Space \(n)"]))) }
let capacityPreview = replan.request("previewImportFile",replanA,["path":bookmarkFile.path])["importPreview"] as! [String:Any]
check(capacityPreview["spaces"] as? Int == 1,"preview accounts for the currently available Space capacity")
_ = replan.request("createWorkspace",replanB,["name":"Last slot"])
let changedCapacity = replan.request("commitImport",replanA,["token":capacityPreview["token"]!])["importReport"] as! [String:Any]
check(changedCapacity["spaces"] as? Int == 0 && changedCapacity["skipped"] as? Int == 2,"commit rechecks capacity changed by another window and reports omitted pages")
MainActor.assumeIsolated {
    _ = NSApplication.shared
    let parent = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    parent.isReleasedWhenClosed = false
    var commits = 0, cancellations = 0, count = 2
    weak var released:ChromiumImportPanel?
    autoreleasepool {
    var panel:ChromiumImportPanel? = ChromiumImportPanel(windowID:UUID(),parent:parent,count:{ count },perform:{ _ in
        commits += 1
        return ImportReport(spaces:1,pages:1)
    },cancel:{ cancellations += 1 })
    panel!.model.chooseFile(bookmarkFile)
    check(spin(timeout:5) { !panel!.model.isLoading && panel!.model.preview != nil },"shared import form reads an explicitly chosen fixture asynchronously")
    check(panel!.model.preview?.history.isEmpty == true,"Chromium import form does not invent imported history")
    panel!.model.run(using:{ panel!.perform($0,spaces:$1,history:$2) },allowHistory:false)
    check(commits == 1 && panel!.model.reportHasProblem == false,"shared form commits through its destination and reports success")
    count = 3
    NotificationCenter.default.post(name:NSNotification.Name("FlareChromiumLayoutDidChange"),object:nil)
    check(panel!.workspaceCount == 3,"open import form follows shared Space capacity changes")
    let snapshot = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("build/chromium/import-form.png")
    if let view = panel!.window.contentView {
        view.layoutSubtreeIfNeeded()
        if let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
            view.cacheDisplay(in:view.bounds,to:bitmap)
            try? bitmap.representation(using:.png,properties:[:])?.write(to:snapshot)
        }
    }
    released = panel
    panel!.window.close()
    let preview = BrowserImporter.previewFile(bookmarkFile)
    let stale = panel!.perform(preview,spaces:true,history:false)
    check(commits == 1 && !stale.problems.isEmpty && cancellations == 1,"closing import cancels its work and rejects late commit actions")
    panel = nil
    }
    check(spin(timeout:2) { released == nil },"closed Chromium import controller releases its hosted view and owner closures")
    released = nil
    let canceledModel = BrowserImportViewModel(readsHistory:false)
    canceledModel.chooseFile(bookmarkFile)
    canceledModel.cancel()
    check(!spin(timeout:0.15) { canceledModel.preview != nil },"a canceled file read cannot publish a late preview")
    canceledModel.chooseFile(bookmarkFile)
    _ = spin(timeout:5) { !canceledModel.isLoading }
    canceledModel.run(using:{ _,_,_ in ImportReport(problems:["Fixture save failed"]) },allowHistory:false)
    check(canceledModel.reportHasProblem && canceledModel.report?.contains("Fixture save failed") == true,"shared form presents destination failures as warnings rather than success")
    parent.close()
}
// Shared appearance must not rewrite window presentation or live page facts.
let appearanceDir = root.appendingPathComponent("workspace-appearance"), appearanceA = UUID(), appearanceB = UUID()
var appearanceOwner:Bridge? = Bridge(appearanceDir)
let appearanceHome = model(appearanceOwner!.request("openWindow",appearanceA)).selectedWorkspaceID
_ = appearanceOwner!.request("openWindow",appearanceB)
let appearanceOther = id(appearanceOwner!.request("createWorkspace",appearanceB,["name":"Work"]))
let appearancePage = id(appearanceOwner!.request("createTab",appearanceA,["url":"https://appearance.example/","title":"Retain me"]))
let aSelectionFile = appearanceDir.appendingPathComponent("windows/"+appearanceA.uuidString+"/"+WindowSelectionDocument.fileName)
let bSelectionFile = appearanceDir.appendingPathComponent("windows/"+appearanceB.uuidString+"/"+WindowSelectionDocument.fileName)
let aBefore = bytes(aSelectionFile), bBefore = bytes(bSelectionFile)
let appearanceBefore = model(appearanceOwner!.request("snapshot",appearanceA))
var customTheme = WorkspaceTheme(primary:"#223344",secondary:"#AABBCC",intensity:0.5,finish:.solid)
customTheme.pattern = .dots; customTheme.textureStrength = 0.3; customTheme.appearance = .dark
let themeObject = try JSONSerialization.jsonObject(with:FlareJSON.encoder().encode(customTheme))
check(ok(appearanceOwner!.request("setWorkspaceTheme",appearanceA,["id":appearanceHome.uuidString,"theme":themeObject])),"workspace theme edits use the existing normalized domain")
check(model(appearanceOwner!.request("snapshot",appearanceB)).workspace(appearanceHome)?.theme == customTheme,"theme changes are shared with another window")
check(bytes(aSelectionFile) == aBefore && bytes(bSelectionFile) == bBefore,"appearance edits preserve both selection documents byte-for-byte")
let appearanceAfter = model(appearanceOwner!.request("snapshot",appearanceA))
check(appearanceAfter.workspace(appearanceHome)?.tabs == appearanceBefore.workspace(appearanceHome)?.tabs && appearanceAfter.selectedID == appearancePage,"theme edits preserve page identity, activity and selection")
check(model(appearanceOwner!.request("snapshot",appearanceB)).selectedWorkspaceID == appearanceOther,"a theme edit does not switch the other window's Space")
check(ok(appearanceOwner!.request("setWorkspaceGlyph",appearanceA,["id":appearanceHome.uuidString,"glyph":"code"])) && model(appearanceOwner!.request("snapshot",appearanceB)).workspace(appearanceHome)?.glyph == .code,"Space glyph is shared without changing its theme")
check(code(appearanceOwner!.request("setWorkspaceGlyph",appearanceA,["id":appearanceHome.uuidString,"glyph":"unknown-system-symbol"])) == "glyph","unknown glyph mutations are rejected instead of silently clearing the icon")
check(ok(appearanceOwner!.request("setWorkspaceIcon",appearanceA,["id":appearanceHome.uuidString,"icon":"R"])) && model(appearanceOwner!.request("snapshot",appearanceA)).workspace(appearanceHome)?.theme == customTheme,"letter icon changes retain the custom theme")
check(code(appearanceOwner!.request("setWorkspaceIcon",appearanceA,["id":appearanceHome.uuidString,"icon":"Too long"])) == "icon","icon edits enforce the existing single-character domain")
check(!ok(appearanceOwner!.request("setWorkspaceTheme",appearanceA,["id":UUID().uuidString,"theme":themeObject])),"appearance cannot be assigned to a missing Space")
let appearanceFile = appearanceDir.appendingPathComponent(SharedBrowserDocument.fileName), appearanceBackup = appearanceDir.appendingPathComponent("appearance.fixture-backup")
try FileManager.default.moveItem(at:appearanceFile,to:appearanceBackup)
try FileManager.default.createDirectory(at:appearanceFile,withIntermediateDirectories:false)
check(!ok(appearanceOwner!.request("setWorkspaceTheme",appearanceA,["id":appearanceHome.uuidString,"theme":NSNull()])) && model(appearanceOwner!.request("snapshot",appearanceB)).workspace(appearanceHome)?.theme == customTheme,"a failed theme save leaves the shared appearance unchanged")
try FileManager.default.removeItem(at:appearanceFile); try FileManager.default.moveItem(at:appearanceBackup,to:appearanceFile)
_ = appearanceOwner!.request("closeWindow",appearanceA); _ = appearanceOwner!.request("closeWindow",appearanceB)
appearanceOwner = nil; appearanceOwner = Bridge(appearanceDir)
let appearanceRestored = model(appearanceOwner!.request("openWindow",appearanceA))
check(appearanceRestored.workspace(appearanceHome)?.theme == customTheme && appearanceRestored.workspace(appearanceHome)?.glyph == .code && appearanceRestored.workspace(appearanceHome)?.icon == "R","theme, pattern, appearance and icon survive owner release and restart")
check(ok(appearanceOwner!.request("setWorkspaceTheme",appearanceA,["id":appearanceHome.uuidString,"theme":NSNull()])) && model(appearanceOwner!.request("snapshot",appearanceA)).workspace(appearanceHome)?.theme == nil,"resetting a theme restores inheritance without removing Space identity")
check(ok(appearanceOwner!.request("setWorkspaceGlyph",appearanceA,["id":appearanceHome.uuidString,"glyph":NSNull()])) && model(appearanceOwner!.request("snapshot",appearanceA)).workspace(appearanceHome)?.icon == "R","clearing the symbol returns to the saved letter")
// Archive restores go through the same atomic owner as close and tab placement.
let archiveDir = root.appendingPathComponent("native-archive"), archiveA = UUID(), archiveB = UUID()
var archiveOwner:Bridge? = Bridge(archiveDir)
let archiveHome = model(archiveOwner!.request("openWindow",archiveA)).selectedWorkspaceID
_ = archiveOwner!.request("openWindow",archiveB)
check(archiveOwner!.request("archiveStatus",archiveA)["canReopen"] as? Bool == false,"a fresh archive cannot reopen a page")
check(code(archiveOwner!.request("reopenClosed",archiveA)) == "emptyArchive","empty archive refuses without falling back to Chromium restore history")
let archivedPage = id(archiveOwner!.request("createTab",archiveA,["url":"https://archive.example/path?q=1#position","title":"Closed page"]))
_ = archiveOwner!.request("closeTab",archiveA,["id":archivedPage.uuidString])
let archiveOther = id(archiveOwner!.request("createWorkspace",archiveB,["name":"Independent"]))
_ = archiveOwner!.request("selectWorkspace",archiveA,["id":archiveOther.uuidString])
check(archiveOwner!.request("archiveStatus",archiveB)["canReopen"] as? Bool == true,"the archive is shared across windows")
let reopened = archiveOwner!.request("reopenClosed",archiveA)
check(ok(reopened) && id(reopened) == archivedPage,"reopen restores the original page UUID")
let archiveAfter = model(archiveOwner!.request("snapshot",archiveA))
check(archiveAfter.selectedWorkspaceID == archiveHome && archiveAfter.selectedID == archivedPage,"reopen selects the page in its original Space")
check(archiveAfter.archive.isEmpty && archiveAfter.currentWorkspace.tabs.first(where:{$0.id == archivedPage})?.url == "https://archive.example/path?q=1#position","restore moves the exact address out of the archive once")
check(model(archiveOwner!.request("snapshot",archiveB)).selectedWorkspaceID == archiveOther,"another window retains its independent selection after restore")
check(!ok(archiveOwner!.request("restoreArchived",archiveA,["id":archivedPage.uuidString])),"a restored entry cannot be restored twice")
_ = archiveOwner!.request("closeTab",archiveA,["id":archivedPage.uuidString])
let archiveBeforeFailure = model(archiveOwner!.request("snapshot",archiveA))
let archiveFile = archiveDir.appendingPathComponent(SharedBrowserDocument.fileName), archiveBackup = archiveDir.appendingPathComponent("archive.fixture-backup")
try FileManager.default.moveItem(at:archiveFile,to:archiveBackup)
try FileManager.default.createDirectory(at:archiveFile,withIntermediateDirectories:false)
check(!ok(archiveOwner!.request("reopenClosed",archiveA)) && model(archiveOwner!.request("snapshot",archiveA)) == archiveBeforeFailure,"a failed restore save retains the archive and all selections")
try FileManager.default.removeItem(at:archiveFile); try FileManager.default.moveItem(at:archiveBackup,to:archiveFile)
_ = archiveOwner!.request("closeWindow",archiveA); _ = archiveOwner!.request("closeWindow",archiveB)
archiveOwner = nil; archiveOwner = Bridge(archiveDir)
_ = archiveOwner!.request("openWindow",archiveA)
check(ok(archiveOwner!.request("reopenClosed",archiveA)),"a closed page can be reopened after the owner restarts")
let fullArchiveDir = root.appendingPathComponent("full-archive"), fullArchiveWindow = UUID()
var fullArchiveModel = BrowserModel.fresh()
let fullSpace = fullArchiveModel.selectedWorkspaceID, fullArchivedID = UUID()
fullArchiveModel.workspaces[0].tabs = (0..<BrowserModel.maxTabsPerWorkspace).map { TabRecord(id:UUID(),url:"https://capacity.example/\($0)",title:"Page \($0)") }
fullArchiveModel.archive = [ArchivedTab(id:fullArchivedID,url:"https://capacity.example/closed",title:"Keep archived",archivedAt:Date(),lastActiveAt:Date(),workspaceID:fullSpace,workspaceName:"Home",reason:.closed)]
try DocumentStore<SharedBrowserDocument>(directory:fullArchiveDir).save(SharedBrowserDocument(layout:fullArchiveModel,splits:SplitDocument()))
let fullArchiveOwner = Bridge(fullArchiveDir)
_ = fullArchiveOwner.request("openWindow",fullArchiveWindow)
let fullArchiveBefore = model(fullArchiveOwner.request("snapshot",fullArchiveWindow))
check(!ok(fullArchiveOwner.request("reopenClosed",fullArchiveWindow)) && model(fullArchiveOwner.request("snapshot",fullArchiveWindow)) == fullArchiveBefore,"a full destination retains the archived entry without evicting another page")
// Site Style writing needs no window and saves before memory changes.
let boostDir = root.appendingPathComponent("boosts"), boostWindow = UUID()
var boostOwner: Bridge? = Bridge(boostDir)
let boostCreated = boostOwner!.request("saveBoost", boostWindow, ["name":"Quiet","url":"https://Example.com/path","css":"body{color:red}"])
check(ok(boostCreated), "a new Site Style is saved without an open window")
let boostID = id(boostCreated)
var boostList = boostOwner!.request("listBoosts", boostWindow)["boosts"] as! [[String: Any]]
check(boostList.count == 1 && boostList[0]["origin"] as? String == "https://example.com" && boostList[0]["css"] as? String == "body{color:red}", "the Site Style keeps its site origin and exact CSS")
let boostScript = boostOwner!.request("boostStyle", boostWindow, ["url":"https://example.com/other"])["script"] as? String ?? ""
check(boostScript.contains("body{color:red}"), "a saved Site Style styles pages on its site")
check(!ok(boostOwner!.request("saveBoost", boostWindow, ["name":"Bad","url":"not a site","css":""])), "a Site Style without a web site is refused")
check(!ok(boostOwner!.request("saveBoost", boostWindow, ["name":"  ","url":"https://example.com","css":""])), "a Site Style without a name is refused")
_ = boostOwner!.request("setBoostEnabled", boostWindow, ["id":boostID.uuidString,"select":false])
check(ok(boostOwner!.request("saveBoost", boostWindow, ["id":boostID.uuidString,"name":"Calm","url":"https://example.com","css":"body{color:blue}"])), "an existing Site Style can be edited")
boostList = boostOwner!.request("listBoosts", boostWindow)["boosts"] as! [[String: Any]]
check(boostList.count == 1 && boostList[0]["name"] as? String == "Calm" && boostList[0]["css"] as? String == "body{color:blue}" && boostList[0]["enabled"] as? Bool == false, "editing replaces name and CSS in place and keeps the Site Style switched off")
check(code(boostOwner!.request("saveBoost", boostWindow, ["id":UUID().uuidString,"name":"Gone","url":"https://example.com","css":""])) == "boost", "editing a deleted Site Style fails explicitly")
check(!ok(boostOwner!.request("saveBoost", boostWindow, ["name":"Huge","url":"https://example.com","css":String(repeating:"a",count:BoostLimits.maxCSSBytes + 1)])), "oversized CSS is refused")
let boostFile = boostDir.appendingPathComponent(BoostDocument.fileName), boostBackup = boostDir.appendingPathComponent("boosts.fixture-backup")
try FileManager.default.moveItem(at:boostFile,to:boostBackup)
try FileManager.default.createDirectory(at:boostFile,withIntermediateDirectories:false)
check(!ok(boostOwner!.request("saveBoost", boostWindow, ["name":"Unsaved","url":"https://example.com","css":""])) && (boostOwner!.request("listBoosts", boostWindow)["boosts"] as! [[String: Any]]).count == 1, "a failed save leaves the Site Style list unchanged")
try FileManager.default.removeItem(at:boostFile); try FileManager.default.moveItem(at:boostBackup,to:boostFile)
boostOwner = nil; boostOwner = Bridge(boostDir)
check(((boostOwner!.request("listBoosts", boostWindow)["boosts"] as! [[String: Any]]).first?["name"] as? String) == "Calm", "an edited Site Style is read back after the owner restarts")
// One global switch for Site Styles. Off, the page script carries an empty table, so it removes what it applied.
let globalDir = root.appendingPathComponent("global-boosts"), globalWindow = UUID()
var globalOwner: Bridge? = Bridge(globalDir)
_ = globalOwner!.request("saveBoost", globalWindow, ["name":"Global","url":"https://example.com","css":"body{color:green}"])
func globalScript() -> String { globalOwner!.request("boostStyle", globalWindow, ["url":"https://example.com/x"])["script"] as? String ?? "" }
check(globalScript().contains("body{color:green}"), "Site Styles apply by default")
check(ok(globalOwner!.request("setPowerup", globalWindow, ["name":"boostsEnabled","select":false])), "the global Site Style switch can be turned off")
check(!globalScript().contains("body{color:green}") && globalScript().contains("var table = {}"), "with Site Styles off every page gets an empty table, which removes applied styles")
check((globalOwner!.request("listBoosts", globalWindow)["boosts"] as! [[String: Any]]).first?["enabled"] as? Bool == true, "turning Site Styles off keeps each Site Style's own switch")
globalOwner = nil; globalOwner = Bridge(globalDir)
check(!globalScript().contains("body{color:green}"), "the global switch survives a restart")
_ = globalOwner!.request("setPowerup", globalWindow, ["name":"boostsEnabled","select":true])
check(globalScript().contains("body{color:green}"), "turning Site Styles back on styles pages again without touching any Site Style")

// Website theme data. Off (the default) nothing is sent; on, the page's Space palette is.
let themeDir = root.appendingPathComponent("theme-data"), themeWindow = UUID()
let themeOwner = Bridge(themeDir)
let themeSpace = model(themeOwner.request("openWindow", themeWindow)).selectedWorkspaceID
let themePage = id(themeOwner.request("createTab", themeWindow, ["url":"https://example.com/t","title":"T"]))
func themeScript(_ extra: [String: Any] = [:]) -> String? {
    themeOwner.request("themeStyle", themeWindow, ["id":themePage.uuidString].merging(extra) { $1 })["script"] as? String
}
check(themeScript() == nil && themeScript(["select":false]) == nil, "with the setting off no theme script is sent on load")
check(themeScript(["select":true])?.contains("removeProperty") == true && themeScript(["select":true])?.contains("var p={}") == true, "turning the setting off asks for the removal script, which sets nothing")
_ = themeOwner.request("setWorkspaceTheme", themeWindow, ["id":themeSpace.uuidString,"theme":["primary":"#72626B","secondary":"#8B7A72","intensity":0.35,"finish":"solid","angle":45]])
check(ok(themeOwner.request("setPowerup", themeWindow, ["name":"shareTheme","select":true])), "the theme data setting can be turned on")
let themeOn = themeScript() ?? ""
check(themeOn.contains("--flare-palette-primary") && themeOn.contains("#72626B") && themeOn.contains("#8B7A72"), "with the setting on the page gets the Space palette as CSS variables")
check(themeScript(["isPrivate":true]) == nil && themeScript(["isPrivate":true,"select":true]) == nil, "private windows never receive theme data, even when asked to clear")
check(themeOwner.request("themeStyle", themeWindow, ["id":UUID().uuidString])["script"] == nil, "a page outside any Space receives no theme data")
_ = themeOwner.request("setWorkspaceTheme", themeWindow, ["id":themeSpace.uuidString,"theme":["primary":"#112233","secondary":"#445566","intensity":0.35,"finish":"solid","angle":45]])
check(themeScript()?.contains("#112233") == true && themeScript()?.contains("#72626B") == false, "a changed Space theme reaches the next page script")
_ = themeOwner.request("setPowerup", themeWindow, ["name":"shareTheme","select":false])
check(themeScript() == nil, "turning the setting off stops sending theme data")
// Every frame asks on its own address, so a subframe on another origin gets that origin's Site Style and a frame
// that has none (or is not a web page) gets an empty table that removes whatever it carried.
let frameDir = root.appendingPathComponent("frame-boosts"), frameWindow = UUID()
let frameOwner = Bridge(frameDir)
_ = frameOwner.request("saveBoost", frameWindow, ["name":"Parent","url":"http://127.0.0.1:8080","css":"body{color:rgb(1,2,3)}"])
_ = frameOwner.request("saveBoost", frameWindow, ["name":"Child","url":"http://localhost:8080","css":"body{color:rgb(4,5,6)}"])
func frameScript(_ url: String) -> String { frameOwner.request("boostStyle", frameWindow, ["url":url])["script"] as? String ?? "" }
check(frameScript("http://127.0.0.1:8080/page").contains("rgb(1,2,3)") && !frameScript("http://127.0.0.1:8080/page").contains("rgb(4,5,6)"), "the main frame gets only its own origin's Site Style")
check(frameScript("http://localhost:8080/frame").contains("rgb(4,5,6)") && !frameScript("http://localhost:8080/frame").contains("rgb(1,2,3)"), "a cross-origin subframe gets its own origin's Site Style")
check(frameScript("http://127.0.0.1:8080/pushed?route=2#x").contains("rgb(1,2,3)"), "a later same-document address of the same origin gets the same Site Style")
check(frameScript("about:blank").contains("var table = {}"), "a frame without a web address gets an empty table while any site is styled")
check(frameScript("http://other.test/frame").isEmpty, "a frame on a site this launch never styled gets no script (it can hold no Site Style to remove)")
let unstyledOwner = Bridge(root.appendingPathComponent("frame-boosts-none"))
check(unstyledOwner.request("boostStyle", frameWindow, ["url":"about:blank"])["script"] == nil, "with nothing styled this launch, no frame gets a script")
// The element picker. The page only proposes a selector; the layout owner validates it like typed input.
let pickDir = root.appendingPathComponent("picker"), pickWindow = UUID()
let pickOwner = Bridge(pickDir)
check(pickOwner.request("boostSelector", pickWindow, ["name":"div.card > a:nth-of-type(2)"])["address"] as? String == "div.card > a:nth-of-type(2)", "a picked selector in Zap's grammar is accepted unchanged")
for hostile in ["html", "a, b", "}body{color:red", "a{color:red}", "", "div[onclick=\"x\"]\n", "\\3c script"] {
    check(!ok(pickOwner.request("boostSelector", pickWindow, ["name":hostile])) || (pickOwner.request("boostSelector", pickWindow, ["name":hostile])["address"] as? String) == hostile.trimmingCharacters(in: .whitespacesAndNewlines),
          "a proposed selector is validated, never trusted: \(hostile.debugDescription)")
}
check(code(pickOwner.request("boostSelector", pickWindow, ["name":"a, b"])) == "selector" && code(pickOwner.request("boostSelector", pickWindow, ["name":"}body{"])) == "selector", "refused selectors say so with the selector error code")
let pickToken = "T-\(UUID().uuidString)"
let pickScript = pickOwner.request("boostPickScript", pickWindow, ["name":pickToken])["script"] as? String ?? ""
check(pickScript.contains("window.\(BoostPicker.binding)") && !pickScript.contains("window.flareQuery") && pickScript.contains(pickToken) && pickScript.contains("started: true"), "the picker script reports through its isolated-world binding and carries its single-use token")
check(!pickScript.contains("eval(") && !pickScript.contains("Function(") && !pickScript.contains("innerHTML") && !pickScript.contains("document.write") && !pickScript.contains("webkit"), "the picker script evaluates no text, writes no markup and has no WebKit bridge")
check(!ok(pickOwner.request("boostPickScript", pickWindow, ["name":String(repeating:"x",count:101)])) && !ok(pickOwner.request("boostPickScript", pickWindow)), "a pick without a token, or with an oversized one, gets no script")
let quotedToken = pickOwner.request("boostPickScript", pickWindow, ["name":"x\"];alert(1);//"])["script"] as? String ?? ""
check(quotedToken.contains("var token = [\"x\\\"];alert(1);") && !quotedToken.contains("token = [\"x\"];"), "a token cannot break out of its JSON string literal")
var pickDraft = ChromiumBoostDraft(site: "https://example.com", fixedSite: "https://example.com")
check(pickDraft.addPicked("div.card > a") && pickDraft.composition.style.hidden == ["div.card > a"] && pickDraft.selectorInput.isEmpty, "a picked selector is added to the Zap list and Undo can remove it")
pickDraft.undoLastZap()
check(pickDraft.composition.style.hidden.isEmpty, "Undo removes the picked selector")
check(!pickDraft.addPicked("html") && pickDraft.selectorProblem != nil && pickDraft.selectorInput.isEmpty && pickDraft.composition.style.hidden.isEmpty, "a refused pick reports why and leaves nothing behind")
// Targeted data refresh. The layout owner names the one origin and the storage types to clear.
let scopeDir = root.appendingPathComponent("site-data"), scopeWindow = UUID()
let scopeOwner = Bridge(scopeDir)
func scope(_ url: String, _ kind: String) -> [String: Any] { scopeOwner.request("siteDataScope", scopeWindow, ["url":url,"name":kind]) }
check(scope("https://a.example.com:8443/path?q=1#frag", "cookies")["address"] as? String == "https://a.example.com:8443" && scope("https://a.example.com:8443/path", "cookies")["source"] as? String == "cookies", "the scope is the page's exact origin: scheme, host and port, no path, query or fragment")
check(scope("https://example.com/", "cache")["source"] as? String == "cache_storage" && !ok(scope("https://user:secret@example.com/x", "cache")), "the cache kind clears Cache Storage, and an address with credentials is refused rather than guessed")
check(scope("https://www.example.com/", "cookies")["address"] as? String != scope("https://example.com/", "cookies")["address"] as? String, "a subdomain is a different scope, never the whole registrable site")
for refused in ["about:blank", "chrome://settings", "file:///etc/hosts", "data:text/html,x", "javascript:alert(1)", "http://[::1]:8080/", "not a url", ""] {
    check(!ok(scope(refused, "cookies")) && code(scope(refused, "cookies")) == "url", "no data is cleared for a page without a web origin: \(refused.debugDescription)")
}
check(code(scope("https://example.com/", "history")) == "request" && code(scope("https://example.com/", "")) == "request" && code(scopeOwner.request("siteDataScope", scopeWindow, ["url":"https://example.com/"])) == "request", "only cookies or cache can be cleared")
// Peek decisions use the shared PeekRules and the page's saved place.
let peekDir = root.appendingPathComponent("peek"), peekWindow = UUID()
let peekOwner = Bridge(peekDir)
_ = peekOwner.request("openWindow", peekWindow)
let peekTab = id(peekOwner.request("createTab", peekWindow, ["url":"https://news.example/a"]))
let peekPinned = id(peekOwner.request("createTab", peekWindow, ["url":"https://mail.example/inbox"]))
_ = peekOwner.request("pin", peekWindow, ["id":peekPinned.uuidString,"url":"https://mail.example/inbox"])
func peeks(_ fields: [String: Any]) -> Bool? { peekOwner.request("peekDecision", UUID(), fields)["peek"] as? Bool }
check(peeks(["name":"shift","url":"https://other.example/x"]) == true, "a Shift-click on a web link opens Peek")
check(peeks(["name":"shift","url":"mailto:a@example.com"]) == false, "Peek refuses links that are not web pages")
check(peeks(["name":"shift","url":"https://user:pw@other.example/"]) == false, "Peek refuses links carrying a password")
check(peeks(["name":"link","id":peekPinned.uuidString,"source":"https://mail.example/inbox","url":"https://other.example/x"]) == true, "a pinned page previews links that leave its site")
check(peeks(["name":"link","id":peekPinned.uuidString,"source":"https://mail.example/inbox","url":"https://www.mail.example/thread"]) == false, "a pinned page follows links within its own site")
check(peeks(["name":"link","id":peekTab.uuidString,"source":"https://news.example/a","url":"https://other.example/x"]) == false, "an ordinary tab follows links to other sites")
check(peeks(["name":"link","source":"https://mail.example/inbox","url":"https://other.example/x"]) == false, "a page Flare does not keep never peeks on a plain click")
check(code(peekOwner.request("peekDecision", UUID(), ["url":"https://other.example/x"])) == "request", "a decision needs the kind of click")
// Powerups live in Flare's settings document; Peek follows its two switches.
let powerups = peekOwner.request("powerups", UUID())["powerups"] as? [String: Bool] ?? [:]
check(powerups == ["askPage": false, "linkSummaries": false, "autoLinkSummaries": false, "shiftClickPeek": true, "peekOutgoingLinks": true, "instantLinks": true, "tidyByTopic": false, "tidyTitlesByModel": false, "optionCommandClickQuickWindow": true, "boostsEnabled": true, "shareTheme": false, "autoPiP": true], "Ask on Page, link summaries and topic grouping start off; Peek, Option-Command-click Quick Window and Instant Links start on")
check(ok(peekOwner.request("setPowerup", UUID(), ["name":"askPage","select":true])), "a Powerup can be switched on without a window")
check(code(peekOwner.request("setPowerup", UUID(), ["name":"invented","select":true])) == "request", "an unknown Powerup is refused")
_ = peekOwner.request("setPowerup", UUID(), ["name":"shiftClickPeek","select":false])
check(peeks(["name":"shift","url":"https://other.example/x"]) == false, "Shift-click Peek can be switched off")
_ = peekOwner.request("setPowerup", UUID(), ["name":"peekOutgoingLinks","select":false])
check(peeks(["name":"link","id":peekPinned.uuidString,"source":"https://mail.example/inbox","url":"https://other.example/x"]) == false, "pinned-page Peek can be switched off")
let savedSettings = SettingsStore(directory: peekDir).load()
if case .loaded(let values) = savedSettings {
    check(values.askPageEnabled && !values.shiftClickPeek && !values.peekOutgoingLinks && !values.linkSummaries, "Powerups are saved in Flare's settings file")
} else { check(false, "Powerups are saved in Flare's settings file") }
// Profiles: a window belongs to one profile, and a Space shows only in windows of its profile.
let profileDir = root.appendingPathComponent("profiles"), defaultWindow = UUID()
var profileOwner: Bridge? = Bridge(profileDir)
let profileHome = model(profileOwner!.request("openWindow", defaultWindow)).selectedWorkspaceID
let workSpace = id(profileOwner!.request("createWorkspace", defaultWindow, ["name":"Work"]))
_ = profileOwner!.request("selectWorkspace", defaultWindow, ["id":profileHome.uuidString])
let workProfileReply = profileOwner!.request("createProfile", UUID(), ["name":"Work"])
check(ok(workProfileReply), "a profile can be created without a window")
let workProfile = id(workProfileReply)
check(code(profileOwner!.request("createProfile", UUID(), ["name":"default"])) == "profile", "the Default name is reserved")
check(ok(profileOwner!.request("assignProfile", UUID(), ["id":workSpace.uuidString,"profile":workProfile.uuidString])), "a Space can be given a profile")
check(code(profileOwner!.request("assignProfile", UUID(), ["id":UUID().uuidString,"profile":workProfile.uuidString])) == "model", "an unknown Space cannot be given a profile")
check(code(profileOwner!.request("selectWorkspace", defaultWindow, ["id":workSpace.uuidString])) == "profile", "a Default window refuses a Space of another profile")
check(model(profileOwner!.request("snapshot", defaultWindow)).selectedWorkspaceID == profileHome, "the refusal leaves the window's Space unchanged")
let workWindowReply = profileOwner!.request("nativeWindow", UUID(), ["primary":false,"profile":workProfile.uuidString,"target":workSpace.uuidString])
check(ok(workWindowReply) && model(workWindowReply).selectedWorkspaceID == workSpace, "a window opened for a profile starts on the requested Space")
let workWindow = id(workWindowReply)
check(code(profileOwner!.request("selectWorkspace", workWindow, ["id":profileHome.uuidString])) == "profile", "a profile window refuses a Default Space")
let sidebarReply = profileOwner!.request("snapshot", workWindow, ["sidebar":true])
let sidebarLayout = sidebarReply["sidebar"] as? [String: Any] ?? [:]
let sidebarSpaces = sidebarLayout["spaces"] as? [[String: Any]] ?? []
check(sidebarLayout["windowProfile"] as? String == workProfile.uuidString && sidebarSpaces.first(where: { $0["id"] as? String == workSpace.uuidString })?["profile"] as? String == workProfile.uuidString && (sidebarLayout["profiles"] as? [[String: Any]])?.count == 1, "the sidebar shows each Space's profile and the window's own")
let madeInWork = id(profileOwner!.request("createWorkspace", workWindow, ["name":"Clients"]))
check(((profileOwner!.request("profiles", UUID())["profiles"] as? [String: Any])?["assignments"] as? [String: String])?[madeInWork.uuidString] == workProfile.uuidString, "a Space made in a profile window uses that profile")
check(ok(profileOwner!.request("assignProfile", UUID(), ["id":workSpace.uuidString])) && ok(profileOwner!.request("selectWorkspace", defaultWindow, ["id":workSpace.uuidString])), "returning a Space to Default lets Default windows show it")
profileOwner = nil; profileOwner = Bridge(profileDir)
check(((profileOwner!.request("profiles", UUID())["profiles"] as? [String: Any])?["profiles"] as? [[String: Any]])?.first?["name"] as? String == "Work", "profiles are read back after the owner restarts")
// A profile window is saved at quit and offered back in its profile; a Default window cannot claim it.
let restoreDir = root.appendingPathComponent("profile-restore")
var restoreOwner: Bridge? = Bridge(restoreDir)
let firstPrimary = id(restoreOwner!.request("nativeWindow", UUID(), ["primary":true]))
let restoreProfile = id(restoreOwner!.request("createProfile", UUID(), ["name":"Home"]))
let restoreSpace = id(restoreOwner!.request("createWorkspace", firstPrimary, ["name":"Family"]))
_ = restoreOwner!.request("assignProfile", UUID(), ["id":restoreSpace.uuidString,"profile":restoreProfile.uuidString])
let homeOfPrimary = model(restoreOwner!.request("snapshot", firstPrimary)).workspaces[0].id
_ = restoreOwner!.request("selectWorkspace", firstPrimary, ["id":homeOfPrimary.uuidString])
let profileWindow = id(restoreOwner!.request("nativeWindow", UUID(), ["primary":false,"profile":restoreProfile.uuidString,"target":restoreSpace.uuidString]))
let defaultExtra = id(restoreOwner!.request("nativeWindow", UUID(), ["primary":false]))
check(ok(restoreOwner!.request("saveWindowSession", UUID(), ["frames":[String: [Double]]()])), "a session with a profile window is saved")
restoreOwner = nil; restoreOwner = Bridge(restoreDir)
let restoredPrimary = restoreOwner!.request("nativeWindow", UUID(), ["primary":true,"restore":true])
check(restoredPrimary["restoreWindows"] as? Int == 1 && (restoredPrimary["restoreProfiles"] as? [String]) == [restoreProfile.uuidString], "the restore offers one Default window and one window of the profile")
let claimedDefault = restoreOwner!.request("nativeWindow", UUID(), ["primary":false])
check(id(claimedDefault) == defaultExtra, "a Default window claims only the Default identity")
let claimedProfile = restoreOwner!.request("nativeWindow", UUID(), ["primary":false,"profile":restoreProfile.uuidString])
check(id(claimedProfile) == profileWindow && model(claimedProfile).selectedWorkspaceID == restoreSpace, "the profile window gets its identity and its Space back")
// Deleting a profile: refused while its window is open; its Spaces go back to Default; its data awaits cleanup.
check(code(restoreOwner!.request("deleteProfile", UUID(), ["id":restoreProfile.uuidString])) == "profile", "a profile with an open window cannot be deleted")
_ = restoreOwner!.request("closeWindow", id(claimedProfile))
check(ok(restoreOwner!.request("deleteProfile", UUID(), ["id":restoreProfile.uuidString])), "a profile without open windows can be deleted")
let afterDelete = restoreOwner!.request("profiles", UUID())["profiles"] as? [String: Any] ?? [:]
check((afterDelete["profiles"] as? [Any])?.isEmpty == true && (afterDelete["assignments"] as? [String: String])?.isEmpty == true, "its Spaces go back to Default")
check((restoreOwner!.request("profileCleanup", UUID())["cleanup"] as? [String]) == [restoreProfile.uuidString], "its data folder is listed for cleanup")
_ = restoreOwner!.request("finishProfileCleanup", UUID(), ["id":restoreProfile.uuidString])
check((restoreOwner!.request("profileCleanup", UUID())["cleanup"] as? [String])?.isEmpty == true, "finished cleanup is recorded")
check(ok(restoreOwner!.request("renameProfile", UUID(), ["id":workProfile.uuidString,"name":"x"])) == false, "renaming a profile of another data root fails")
// Link summary hover script and request checks.
let linkDir = root.appendingPathComponent("links")
let linkOwner = Bridge(linkDir)
func linkTrigger(_ fields: [String: Any]) -> String? { linkOwner.request("linkSummaryDecision", UUID(), fields)["trigger"] as? String }
check(linkOwner.request("linkPreviewScript", UUID())["script"] == nil, "no hover script while link summaries are off")
check(linkTrigger(["name":"shift","url":"https://example.com/"]) == nil, "no summary request is accepted while link summaries are off")
_ = linkOwner.request("setPowerup", UUID(), ["name":"linkSummaries","select":true])
let hoverScript = linkOwner.request("linkPreviewScript", UUID())["script"] as? String ?? ""
check(hoverScript.contains("window.flareQuery") && !hoverScript.contains("window.webkit"), "the hover script answers through CEF's message router, not a WebKit handler")
check(linkTrigger(["name":"shift","url":"https://example.com/"]) == "shift", "a Shift-hover request is accepted")
let searchPage = "https://www.google.com/search?q=flare"
check(linkTrigger(["name":"auto","url":"https://example.com/","source":searchPage]) == nil, "automatic previews stay off until switched on")
_ = linkOwner.request("setPowerup", UUID(), ["name":"autoLinkSummaries","select":true])
check(linkTrigger(["name":"auto","url":"https://example.com/","source":searchPage]) == "auto", "a search results page may preview a result automatically")
check(linkTrigger(["name":"auto","url":"https://example.com/","source":"https://example.org/blog"]) == nil, "a page outside the enabled sites cannot ask for automatic previews")
check(linkTrigger(["name":"auto","url":"http://127.0.0.1/","source":searchPage]) == nil, "an automatic preview never targets a loopback address")
check(LinkPreviewScript.source(configuration: "{}").contains("window.webkit.messageHandlers"), "the WebKit app keeps its message handler bridge")
let splitDirectory = root.appendingPathComponent("split-persistence")
var splitOwner: Bridge? = Bridge(splitDirectory)
let splitWindow = UUID(), splitPeer = UUID()
_ = splitOwner!.request("openWindow", splitWindow)
_ = splitOwner!.request("openWindow", splitPeer)
let splitFirst = id(splitOwner!.request("createTab", splitWindow, ["url":"https://example.com/first"]))
let splitSecond = id(splitOwner!.request("createTab", splitWindow, ["url":"https://example.com/second"]))
_ = splitOwner!.request("selectTab", splitWindow, ["id":splitFirst.uuidString])
_ = splitOwner!.request("selectTab", splitPeer, ["id":splitSecond.uuidString])
let emptySplits = splitOwner!.request("snapshot", splitWindow)["splits"]!
let preparedSplit = splitOwner!.request("prepareSplit", splitWindow, ["id":splitFirst.uuidString,"target":splitSecond.uuidString,"name":"bottom","expectedSplits":emptySplits])
check(ok(preparedSplit) && preparedSplit["splitToken"] != nil, "native split preparation returns an owned immutable candidate")
check((splitOwner!.request("snapshot", splitWindow)["splits"] as! NSDictionary).isEqual(emptySplits), "preparing a native split does not persist it")
check(code(splitOwner!.request("placeSplit", splitPeer, ["id":splitFirst.uuidString,"target":splitSecond.uuidString,"name":"bottom","expectedSplits":emptySplits,"token":preparedSplit["splitToken"]!])) == "staleSplit", "a split token belongs to its originating window")
let placedSplit = splitOwner!.request("placeSplit", splitWindow, ["id":splitFirst.uuidString,"target":splitSecond.uuidString,"name":"bottom","expectedSplits":emptySplits,"token":preparedSplit["splitToken"]!])
check((placedSplit["splits"] as! NSDictionary).isEqual(preparedSplit["splits"]), "native commit persists the exact prepared branch identities")
check(ok(placedSplit), "Chromium persists split placement through the shared owner")
func splitDocument(_ reply: [String:Any]) -> SplitDocument {
    try! FlareJSON.decoder().decode(SplitDocument.self, from: JSONSerialization.data(withJSONObject: reply["splits"]!))
}
let savedSplitDocument = splitDocument(placedSplit)
check(savedSplitDocument.groups.count == 1 && savedSplitDocument.groups[0].axis == .vertical, "saved Chromium split retains its requested direction axis")
check(model(placedSplit).currentWorkspace.selectedID == splitFirst && model(splitOwner!.request("snapshot", splitPeer)).currentWorkspace.selectedID == splitSecond, "saving a split preserves independent window selections")
check(code(splitOwner!.request("placeSplit", splitWindow, ["id":splitFirst.uuidString,"target":splitSecond.uuidString,"name":"left","expectedSplits":emptySplits])) == "staleSplit", "a stale split placement cannot overwrite a newer saved layout")
let sharedSplitFile = splitDirectory.appendingPathComponent(SharedBrowserDocument.fileName)
let sharedSplitBackup = splitDirectory.appendingPathComponent("save-failure-backup")
try FileManager.default.moveItem(at: sharedSplitFile, to: sharedSplitBackup)
try FileManager.default.createDirectory(at: sharedSplitFile, withIntermediateDirectories: false)
let refusedSplit = splitOwner!.request("placeSplit", splitWindow, ["id":splitFirst.uuidString,"target":splitSecond.uuidString,"name":"left","expectedSplits":placedSplit["splits"]!])
check(!ok(refusedSplit) && splitDocument(splitOwner!.request("snapshot", splitWindow)) == savedSplitDocument, "failed split save retains the shared document for retry")
try FileManager.default.removeItem(at: sharedSplitFile)
try FileManager.default.moveItem(at: sharedSplitBackup, to: sharedSplitFile)
_ = splitOwner!.request("closeWindow", splitPeer)
_ = splitOwner!.request("closeWindow", splitWindow)
splitOwner = nil
splitOwner = Bridge(splitDirectory)
check(splitDocument(splitOwner!.request("openWindow", splitWindow)) == savedSplitDocument, "split branch and tab identities survive a shared-owner restart")
let staleClear = splitOwner!.request("clearSplit", splitWindow, ["id":savedSplitDocument.groups[0].id.uuidString,"expectedSplits":emptySplits])
check(code(staleClear) == "staleSplit" && splitDocument(splitOwner!.request("snapshot", splitWindow)) == savedSplitDocument, "native unsplit cannot erase a concurrently changed saved tree")
let beforeClearTabs = model(splitOwner!.request("snapshot", splitWindow)).currentWorkspace.tabs
let clearedSplit = splitOwner!.request("clearSplit", splitWindow, ["id":savedSplitDocument.groups[0].id.uuidString,"expectedSplits":placedSplit["splits"]!])
check(ok(clearedSplit) && splitDocument(clearedSplit).groups.isEmpty, "native unsplit removes its saved group through the shared owner")
check(model(clearedSplit).currentWorkspace.tabs == beforeClearTabs, "separating a split retains every saved page and its identity")

// Match NativeShell.layout exactly: every native request asks for sidebar:true.
// This exercises the exported C ABI, including its compact reply projection.
let compactOwner = Bridge(root.appendingPathComponent("compact-native-splits"))
let compactWindow = UUID()
_ = compactOwner.request("openWindow", compactWindow, ["sidebar":true])
let compactFirst = id(compactOwner.request("createTab", compactWindow, ["sidebar":true,"url":"https://example.com/compact-first"]))
let compactSecond = id(compactOwner.request("createTab", compactWindow, ["sidebar":true,"url":"https://example.com/compact-second"]))
let compactThird = id(compactOwner.request("createTab", compactWindow, ["sidebar":true,"url":"https://example.com/compact-third"]))
let compactSnapshot = compactOwner.request("snapshot", compactWindow, ["sidebar":true])
check(ok(compactSnapshot) && compactSnapshot["layout"] == nil && compactSnapshot["sidebar"] != nil && compactSnapshot["splits"] != nil,
      "native compact snapshots retain canonical split state beside the sidebar projection")
if let expected = compactSnapshot["splits"] {
    let fields: [String:Any] = ["sidebar":true,"id":compactFirst.uuidString,"target":compactSecond.uuidString,"name":"right","expectedSplits":expected]
    let prepared = compactOwner.request("prepareSplit", compactWindow, fields)
    check(ok(prepared) && prepared["splits"] != nil && prepared["splitToken"] != nil, "compact native preparation returns the exact candidate and token")
    if let token = prepared["splitToken"] {
        var commitFields = fields; commitFields["token"] = token
        let committed = compactOwner.request("placeSplit", compactWindow, commitFields)
        check(ok(committed) && (committed["splits"] as? NSDictionary)?.isEqual(prepared["splits"]) == true && committed["sidebar"] != nil && committed["layout"] == nil,
              "compact native commit retains the canonical tree and prepared identities")
        let closed = compactOwner.request("closeTab", compactWindow, ["sidebar":true,"id":compactFirst.uuidString])
        check(ok(closed) && closed["splits"] != nil && splitDocument(closed).groups.isEmpty,
              "closing a compact native split pane returns its canonical collapsed state")
        if let expectedAfterClose = closed["splits"] {
            let nextFields: [String:Any] = ["sidebar":true,"id":compactThird.uuidString,"target":compactSecond.uuidString,"name":"bottom","expectedSplits":expectedAfterClose]
            let next = compactOwner.request("prepareSplit", compactWindow, nextFields)
            if let nextToken = next["splitToken"] {
                var nextCommit = nextFields; nextCommit["token"] = nextToken
                let saved = compactOwner.request("placeSplit", compactWindow, nextCommit)
                if let savedState = saved["splits"], let group = (savedState as? [String:Any])?["groups"] as? [[String:Any]], let groupID = group.first?["id"] {
                    let cleared = compactOwner.request("clearSplit", compactWindow, ["sidebar":true,"id":groupID,"expectedSplits":savedState])
                    check(ok(cleared) && cleared["sidebar"] != nil && cleared["splits"] != nil && splitDocument(cleared).groups.isEmpty,
                          "compact native unsplit returns the canonical cleared state")
                    check(model(compactOwner.request("snapshot", compactWindow)).currentWorkspace.tabs.map(\.id).contains(compactSecond),
                          "compact native close and clear keep the surviving page")
                } else { check(false, "compact native second split preserves its saved group") }
            } else { check(false, "compact native split can prepare again after a pane closes") }
        }
    }
}

// Divider commits compare their own group, allowing unrelated groups to change.
let weightsDir = root.appendingPathComponent("split-weights")
var weightsOwner: Bridge? = Bridge(weightsDir)
let weightsWindow = UUID()
_ = weightsOwner!.request("openWindow", weightsWindow)
let weightPages = (0..<4).map { id(weightsOwner!.request("createTab", weightsWindow, ["url":"https://example.com/weight/\($0)"])) }
func weightPlace(_ source: UUID, _ target: UUID) -> [String:Any] {
    let state = weightsOwner!.request("snapshot", weightsWindow)["splits"]!
    return weightsOwner!.request("placeSplit", weightsWindow, ["id":source.uuidString,"target":target.uuidString,"name":"right","expectedSplits":state])
}
let weightsFirst = weightPlace(weightPages[0], weightPages[1])
let firstWeightGroup = splitDocument(weightsFirst).groups[0]
let expectedWeightGroup = (weightsFirst["splits"] as! [String:Any])["groups"] as! [[String:Any]]
let weightsSecond = weightPlace(weightPages[2], weightPages[3])
let beforeWeights = splitDocument(weightsSecond)
let weightBranch = firstWeightGroup.root.key
let weightFields: [String:Any] = ["sidebar":true,"id":weightBranch.uuidString,"expectedGroup":expectedWeightGroup[0],"weights":[3.0,1.0]]
let weightReply = weightsOwner!.request("setSplitWeights", weightsWindow, weightFields)
let expectedWeighted = beforeWeights.settingWeights([3,1], branch:weightBranch)!
check(ok(weightReply) && splitDocument(weightReply) == expectedWeighted, "divider commit changes only its branch despite an unrelated group addition")
check(code(weightsOwner!.request("setSplitWeights", weightsWindow, weightFields)) == "staleSplit", "stale divider completion cannot overwrite a newer group")
let weightedRaw = ((weightReply["splits"] as! [String:Any])["groups"] as! [[String:Any]]).first { $0["id"] as? String == firstWeightGroup.id.uuidString }!
var invalidWeights = weightFields
invalidWeights["expectedGroup"] = weightedRaw
invalidWeights["weights"] = [0.0,1.0]
check(!ok(weightsOwner!.request("setSplitWeights", weightsWindow, invalidWeights)) && splitDocument(weightsOwner!.request("snapshot", weightsWindow)) == expectedWeighted, "invalid divider weights preserve the saved tree")
invalidWeights["weights"] = [1.0,1.0,1.0]
check(!ok(weightsOwner!.request("setSplitWeights", weightsWindow, invalidWeights)), "divider weight count must match its branch")
invalidWeights["weights"] = [1.0,1.0]
invalidWeights["id"] = UUID().uuidString
check(!ok(weightsOwner!.request("setSplitWeights", weightsWindow, invalidWeights)), "a divider must belong to the expected group")
let weightsFile = weightsDir.appendingPathComponent(SharedBrowserDocument.fileName)
let weightsBackup = weightsDir.appendingPathComponent("weights-save-backup")
try FileManager.default.moveItem(at:weightsFile,to:weightsBackup)
try FileManager.default.createDirectory(at:weightsFile,withIntermediateDirectories:false)
invalidWeights["id"] = weightBranch.uuidString
check(!ok(weightsOwner!.request("setSplitWeights", weightsWindow, invalidWeights)) && splitDocument(weightsOwner!.request("snapshot", weightsWindow)) == expectedWeighted, "failed divider save keeps the prior document for retry")
try FileManager.default.removeItem(at:weightsFile)
try FileManager.default.moveItem(at:weightsBackup,to:weightsFile)
_ = weightsOwner!.request("closeWindow", weightsWindow)
weightsOwner = nil
weightsOwner = Bridge(weightsDir)
check(splitDocument(weightsOwner!.request("openWindow", weightsWindow)) == expectedWeighted, "divider weights and identities survive owner restart")

do {
    let resetWindow = UUID(), resetRoot = FileManager.default.temporaryDirectory.appendingPathComponent("flare-reset-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: resetRoot) }
    let owner = Bridge(resetRoot)
    let space = model(owner.request("openWindow", resetWindow)).selectedWorkspaceID
    let pinnedTab = id(owner.request("createTab", resetWindow, ["url":"https://example.com/p","title":"P","select":false]))
    let plainTab = id(owner.request("createTab", resetWindow, ["url":"https://example.com/q","title":"Q","select":false]))
    let favoriteTab = id(owner.request("createTab", resetWindow, ["url":"https://example.com/f","title":"F","select":false]))
    _ = owner.request("pin", resetWindow, ["id":pinnedTab.uuidString,"url":"https://example.com/p"])
    _ = owner.request("favorite", resetWindow, ["id":favoriteTab.uuidString,"url":"https://example.com/f"])
    func resets(_ response: [String: Any]) -> [String] { (response["resets"] as? [[String: Any]] ?? []).map { $0["url"] as! String } }
    let before = owner.request("snapshot", resetWindow)
    check(resets(owner.request("resetPinnedTab", resetWindow, ["id":pinnedTab.uuidString])) == ["https://example.com/p"], "resetPinnedTab names the saved address of a pinned tab")
    check(Set(resets(owner.request("resetSpacePinned", resetWindow, ["id":space.uuidString]))) == ["https://example.com/p","https://example.com/f"], "resetSpacePinned names every pinned tab and Favorite of the Space")
    check(code(owner.request("resetPinnedTab", resetWindow, ["id":plainTab.uuidString])) == "page", "an open tab has no saved page to reset to")
    check(code(owner.request("resetSpacePinned", resetWindow, ["id":UUID().uuidString])) != nil, "an unknown Space is refused")
    check(model(owner.request("snapshot", resetWindow)) == model(before), "reset requests do not change the shared layout")
}

do {
    // Folder previews, toolbar visibility, sound/haptic settings, app icon choice.
    func page(_ n: Int) -> SavedPage { SavedPage(id: UUID(), url: "https://example.com/\(n)", title: "Page \(n)", customTitle: nil) }
    let many = PinFolder(id: UUID(), name: "F", collapsed: true, children: (0..<15).map { .page(page($0)) })
    let preview = ChromiumFolderPreview(many, enabled: true)
    check(preview?.pages.count == 12 && preview?.more == 3, "a collapsed folder previews its first 12 pages and counts the rest")
    check(preview?.pages.first?.url == "https://example.com/0", "folder preview keeps display order")
    var expanded = many; expanded.collapsed = false
    check(ChromiumFolderPreview(expanded, enabled: true) == nil, "an expanded folder has no preview")
    check(ChromiumFolderPreview(many, enabled: false) == nil, "the folder previews setting turns the preview off")
    check(ChromiumFolderPreview(PinFolder(id: UUID(), name: "E", collapsed: true, children: []), enabled: true) == nil, "an empty folder has no preview")
    let nested = PinFolder(id: UUID(), name: "N", collapsed: true, children: [.page(page(1)), .folder(PinFolder(id: UUID(), name: "I", collapsed: false, children: [.page(page(2))]))])
    check(ChromiumFolderPreview(nested, enabled: true)?.pages.map(\.title) == ["Page 1", "Page 2"], "folder preview includes pages of nested folders, as the WebKit preview does")

    let bar = ChromiumWindowMetrics.page(size: CGSize(width: 800, height: 600), sidebar: 240)
    let noBar = ChromiumWindowMetrics.page(size: CGSize(width: 800, height: 600), sidebar: 240, bar: false)
    check(noBar.minY == bar.minY - ChromiumWindowMetrics.barHeight && noBar.maxY == bar.maxY && noBar.width == bar.width, "hiding the toolbar gives the page the page bar's height")

    var preferences = ChromiumSidebarLayout(model: BrowserModel(selectedWorkspaceID: UUID(), workspaces: [Workspace(id: UUID(), name: "W", icon: nil, color: .gray, pinTree: [], tabs: [])]))
    check(preferences.toolbarVisible && preferences.folderPreviews && !preferences.soundEffects && preferences.reorderHaptics, "sidebar preference defaults match the settings defaults")
    var changed = AppSettings(); changed.showToolbar = false; changed.folderPreviews = false; changed.soundEffects = true; changed.reorderHaptics = false
    preferences.apply(changed)
    check(preferences.uiFontFamily.isEmpty && preferences.uiFontSize == 15 && AppSettings().uiFontFamily.isEmpty && AppSettings().uiFontSize == 15, "interface font defaults are SF Pro at the current size")
    var fontChoice = AppSettings(); fontChoice.uiFontFamily = "Menlo"; fontChoice.uiFontSize = 13
    preferences.apply(fontChoice)
    check(preferences.uiFontFamily == "Menlo" && SidebarMetrics.fontFamily == "Menlo" && SidebarMetrics.fontSize == 13, "interface font follows the stored settings")
    preferences.apply(AppSettings())
    preferences.apply(changed)
    check(!preferences.toolbarVisible && !preferences.folderPreviews && preferences.soundEffects && !preferences.reorderHaptics, "sidebar preferences follow the stored settings")

    check([FlareIconStyle.sunrise, .ocean, .monochrome].allSatisfy { ChromiumAppIcon.image($0, resources: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")) != nil }, "every app icon style renders")

    let windowID = UUID(), prefRoot = FileManager.default.temporaryDirectory.appendingPathComponent("flare-prefs-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: prefRoot) }
    var owner: Bridge? = Bridge(prefRoot)
    _ = owner!.request("openWindow", windowID)
    func flag(_ response: [String: Any], _ key: String) -> Bool? { (response["sidebar"] as? [String: Any])?[key] as? Bool }
    check(flag(owner!.request("snapshot", windowID, ["sidebar": true]), "toolbarVisible") == true, "the toolbar is visible by default")
    func paletteItems(_ query: String) -> [[String: Any]] { owner!.request("palette", windowID, ["name": query])["palette"] as? [[String: Any]] ?? [] }
    check(paletteItems("toolbar").contains { $0["title"] as? String == "Hide Toolbar" && ($0["step"] as? [String: Any])?["operation"] as? String == "toggleToolbar" }, "the command bar offers Hide Toolbar as a toggleToolbar step")
    check(flag(owner!.request("toggleToolbar", windowID, ["sidebar": true]), "toolbarVisible") == false, "toggleToolbar hides the toolbar and reports it in the sidebar facts")
    check(paletteItems("toolbar").contains { $0["title"] as? String == "Show Toolbar" }, "the command bar then offers Show Toolbar")
    check(code(owner!.request("toggleToolbar", UUID(), [:])) == "window", "toggleToolbar needs an open window")
    check(ok(owner!.request("setAppIcon", windowID, ["name": "ocean"])) && owner!.request("appIcon", windowID)["appIcon"] as? String == "ocean", "setAppIcon saves the chosen icon")
    check(code(owner!.request("setAppIcon", windowID, ["name": "nope"])) == "request", "an unknown app icon is refused")
    owner = nil
    owner = Bridge(prefRoot)
    _ = owner!.request("openWindow", windowID)
    check(flag(owner!.request("snapshot", windowID, ["sidebar": true]), "toolbarVisible") == false, "the toolbar setting survives owner restart")
    check(owner!.request("appIcon", windowID)["appIcon"] as? String == "ocean", "the app icon choice survives owner restart")
}

do {
    // Expand Current Split through the saved divider weights.
    let expandDir = root.appendingPathComponent("split-expansion")
    var owner: Bridge? = Bridge(expandDir)
    let window = UUID()
    _ = owner!.request("openWindow", window)
    let pages = (0..<4).map { id(owner!.request("createTab", window, ["url":"https://example.com/expand/\($0)"])) }
    func snapshotSplits() -> [String:Any] { owner!.request("snapshot", window, ["sidebar":true]) }
    func place(_ source: UUID, _ target: UUID, _ direction: String) {
        let state = snapshotSplits()["splits"]!
        _ = owner!.request("placeSplit", window, ["id":source.uuidString,"target":target.uuidString,"name":direction,"expectedSplits":state])
    }
    func sidebarFlag(_ reply: [String:Any], _ key: String) -> Bool? { (reply["sidebar"] as? [String:Any])?[key] as? Bool }
    func weightsPath(_ node: SplitNode) -> [[Double]] {
        guard case .branch(let branch) = node else { return [] }
        return [branch.weights] + branch.children.flatMap(weightsPath)
    }
    check(code(owner!.request("toggleSplitExpansion", window)) == "split", "Expand Current Split needs the selected page to be in a split")
    place(pages[0], pages[1], "right")
    place(pages[2], pages[1], "bottom")
    _ = owner!.request("selectTab", window, ["id":pages[1].uuidString])
    let original = splitDocument(snapshotSplits()).groups[0].root
    check(sidebarFlag(snapshotSplits(), "hasSplit") == true && sidebarFlag(snapshotSplits(), "splitExpanded") == false, "the sidebar reports a split that is not expanded")
    check(weightsPath(original).count == 2, "the fixture is a nested split")
    let expanded = owner!.request("toggleSplitExpansion", window, ["sidebar":true])
    let expandedRoot = splitDocument(expanded).groups[0].root
    check(ok(expanded) && sidebarFlag(expanded, "splitExpanded") == true, "Expand Current Split reports the split as expanded")
    check(SplitExpansion.expanding(original, toward: pages[1]) == expandedRoot, "expanding resizes every divider above the focused pane through divider weights")
    check(weightsPath(expandedRoot).allSatisfy { $0.filter { $0 == 1 }.count == 1 && $0.filter { $0 == SplitExpansion.collapsedWeight }.count == $0.count - 1 }, "each divider gives the focused pane's branch the area")
    check(expandedRoot.leaves == original.leaves, "expanding leaves the layout and pane identities untouched")
    let toward2 = owner!.request("selectTab", window, ["id":pages[2].uuidString,"sidebar":true])
    check(splitDocument(toward2).groups[0].root == SplitExpansion.expanding(original, toward: pages[2]) && sidebarFlag(toward2, "splitExpanded") == true, "choosing another pane keeps the split expanded on that pane")
    let outside = owner!.request("selectTab", window, ["id":pages[3].uuidString,"sidebar":true])
    check(splitDocument(outside).groups[0].root == original && sidebarFlag(outside, "hasSplit") == false, "choosing a page outside the split restores it")
    _ = owner!.request("selectTab", window, ["id":pages[0].uuidString])
    _ = owner!.request("toggleSplitExpansion", window)
    let restored = owner!.request("toggleSplitExpansion", window, ["sidebar":true])
    check(splitDocument(restored).groups[0].root == original && sidebarFlag(restored, "splitExpanded") == false, "Restore Split brings back the same layout")
    _ = owner!.request("toggleSplitExpansion", window)
    let group = splitDocument(snapshotSplits()).groups[0]
    let dragged = owner!.request("setSplitWeights", window, ["sidebar":true,"id":group.root.key.uuidString,"expectedGroup":try! JSONSerialization.jsonObject(with: JSONEncoder().encode(group)),"weights":[1.0,1.0]])
    check(ok(dragged) && sidebarFlag(dragged, "splitExpanded") == false, "moving a divider ends the expansion")
    _ = owner!.request("closeWindow", window)
    owner = nil
    owner = Bridge(expandDir)
    _ = owner!.request("openWindow", window)
    check(splitDocument(owner!.request("snapshot", window)).groups[0].root == splitDocument(dragged).groups[0].root, "the resized split survives owner restart")
}

do {
    // The copy modifier duplicates a dropped page instead of moving it.
    check(SidebarDropAction.at(y: 20, height: 36, folder: false, copy: true) == .place(.after) && SidebarDropAction.at(y: 17, height: 36, folder: false, copy: true) == .place(.before) && SidebarDropAction.at(y: 17, height: 36, folder: false, copy: false) == .split(.right) && SidebarDropAction.at(y: 5, height: 36, folder: false, copy: true) == .place(.before), "the copy modifier turns a row's center into a reorder, never a split")
    let dropRoot = root.appendingPathComponent("drop-copy")
    let owner = Bridge(dropRoot)
    let window = UUID()
    _ = owner.request("openWindow", window)
    let t1 = id(owner.request("createTab", window, ["url":"https://example.com/one","title":"One","select":false]))
    let t2 = id(owner.request("createTab", window, ["url":"https://example.com/two","title":"Two","select":false]))
    let t3 = id(owner.request("createTab", window, ["url":"https://example.com/three","title":"Three","select":true]))
    _ = owner.request("pin", window, ["id":t3.uuidString,"url":"https://example.com/three"])
    let blank = id(owner.request("createTab", window, ["title":"Blank","select":false]))
    let folder = id(owner.request("createFolder", window, ["name":"Folder"]))
    func current() -> BrowserModel { model(owner.request("snapshot", window)) }
    func tabIDs() -> [UUID] { current().currentWorkspace.tabs.map(\.id) }
    let urls = [t1.uuidString:"https://example.com/one", t2.uuidString:"https://user:secret@example.com/two?q=1"]
    let before = current()
    let duplicated = owner.request("dropOn", window, ["ids":[t2.uuidString],"target":t1.uuidString,"name":"before","copy":true,"urls":urls,"title":"Two"])
    let copyID = id(duplicated)
    check(ok(duplicated) && tabIDs() == [copyID, t1, t2, blank], "an Option-drop puts a new tab at the drop place and leaves the original where it was")
    check(current().currentWorkspace.tabs[0].url == "https://example.com/two?q=1" && copyID != t2, "the copy has the same page, without credentials, and its own identity")
    check(current().currentWorkspace.selectedID == before.currentWorkspace.selectedID, "duplicating does not change the page shown")
    let pinnedCopy = owner.request("dropOn", window, ["ids":[t1.uuidString],"target":t3.uuidString,"name":"after","copy":true,"urls":urls,"title":"One"])
    check(ok(pinnedCopy) && current().pinnedWorkspace(of: id(pinnedCopy)) != nil && current().savedPage(id(pinnedCopy))?.url == "https://example.com/one", "an Option-drop in the pinned area pins a copy with the same address")
    check(current().location(of: t1) == .regular(workspace: current().selectedWorkspaceID), "the original of a pinned copy stays an ordinary tab")
    let favoriteCopy = owner.request("dropOn", window, ["ids":[t1.uuidString],"target":t3.uuidString,"name":"before","copy":true,"urls":urls])
    check(ok(favoriteCopy) && current().savedPage(id(favoriteCopy))?.url == "https://example.com/one", "a copy can go before a pinned page")
    let intoFolder = owner.request("dropOn", window, ["ids":[t2.uuidString],"target":folder.uuidString,"name":"into","copy":true,"urls":urls])
    check(ok(intoFolder) && current().pinnedWorkspace(of: id(intoFolder))?.pinTree.siblings(of: id(intoFolder))?.parent == folder, "an Option-drop on a folder puts a copy inside it")
    let snapshotBefore = current()
    check(code(owner.request("dropOn", window, ["ids":[blank.uuidString],"target":t1.uuidString,"name":"before","copy":true,"urls":[:]])) == "copy" && current() == snapshotBefore, "a page with no address cannot be duplicated and nothing changes")
    check(code(owner.request("dropOn", window, ["ids":[folder.uuidString],"target":t1.uuidString,"name":"before","copy":true,"urls":urls])) == "copy" && current() == snapshotBefore, "a folder cannot be copied")
    check(code(owner.request("dropOn", window, ["ids":[t1.uuidString,t2.uuidString],"target":t1.uuidString,"name":"before","copy":true,"urls":urls])) == "copy", "a copy carries only the page dragged")
    // Without the modifier the drop moves.
    let tabsBeforeMove = tabIDs()
    check(code(owner.request("dropOn", window, ["ids":[t1.uuidString],"target":t1.uuidString,"name":"before","urls":urls])) == "drop", "without the modifier a page cannot be dropped on itself")
    let moved = owner.request("dropOn", window, ["ids":[t1.uuidString],"target":t2.uuidString,"name":"after","urls":urls])
    check(ok(moved) && Set(tabIDs()) == Set(tabsBeforeMove) && tabIDs().firstIndex(of: t1)! == tabIDs().firstIndex(of: t2)! + 1, "without the modifier a drop moves the page and creates no tab")
    check(code(owner.request("dropOn", window, ["ids":[t1.uuidString],"target":UUID().uuidString,"name":"before"])) == "drop", "a drop on an unknown row is refused")
    check(code(owner.request("dropOn", window, ["ids":[t1.uuidString],"target":t2.uuidString,"name":"sideways"])) == "request", "an unknown drop position is refused")
}

do {
    // Delete Folder. "keep" hoists the pages, "close" archives them and names them for the shell.
    let owner = Bridge(root.appendingPathComponent("delete-folder"))
    let window = UUID()
    _ = owner.request("openWindow", window)
    func pinnedIn(_ folder: UUID, _ url: String) -> UUID {
        let page = id(owner.request("createTab", window, ["url":url,"title":url,"select":false]))
        _ = owner.request("pin", window, ["id":page.uuidString,"url":url])
        _ = owner.request("place", window, ["id":page.uuidString,"name":"pinned","folder":folder.uuidString])
        return page
    }
    func current() -> BrowserModel { model(owner.request("snapshot", window)) }
    let keepFolder = id(owner.request("createFolder", window, ["name":"Keep"]))
    let kept = pinnedIn(keepFolder, "https://example.com/kept")
    let keepReply = owner.request("deleteFolder", window, ["id":keepFolder.uuidString,"name":"keep"])
    check(ok(keepReply) && keepReply["closedPages"] == nil && current().pinnedWorkspace(of: kept) != nil && current().pinnedWorkspace(of: keepFolder) == nil, "Delete Folder (keep) removes the folder and leaves its pages pinned, nothing for the shell to close")
    let closeFolder = id(owner.request("createFolder", window, ["name":"Close"]))
    let closed = pinnedIn(closeFolder, "https://example.com/closed")
    let closeReply = owner.request("deleteFolder", window, ["id":closeFolder.uuidString,"name":"close"])
    check(ok(closeReply) && (closeReply["closedPages"] as? [String]) == [closed.uuidString] && current().archived(closed) != nil && current().pinnedWorkspace(of: closeFolder) == nil, "Delete Folder (archive) archives its pages and names them for the shell to close")
    check(code(owner.request("deleteFolder", window, ["id":UUID().uuidString])) != nil, "an unknown folder is refused")
}

do {
    // Multiple tab selection. The click rules are the WebKit app's (runMultiSelectionTests).
    let rows = (0..<5).map { _ in UUID() }
    var chosen = SidebarMultiSelection()
    check(chosen.click(rows[2], order: rows, selected: rows[0], command: true, shift: false) && chosen.chosen == [rows[0], rows[2]], "⌘-click adds a row to the shown one")
    check(chosen.click(rows[2], order: rows, selected: rows[0], command: true, shift: false) && chosen.chosen == [rows[0]], "⌘-click again removes it")
    check(chosen.click(rows[3], order: rows, selected: rows[0], command: false, shift: true) && chosen.chosen == Array(rows[0...3]), "⇧-click takes the range from the anchor")
    check(chosen.click(rows[1], order: rows, selected: rows[0], command: false, shift: true) && chosen.chosen == Array(rows[0...1]), "⇧-click again ranges from the same anchor")
    check(!chosen.click(rows[4], order: rows, selected: rows[0], command: false, shift: false) && chosen.count == 0 && chosen.anchor == nil, "a plain click returns to one selected row")
    check(!chosen.click(UUID(), order: rows, selected: rows[0], command: true, shift: false) && chosen.count == 0, "a row outside the sidebar order is not chosen")
    _ = chosen.click(rows[3], order: rows, selected: rows[1], command: true, shift: false)
    check(chosen.dragGroup(for: rows[3], order: rows) == [rows[1], rows[3]] && chosen.dragGroup(for: rows[0], order: rows) == [rows[0]], "a drag carries every chosen row, or just the row dragged")
    chosen.prune(to: [rows[1], rows[2]])
    check(chosen.chosen == [rows[1]] && chosen.dragGroup(for: rows[1], order: rows) == [rows[1]], "rows that leave the sidebar leave the selection")

    let groupRoot = root.appendingPathComponent("multi-select")
    let owner = Bridge(groupRoot)
    let window = UUID()
    let space = model(owner.request("openWindow", window)).selectedWorkspaceID
    let other = id(owner.request("createWorkspace", window, ["name":"Other"]))
    _ = owner.request("selectWorkspace", window, ["id":space.uuidString])
    let tabs = (0..<5).map { id(owner.request("createTab", window, ["url":"https://example.com/m\($0)","title":"M\($0)","select":false])) }
    let urls = Dictionary(uniqueKeysWithValues: tabs.enumerated().map { ($0.element.uuidString, "https://example.com/m\($0.offset)") })
    func current() -> BrowserModel { model(owner.request("snapshot", window)) }
    func order() -> [UUID] { current().currentWorkspace.tabs.map(\.id).filter(tabs.contains) }
    let groupDrop = owner.request("dropOn", window, ["ids":[tabs[0].uuidString, tabs[2].uuidString],"target":tabs[4].uuidString,"name":"after","urls":urls])
    check(ok(groupDrop) && order() == [tabs[1], tabs[3], tabs[4], tabs[0], tabs[2]], "chosen rows drop together, keeping their order")
    let beforeRefused = current()
    check(code(owner.request("dropOn", window, ["ids":[tabs[0].uuidString, tabs[2].uuidString],"target":tabs[2].uuidString,"name":"before","urls":urls])) == "drop" && current() == beforeRefused, "a group cannot be dropped onto one of its own rows")
    check(code(owner.request("dropOn", window, ["ids":[tabs[3].uuidString, tabs[4].uuidString],"target":tabs[3].uuidString,"name":"after","urls":urls])) == "drop", "a group cannot be dropped beside its own row")
    check(code(owner.request("dropOn", window, ["ids":[tabs[1].uuidString, tabs[0].uuidString],"target":tabs[4].uuidString,"name":"after","urls":urls])) == "drop" && current() == beforeRefused, "a group whose drop place is one of its own rows is refused")

    let pinned = owner.request("pinTabs", window, ["ids":[tabs[0].uuidString, tabs[1].uuidString],"urls":urls])
    check(ok(pinned) && [tabs[0], tabs[1]].allSatisfy { current().pinnedWorkspace(of: $0) != nil } && current().savedPage(tabs[1])?.url == "https://example.com/m1", "Pin N Tabs pins every chosen tab with its address")
    let beforePin = current()
    check(code(owner.request("pinTabs", window, ["ids":[tabs[2].uuidString, tabs[3].uuidString],"urls":[tabs[2].uuidString:"https://example.com/m2"]])) == "url" && current() == beforePin, "Pin N Tabs changes nothing when one chosen tab has no address")
    let favorited = owner.request("favoriteTabs", window, ["ids":[tabs[2].uuidString, tabs[3].uuidString],"urls":urls])
    check(ok(favorited) && [tabs[2], tabs[3]].allSatisfy { current().location(of: $0) == .favorite }, "Add N Tabs to Favorites adds every chosen tab")
    let moved = owner.request("moveTabs", window, ["ids":[tabs[4].uuidString, tabs[0].uuidString],"target":other.uuidString])
    check(ok(moved) && [tabs[4], tabs[0]].allSatisfy { current().location(of: $0) != nil && current().workspace(other)?.selectableIDs.contains($0) == true }, "Move N Tabs moves every chosen tab to the other Space")
    let beforeMove = current()
    check(!ok(owner.request("moveTabs", window, ["ids":[tabs[1].uuidString],"target":UUID().uuidString])) && current() == beforeMove, "Move N Tabs to an unknown Space changes nothing")
    check(code(owner.request("moveTabs", window, ["ids":[],"target":other.uuidString])) == "request" && code(owner.request("moveTabs", window, ["ids":[tabs[1].uuidString,tabs[1].uuidString],"target":other.uuidString])) == "request", "an empty or repeated selection is refused")
}

do {
    // Favorites and pinned pages take part in split drops. Cross-Space drops are not offered by this
    // sidebar (it shows one Space), so the layout owner's refusal of a page from another Space is what is checked.
    let splitRoot = root.appendingPathComponent("favorite-split-drops")
    let owner = Bridge(splitRoot)
    let window = UUID()
    let space = model(owner.request("openWindow", window)).selectedWorkspaceID
    func make(_ n: String) -> UUID { id(owner.request("createTab", window, ["url":"https://example.com/\(n)","title":n,"select":false])) }
    let pinned = make("pinned"), favorite = make("favorite"), plain = make("plain"), second = make("second"), third = make("third")
    _ = owner.request("pin", window, ["id":pinned.uuidString,"url":"https://example.com/pinned"])
    _ = owner.request("favorite", window, ["id":favorite.uuidString,"url":"https://example.com/favorite"])
    func splits() -> SplitDocument { splitDocument(owner.request("snapshot", window)) }
    func place(_ source: UUID, _ target: UUID, _ direction: String = "right") -> [String: Any] {
        owner.request("placeSplit", window, ["id":source.uuidString,"target":target.uuidString,"name":direction,"expectedSplits":owner.request("snapshot", window)["splits"]!])
    }
    let current = model(owner.request("snapshot", window))
    check(splits().placementProblem(.item(plain), beside: favorite, model: current) == nil && splits().placementProblem(.item(plain), beside: pinned, model: current) == nil, "the shared placement rules accept a Favorite or pinned page as the drop target")
    check(ok(place(plain, favorite)) && splits().groups.first?.tabIDs.sorted(by: { $0.uuidString < $1.uuidString }) == [plain, favorite].sorted(by: { $0.uuidString < $1.uuidString }), "an open tab dropped on a Favorite splits with it")
    check(model(owner.request("snapshot", window)).location(of: favorite) == .favorite && model(owner.request("snapshot", window)).location(of: plain) == .regular(workspace: space), "the split leaves each pane's kind and identity alone")
    check(ok(place(pinned, favorite, "bottom")) && splits().groups.count == 1 && splits().groups[0].tabIDs.count == 3, "a pinned page dropped on a Favorite joins that split")
    check(ok(place(second, plain, "left")) && splits().groups[0].tabIDs.count == 4, "a fourth pane fills the split")
    let full = splits()
    check(code(place(third, favorite)) == "split" && splits() == full, "a full split refuses another pane and keeps the saved layout")
    // A page of another Space is not in this window's Space: the owner refuses it rather than moving it.
    let other = id(owner.request("createWorkspace", window, ["name":"Elsewhere"]))
    let foreign = id(owner.request("createTab", window, ["url":"https://example.com/foreign","title":"foreign","select":false]))
    _ = owner.request("selectWorkspace", window, ["id":space.uuidString])
    let beforeForeign = model(owner.request("snapshot", window))
    check(code(owner.request("placeSplit", window, ["id":foreign.uuidString,"target":favorite.uuidString,"name":"right","expectedSplits":owner.request("snapshot", window)["splits"]!])) == "split" && model(owner.request("snapshot", window)) == beforeForeign && other != space, "a page from another Space is refused and nothing moves")
}

do {
    // Search suggestions in the command bar. No test here reaches the network.
    func suggestionOwner(_ name: String, enabled: Bool) -> (Bridge, UUID) {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        var stored = AppSettings(); stored.searchSuggestions = enabled
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try! SettingsStore(directory: dir).save(stored)
        let bridge = Bridge(dir), window = UUID()
        _ = bridge.request("openWindow", window)
        return (bridge, window)
    }
    let (on, onWindow) = suggestionOwner("suggest-on", enabled: true)
    let plain = on.request("palette", onWindow, ["name":"swift concurrency"])
    check((plain["suggestionURL"] as? String)?.hasPrefix("https://") == true && (plain["suggestionURL"] as? String)?.contains("swift%20concurrency") == true, "the layout names a suggestion address for typed text when the setting is on")
    check((on.request("palette", onWindow, ["name":"swift concurrency","isPrivate":true])["suggestionURL"]) == nil, "a private window never gets a suggestion address")
    check(on.request("palette", onWindow, ["name":"example.com"])["suggestionURL"] == nil, "an address is not sent to the search engine")
    check(on.request("palette", onWindow, ["name":"yt cats"])["suggestionURL"] == nil, "a keyword search is not sent to the search engine")
    check(on.request("palette", onWindow, ["name":"   "])["suggestionURL"] == nil, "empty text is not sent")
    func titles(_ reply: [String: Any]) -> [String] { (reply["palette"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String } }
    let fetched = on.request("palette", onWindow, ["name":"swi","suggestions":["swift","swiftui"]])
    check(titles(fetched).contains("swift") && titles(fetched).contains("swiftui") && fetched["suggestionURL"] == nil, "fetched suggestions are ranked as results and are not asked for again")
    check((fetched["palette"] as? [[String: Any]])?.first { $0["title"] as? String == "swift" }.flatMap { ($0["step"] as? [String: Any])?["operation"] as? String } == "navigate", "choosing a suggestion searches for it")
    check(!titles(on.request("palette", onWindow, ["name":"swi","suggestions":["swift"],"isPrivate":true])).contains("swift"), "suggestions handed to a private window are ignored")
    let (off, offWindow) = suggestionOwner("suggest-off", enabled: false)
    check(off.request("palette", offWindow, ["name":"swift concurrency"])["suggestionURL"] == nil, "the off setting names no suggestion address, so typed text is never sent")
    check(!titles(off.request("palette", offWindow, ["name":"swi","suggestions":["swift"]])).contains("swift"), "the off setting ignores suggestions handed in")
}

do {
    // Profiles: a profile's own suggestions setting applies to its Spaces, as in the WebKit app.
    let dir = root.appendingPathComponent("suggest-profile", isDirectory: true)
    var first: Bridge? = Bridge(dir)
    let window = UUID()
    let space = model(first!.request("openWindow", window)).selectedWorkspaceID
    let profile = UUID(uuidString: first!.request("createProfile", window, ["name":"Quiet"])["id"] as! String)!
    _ = first!.request("assignProfile", window, ["id":space.uuidString,"profile":profile.uuidString])
    check(first!.request("palette", window, ["name":"swift"])["suggestionURL"] != nil, "a profile that does not choose follows Flare's suggestions setting")
    let quiet = ProfileSettings(searchSuggestions: false)
    let profileStore = DocumentStore<ProfileDocument>(directory: dir)
    guard case .loaded(let saved) = profileStore.load() else { fatalError("profiles were not saved") }
    try! profileStore.save(try! saved.setting(profile, to: quiet).get())
    first = nil
    let restarted = Bridge(dir)
    _ = restarted.request("openWindow", window)
    check(restarted.request("palette", window, ["name":"swift"])["suggestionURL"] == nil, "a profile with suggestions off sends no typed text")
}

do {
    // New Document opens the preferred document app's new-document address.
    let dir = root.appendingPathComponent("document-app", isDirectory: true)
    var owner: Bridge? = Bridge(dir)
    let window = UUID()
    let space = model(owner!.request("openWindow", window)).selectedWorkspaceID
    func address(_ fields: [String: Any] = [:], window: UUID = window) -> String? { owner!.request("newDocument", window, fields)["address"] as? String }
    check(owner!.request("documentApp", window)["documentApp"] as? String == "googleDocs" && address() == "https://docs.new", "New Document defaults to Google Docs")
    let pal = owner!.request("palette", window, ["name":"new document"])["palette"] as? [[String: Any]] ?? []
    check(pal.contains { $0["title"] as? String == "New Document" && ($0["step"] as? [String: Any])?["operation"] as? String == "newDocument" }, "the command bar offers New Document as a newDocument step")
    check(ok(owner!.request("setDocumentApp", window, ["name":"notion"])) && address() == "https://notion.new", "choosing a document app changes the address New Document opens")
    check(code(owner!.request("setDocumentApp", window, ["name":"clipboard"])) == "request" && address() == "https://notion.new", "an unknown document app is refused and changes nothing")
    for app in DocumentApp.allCases {
        _ = owner!.request("setDocumentApp", window, ["name":app.rawValue])
        check(address() == app.newDocumentURL.absoluteString, "\(app.displayName) opens its own new-document address")
    }
    _ = owner!.request("setDocumentApp", window, ["name":"notion"])
    let work = UUID(uuidString: owner!.request("createProfile", window, ["name":"Work"])["id"] as! String)!
    _ = owner!.request("assignProfile", window, ["id":space.uuidString,"profile":work.uuidString])
    check(address() == "https://notion.new", "a profile that has not chosen follows Flare's document app")
    check(ok(owner!.request("setDocumentApp", window, ["name":"word","profile":work.uuidString])) && address() == "https://word.new", "a profile's own document app applies to its Spaces")
    check(address(["isPrivate":true]) == "https://notion.new" && address(window: UUID()) == "https://notion.new", "private windows and windows without a layout use Flare's setting")
    check(owner!.request("documentApp", window)["documentApp"] as? String == "notion", "a profile's choice does not change Flare's setting")
    check(code(owner!.request("setDocumentApp", window, ["name":"word","profile":UUID().uuidString])) == "profile", "an unknown profile is refused")
    owner = nil
    owner = Bridge(dir)
    _ = owner!.request("openWindow", window)
    check(address() == "https://word.new" && owner!.request("documentApp", window)["documentApp"] as? String == "notion", "both choices survive owner restart")
}

do {
    // Instant Links. The local model is replaced by a fixture; nothing here reaches a model or the network.
    let dir = root.appendingPathComponent("instant-links", isDirectory: true)
    var owner: Bridge? = Bridge(dir)
    let window = UUID()
    let space = model(owner!.request("openWindow", window)).selectedWorkspaceID
    func folders() -> [PinFolder] {
        var found: [PinFolder] = []
        func walk(_ nodes: [PinNode]) { for node in nodes { if case .folder(let folder) = node { found.append(folder); walk(folder.children) } } }
        walk(model(owner!.request("snapshot", window)).currentWorkspace.pinTree)
        return found
    }
    var notices: [[AnyHashable: Any]] = []
    let observer = NotificationCenter.default.addObserver(forName: Notification.Name("FlareChromiumLayoutNotice"), object: nil, queue: nil) { notices.append($0.userInfo ?? [:]) }
    defer { NotificationCenter.default.removeObserver(observer) }
    func instant(_ text: String) -> [String: Any] { owner!.request("instantLinks", window, ["name": text]) }

    let single = instant("swift concurrency")
    let address = (single["address"] as? String).flatMap(URL.init(string:))
    check(address?.host == "duckduckgo.com" && URLComponents(url: address!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "\\swift concurrency", "one search opens DuckDuckGo's top-result redirect for the typed text")
    check(single["opened"] == nil && folders().isEmpty, "one search creates no folder")
    check(code(instant("example.com")) == "address" && code(instant("   ")) == "instantLinks", "an address or empty text is not an Instant Link search")
    check(code(instant("one;two;three;four;five;six;seven;eight;nine")) == "instantLinks" && folders().isEmpty, "too many searches are refused and create no folder")
    let batch = instant("cats; dogs\nbirds")
    let made = folders()
    check(ok(batch) && made.count == 1 && made[0].name == "Instant Links" && made[0].children.pages.map(\.title) == ["cats","dogs","birds"], "separate searches become one Instant Links folder titled by search")
    check(made[0].children.pages.allSatisfy { $0.url.hasPrefix("https://duckduckgo.com/") } && batch["opened"] as? String == made[0].children.pages.first?.id.uuidString.uppercased() || batch["opened"] as? String == made[0].children.pages.first?.id.uuidString, "the folder links are top-result redirects and its first page is the one to show")
    check((batch["openedAll"] as? [String])?.map { $0.uppercased() } == made[0].children.pages.map { $0.id.uuidString.uppercased() }, "the reply names every folder page in order, so the shell opens them all as WebKit does")
    check(ok(owner!.request("setPowerup", window, ["name":"instantLinks","select":false])) && code(instant("cats; dogs")) == "disabled" && folders().count == 1, "turning Instant Links off refuses it and changes nothing")
    _ = owner!.request("setPowerup", window, ["name":"instantLinks","select":true])

    // "folder of …" asks the local model; the answer is validated before anything is created.
    var asked: [(String, String)] = []
    func stub(_ reply: String) { chromiumLocalModel = { _, _, system, prompt in asked.append((system, prompt)); return .success(reply) } }
    stub(#"{"title":"Hiking Oslo","queries":["best hikes near Oslo","oslo trail maps","https://evil.example","oslo hiking safety"]}"#)
    notices = []
    let asking = instant("folder of best hiking trails near Oslo")
    check(ok(asking) && (asking["feedback"] as? String)?.contains("best hiking trails near Oslo") == true && folders().count == 1, "a folder request answers at once and creates nothing until the model replies")
    check(spin { notices.contains { ($0["text"] as? String)?.hasPrefix("Created") == true } }, "the model's answer announces the new folder")
    check(asked.count == 1 && asked[0].1 == "Request: folder of best hiking trails near Oslo" && !asked[0].1.contains("http"), "the model sees only the request text")
    let hiking = folders().first { $0.name == "Hiking Oslo" }
    check(hiking?.children.pages.map(\.title) == ["best hikes near Oslo","oslo trail maps","oslo hiking safety"], "unusable searches (a web address) are dropped before the folder is made")
    check(notices.last?["open"] as? String == hiking?.children.pages.first?.id.uuidString, "the first link is shown when the person has not moved")
    check((notices.first { $0["open"] != nil }?["openAll"] as? [String]) == hiking?.children.pages.map { $0.id.uuidString }, "every link of the model's folder is announced for opening, not only the first")
    let hikingBefore = folders().count
    notices = []
    stub("not json"); _ = instant("folder of rare birds")
    check(spin { notices.contains { $0["failed"] as? Bool == true } } && folders().count == hikingBefore && (notices.last?["text"] as? String)?.hasPrefix("No folder was created") == true, "an unusable answer creates no folder and says why")
    notices = []
    chromiumLocalModel = { _, _, _, _ in .failure(.unreachable) }; _ = instant("folder of rare birds")
    check(spin { notices.contains { $0["failed"] as? Bool == true } } && folders().count == hikingBefore && (notices.last?["text"] as? String)?.contains("local model") == true, "an unavailable model creates no folder and says so")
    // A person who moved on keeps their page; a newer request replaces an older one; closing the window drops the answer.
    notices = []
    stub(#"{"title":"Moved","queries":["alpha search","beta search"]}"#)
    _ = instant("folder of moved on")
    _ = owner!.request("createTab", window, ["url":"https://example.com/elsewhere","title":"Elsewhere"])
    check(spin { notices.contains { ($0["text"] as? String)?.hasPrefix("Created") == true } } && notices.last?["open"] == nil, "a person who selected another page is not taken to the new folder")
    notices = []
    chromiumLocalModel = { _, _, _, prompt in try? await Task.sleep(nanoseconds: 150_000_000); return .success(#"{"title":"Late","queries":["late one","late two"]}"#) }
    _ = instant("folder of first request")
    _ = instant("folder of second request")
    check(spin { notices.contains { ($0["text"] as? String)?.hasPrefix("Created") == true } } && folders().filter { $0.name == "Late" }.count == 1, "a newer request cancels the older one's answer")
    notices = []
    _ = instant("folder of closing window")
    _ = owner!.request("closeWindow", window)
    _ = spin(timeout: 0.5) { false }
    _ = owner!.request("openWindow", window)
    check(notices.isEmpty && folders().filter { $0.name == "Late" }.count == 1, "closing the window drops a pending answer")
    owner = nil
    chromiumLocalModel = AssistantClient.generateWithLocalModel
}

do {
    // The layout owner stores the user's shortcut changes.
    let dir = root.appendingPathComponent("shortcut-store", isDirectory: true)
    var owner: Bridge? = Bridge(dir)
    let window = UUID()
    _ = owner!.request("openWindow", window)
    func binding(_ key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) -> [String: Any] {
        ["key": key, "command": command, "shift": shift, "option": option, "control": control]
    }
    func stored() -> [String: [String: Any]] { owner!.request("shortcuts", window)["shortcuts"] as? [String: [String: Any]] ?? [:] }
    check(stored().isEmpty, "no shortcut is changed by default")
    let kept = owner!.request("setShortcuts", window, ["shortcuts": ["IDC_NEW_TAB": binding("k", command: true), "toggleToolbar:": binding("", command: false),
                                                                  "IDC_RELOAD": binding("x"), String(repeating: "a", count: 81): binding("j", command: true)]])
    check(ok(kept) && (kept["shortcuts"] as? [String: Any])?.keys.sorted() == ["IDC_NEW_TAB", "toggleToolbar:"], "a shortcut that would replace typing, or with an over-long name, is not kept")
    check((stored()["toggleToolbar:"]?["key"] as? String) == "" && (stored()["IDC_NEW_TAB"]?["key"] as? String) == "k", "an empty key is kept as a removed shortcut")
    check(code(owner!.request("setShortcuts", window, [:])) == "request", "setShortcuts needs the table to keep")
    owner = nil
    owner = Bridge(dir)
    check((stored()["IDC_NEW_TAB"]?["command"] as? Bool) == true && stored().count == 2, "shortcut changes survive owner restart")
    check(ok(owner!.request("setShortcuts", window, ["shortcuts": [String: Any]()])) && stored().isEmpty, "restoring defaults stores an empty table")
    owner = nil
}

@MainActor
final class ShortcutMenuTarget: NSObject {
    @objc func command(_ sender: Any?) {}
    @objc func toggleToolbar(_ sender: Any?) {}
    @objc func chooseAppIcon(_ sender: Any?) {}
}
MainActor.assumeIsolated {
    // Editing shortcuts of a menu built the way engine.mm builds it.
    let target = ShortcutMenuTarget()
    let bar = NSMenu()
    func section(_ title: String) -> NSMenu {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: ""); parent.submenu = NSMenu(title: title); bar.addItem(parent); return parent.submenu!
    }
    func command(_ title: String, _ name: String, _ key: String, _ mask: NSEvent.ModifierFlags, in menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(ShortcutMenuTarget.command(_:)), keyEquivalent: key)
        item.target = target; item.representedObject = name; item.keyEquivalentModifierMask = mask; menu.addItem(item); return item
    }
    let file = section("File"), view = section("View"), tools = section("Tools")
    let newTab = command("New Tab", "IDC_NEW_TAB", "t", .command, in: file)
    let newWindow = command("New Window", "IDC_NEW_WINDOW", "n", .command, in: file)
    let toolbar = NSMenuItem(title: "Hide Toolbar", action: #selector(ShortcutMenuTarget.toggleToolbar(_:)), keyEquivalent: "b")
    toolbar.keyEquivalentModifierMask = [.command, .shift]; toolbar.target = target; view.addItem(toolbar)
    let icons = NSMenu(title: "App Icon")
    for name in ["sunrise", "ocean"] {
        let icon = NSMenuItem(title: name, action: #selector(ShortcutMenuTarget.chooseAppIcon(_:)), keyEquivalent: ""); icon.target = target; icon.representedObject = name; icons.addItem(icon)
    }
    let iconParent = NSMenuItem(title: "App Icon", action: nil, keyEquivalent: ""); iconParent.submenu = icons; tools.addItem(iconParent)

    ChromiumShortcuts.install(menu: bar, overrides: [:])
    ChromiumShortcuts.install(menu: bar, overrides: [:])
    let registry = ChromiumShortcuts.registry
    check(registry.entries.map(\.id) == ["IDC_NEW_TAB", "IDC_NEW_WINDOW", "toggleToolbar:"], "commands are named by their Chrome command or action, and choices are not commands")
    check(registry.defaults["toggleToolbar:"] == KeyBinding(key: "b", command: true, shift: true) && registry.defaults["toggleToolbar:"]?.display == "⇧⌘B", "Hide Toolbar has the WebKit app's default shortcut")
    var saved: [String: KeyBinding] = [:]
    var failing = false
    let model = ChromiumShortcutModel(registry: registry, overrides: [:], save: { next in
        if failing { throw FailureReason("The settings could not be saved.") }
        saved = next; return next
    })
    check(registry.entries.allSatisfy(\.isDefault) && registry.entries.count == 3, "installing twice does not repeat commands")

    model.handle(KeyBinding(key: "k", command: true), for: "IDC_NEW_TAB")
    check(newTab.keyEquivalent == "k" && newTab.keyEquivalentModifierMask == .command && saved["IDC_NEW_TAB"] == KeyBinding(key: "k", command: true), "a recorded shortcut reaches the menu item and is saved")
    model.handle(KeyBinding(key: "x"), for: "IDC_NEW_TAB")
    check(model.problem != nil && newTab.keyEquivalent == "k", "a key that would replace typing is refused and changes nothing")
    model.handle(KeyBinding(key: "n", command: true), for: "IDC_NEW_TAB")
    check(model.pending == ChromiumShortcutModel.Pending(id: "IDC_NEW_TAB", binding: KeyBinding(key: "n", command: true), other: "IDC_NEW_WINDOW") && newTab.keyEquivalent == "k", "a combination another command uses asks before moving it")
    model.commit(KeyBinding(key: "n", command: true), to: "IDC_NEW_TAB")
    check(newTab.keyEquivalent == "n" && newWindow.keyEquivalent == "" && saved["IDC_NEW_WINDOW"]?.isNone == true && model.pending == nil, "replacing moves the shortcut and leaves the other command unbound")
    model.commit(.none, to: "toggleToolbar:")
    check(toolbar.keyEquivalent == "" && registry.entries.first { $0.id == "toggleToolbar:" }?.binding.isNone == true, "removing a shortcut clears the menu key")
    model.reset("toggleToolbar:")
    check(toolbar.keyEquivalent == "b" && toolbar.keyEquivalentModifierMask == [.command, .shift] && saved["toggleToolbar:"] == nil, "resetting one command restores its default")
    failing = true
    model.commit(KeyBinding(key: "j", command: true), to: "toggleToolbar:")
    check(toolbar.keyEquivalent == "b" && model.problem == "The settings could not be saved.", "a failed save leaves the menu as it was and says why")
    failing = false
    model.restoreDefaults()
    check(newTab.keyEquivalent == "t" && newWindow.keyEquivalent == "n" && saved.isEmpty && registry.entries.allSatisfy(\.isDefault), "restoring defaults puts every default back")
    // Saved changes are applied when the menu is installed at launch.
    ChromiumShortcuts.install(menu: bar, overrides: ["toggleToolbar:": KeyBinding(key: "y", command: true, option: true), "IDC_NEW_TAB": .none, "UNKNOWN": KeyBinding(key: "q", command: true)])
    check(toolbar.keyEquivalent == "y" && toolbar.keyEquivalentModifierMask == [.command, .option] && newTab.keyEquivalent == "" && newWindow.keyEquivalent == "n", "saved changes are applied at launch and names with no menu item are ignored")
    // A change made by any writer reaches the menu through the shared notification.
    NotificationCenter.default.post(name: Notification.Name("FlareChromiumShortcutsDidChange"), object: nil, userInfo: ["overrides": ["IDC_NEW_WINDOW": KeyBinding(key: "m", command: true, shift: true)]])
    check(spin(timeout: 2) { newWindow.keyEquivalent == "m" } && newWindow.keyEquivalentModifierMask == [.command, .shift] && toolbar.keyEquivalent == "b", "a saved change posted by the layout owner updates the menu")
    ChromiumShortcuts.install(menu: bar, overrides: [:])
}

do {
    // Refine pinned titles with the local model (a fixture here). Plain shortening first; the model's names replace only those.
    let dir = root.appendingPathComponent("title-refine", isDirectory: true)
    let owner = Bridge(dir)
    let window = UUID()
    let space = model(owner.request("openWindow", window)).selectedWorkspaceID
    let long = "Understanding the Swift concurrency model in great depth today"
    let named = id(owner.request("createTab", window, ["url":"https://docs.example.com/named","title":"Some other long page title that goes on","select":false]))
    let pin = id(owner.request("createTab", window, ["url":"https://docs.example.com/swift","title":long,"select":false]))
    for page in [named, pin] { _ = owner.request("pin", window, ["id": page.uuidString, "url": page == pin ? "https://docs.example.com/swift" : "https://docs.example.com/named"]) }
    _ = owner.request("renameTab", window, ["id": named.uuidString, "name": "My Page"])
    func pinned(_ id: UUID) -> SavedPage? { model(owner.request("snapshot", window)).currentWorkspace.pinnedPages.first { $0.id == id } }
    var asked: [String] = []
    var notices: [String] = []
    let observer = NotificationCenter.default.addObserver(forName: Notification.Name("FlareChromiumLayoutNotice"), object: nil, queue: nil) { notices.append($0.userInfo?["text"] as? String ?? "") }
    defer { NotificationCenter.default.removeObserver(observer) }
    chromiumLocalModel = { _, _, _, prompt in asked.append(prompt); return .success(#"{"titles":[{"n":1,"name":"Swift concurrency model"}]}"#) }
    check(!ok(owner.request("tidyTitles", window, ["id": space.uuidString])) && asked.isEmpty && pinned(pin)?.customTitle == nil, "with the refine setting off, Tidy Titles never asks the model")
    check(ok(owner.request("setPowerup", window, ["name":"tidyTitlesByModel","select":true])), "refining pinned titles can be switched on")
    check(ok(owner.request("tidyTitles", window, ["id": space.uuidString])), "Tidy Titles with the model on answers at once")
    check(spin { pinned(pin)?.customTitle == "Swift concurrency model" }, "the model's shorter name is stored as the pin's own name")
    check(asked.count == 1 && asked[0].contains("1. Understanding the Swift concurrency model") && !asked[0].contains("Some other long") && !asked[0].contains("https://"), "only the unnamed long title is sent, with no address")
    check(pinned(pin)?.title == long && pinned(named)?.customTitle == "My Page", "the page title stays and a name the user gave is left alone")
    check(notices.last?.hasPrefix("Refined 1 title") == true, "the result is announced")
    check(ok(owner.request("undoTidyTitles", window, ["id": space.uuidString])) && pinned(pin)?.customTitle == nil && pinned(named)?.customTitle == "My Page", "Undo clears only the refined name")
    // A model that is unavailable leaves titles as they are, with the reason.
    notices = []
    chromiumLocalModel = { _, _, _, _ in .failure(.unreachable) }
    _ = owner.request("tidyTitles", window, ["id": space.uuidString])
    check(spin { notices.contains { $0.hasPrefix("Titles unchanged:") } } && pinned(pin)?.customTitle == nil, "an unavailable model leaves the title and says why")
    // The setting turning off drops a pending answer.
    notices = []
    chromiumLocalModel = { _, _, _, _ in try? await Task.sleep(nanoseconds: 150_000_000); return .success(#"{"titles":[{"n":1,"name":"Late name"}]}"#) }
    _ = owner.request("tidyTitles", window, ["id": space.uuidString])
    _ = owner.request("setPowerup", window, ["name":"tidyTitlesByModel","select":false])
    _ = spin(timeout: 0.5) { false }
    check(pinned(pin)?.customTitle == nil && !notices.contains { $0.hasPrefix("Refined") }, "turning the setting off drops a pending refinement")
}

do {
    // Tidy Tabs by topic. The local model is replaced by a fixture.
    let dir = root.appendingPathComponent("topic-tidy", isDirectory: true)
    var owner: Bridge? = Bridge(dir)
    let window = UUID()
    let space = model(owner!.request("openWindow", window)).selectedWorkspaceID
    let tabs = ["https://a.test/1": "Swift book", "https://b.test/1": "Cooking pasta", "https://a.test/2": "Swift forums", "https://b.test/2": "Pasta sauce"]
        .sorted { $0.key < $1.key }
    var ids: [UUID] = []
    for (url, title) in [("https://a.test/1","Swift book"),("https://b.test/1","Cooking pasta"),("https://a.test/2","Swift forums"),("https://b.test/2","Pasta sauce")] {
        ids.append(id(owner!.request("createTab", window, ["url":url,"title":title,"select":false])))
    }
    _ = tabs
    func current() -> Workspace { model(owner!.request("snapshot", window)).currentWorkspace }
    func order() -> [UUID] { current().tabs.map(\.id) }
    func tidy() -> [String: Any] { owner!.request("tidyTabs", window, ["id": space.uuidString]) }
    var notices: [String] = []
    let observer = NotificationCenter.default.addObserver(forName: Notification.Name("FlareChromiumLayoutNotice"), object: nil, queue: nil) { notices.append($0.userInfo?["text"] as? String ?? "") }
    defer { NotificationCenter.default.removeObserver(observer) }
    var prompts: [String] = []
    func stub(_ reply: Result<String, AssistantError>) { chromiumLocalModel = { _, _, system, prompt in prompts.append(prompt); return reply } }

    // Off by default: grouping by website, with no model involved.
    stub(.failure(.unreachable))
    check(ok(tidy()) && order() != ids && prompts.isEmpty && current().visibleTopics.isEmpty, "with topic grouping off, Tidy Tabs groups by website and never asks the model")
    let bySite = order()
    check(ok(owner!.request("undoTidy", window, ["id": space.uuidString])) && order() == ids, "Undo restores the tab order")
    check(ok(owner!.request("setPowerup", window, ["name":"tidyByTopic","select":true])), "topic grouping can be switched on")

    // By topic: the model sees only titles and sites, and its groups become sections.
    notices = []
    stub(.success(#"{"groups":[{"label":"Swift","tabs":[1,3]},{"label":"Pasta","tabs":[2,4]}]}"#))
    check(ok(tidy()) && order() == ids && notices == ["Tidying tabs by topic…"], "a topic request answers at once and moves nothing until the model replies")
    check(spin { current().visibleTopics.count == 2 }, "the model's groups become topic sections")
    check(order() == [ids[0], ids[2], ids[1], ids[3]] && current().visibleTopics.map(\.label) == ["Swift", "Pasta"], "tabs are reordered by topic")
    check(prompts.count == 1 && prompts[0].contains("- Swift book") && !prompts[0].contains("https://") && !prompts[0].contains("a.test"), "the model sees only tab titles")
    check(notices.last == "Grouped by topic: Swift, Pasta. Undo is in the sidebar.", "the result is announced")
    check(ok(owner!.request("undoTidy", window, ["id": space.uuidString])) && order() == ids && current().visibleTopics.isEmpty, "Undo restores both order and topic sections")

    // The model is unavailable or answers nonsense: grouped by website, with the reason.
    for (reply, reason) in [(Result<String, AssistantError>.failure(.unreachable), "Couldn't reach the local model"), (.success("no json here"), "the local model's answer wasn't usable")] {
        notices = []
        stub(reply)
        _ = tidy()
        check(spin { notices.contains { $0.hasPrefix("Grouped by website instead:") } } && order() == bySite && current().visibleTopics.isEmpty && notices.last?.contains(reason) == true, "no usable model answer groups by website and says why (\(reason))")
        _ = owner!.request("undoTidy", window, ["id": space.uuidString])
    }
    // Topic sections are replaced by a site grouping, and Undo brings them back.
    stub(.success(#"{"groups":[{"label":"Swift","tabs":[1,3]},{"label":"Pasta","tabs":[2,4]}]}"#))
    _ = tidy(); _ = spin { current().visibleTopics.count == 2 }
    let topical = current().topics
    _ = owner!.request("setPowerup", window, ["name":"tidyByTopic","select":false])
    check(ok(tidy()) && current().visibleTopics.isEmpty && order() == bySite, "grouping by website clears topic sections")
    check(ok(owner!.request("undoTidy", window, ["id": space.uuidString])) && current().topics == topical, "Undo after a site grouping restores the sections it replaced")
    _ = owner!.request("setPowerup", window, ["name":"tidyByTopic","select":true])
    // Two tabs or fewer never ask the model.
    let small = id(owner!.request("createWorkspace", window, ["name":"Small"]))
    _ = owner!.request("createTab", window, ["url":"https://c.test/","title":"C","select":false])
    prompts = []
    _ = owner!.request("tidyTabs", window, ["id": small.uuidString])
    check(prompts.isEmpty, "a Space with two tabs or fewer is grouped by website without the model")
    _ = owner!.request("selectWorkspace", window, ["id": space.uuidString])
    // The Space must be as it was when the model was asked.
    notices = []
    stub(.success(#"{"groups":[{"label":"Swift","tabs":[1,3]},{"label":"Pasta","tabs":[2,4]}]}"#))
    chromiumLocalModel = { _, _, _, _ in try? await Task.sleep(nanoseconds: 100_000_000); return .success(#"{"groups":[{"label":"Late","tabs":[1,2]},{"label":"Later","tabs":[3,4]}]}"#) }
    let beforeChange = order(), baseline = current().topics
    _ = tidy()
    _ = owner!.request("createTab", window, ["url":"https://new.test/","title":"New","select":false])
    check(spin { notices.contains("Tabs changed while tidying; nothing was moved.") } && Array(order().prefix(4)) == beforeChange && current().topics == baseline, "tabs that changed while the model thought are left alone")
    // Cancellation: switching the setting off, a newer tidy, and a closing window drop a pending answer.
    notices = []
    _ = tidy()
    _ = owner!.request("setPowerup", window, ["name":"tidyByTopic","select":false])
    _ = spin(timeout: 0.4) { false }
    check(!notices.contains { $0.hasPrefix("Grouped") } && current().topics == baseline, "turning topic grouping off drops a pending answer")
    _ = owner!.request("setPowerup", window, ["name":"tidyByTopic","select":true])
    notices = []
    _ = tidy()
    _ = owner!.request("closeWindow", window)
    _ = spin(timeout: 0.4) { false }
    _ = owner!.request("openWindow", window)
    check(!notices.contains { $0.hasPrefix("Grouped") } && current().topics == baseline, "closing the window drops a pending answer")
    owner = nil
    chromiumLocalModel = AssistantClient.generateWithLocalModel
}

MainActor.assumeIsolated {
    // The loader: cancellable, delivered only while current. A fake fetcher stands in for the network.
    let url = URL(string: "https://suggest.invalid/?q=swi")!
    let answer = Data(#"["swi",["swift","swiftui","swi"]]"#.utf8)
    var fetched = 0, delivered: [[String]] = []
    var current = true
    let loader = ChromiumSuggestionLoader()
    loader.delay = 20_000_000
    loader.fetch = { _ in fetched += 1; return answer }
    loader.begin(query: "swi", url: url, isCurrent: { current }, deliver: { delivered.append($0) })
    check(spin { !delivered.isEmpty } && delivered == [["swift","swiftui"]] && fetched == 1, "the loader delivers parsed suggestions without the typed text")
    loader.begin(query: "swi", url: url, isCurrent: { current }, deliver: { delivered.append($0) })
    loader.cancel()
    _ = spin(timeout: 0.3) { false }
    check(fetched == 1 && delivered.count == 1, "cancelling before the pause ends sends nothing")
    loader.fetch = { _ in fetched += 1; try? await Task.sleep(nanoseconds: 150_000_000); return answer }
    loader.begin(query: "swi", url: url, isCurrent: { current }, deliver: { delivered.append($0) })
    _ = spin { fetched == 2 } // wait for the fetch to start, not a fixed time: CI runners are slower
    loader.cancel()
    _ = spin(timeout: 0.4) { false }
    check(fetched == 2 && delivered.count == 1 && !loader.isRunning, "cancelling a request in flight drops its answer")
    loader.begin(query: "swi", url: url, isCurrent: { current }, deliver: { delivered.append($0) })
    current = false
    _ = spin(timeout: 0.5) { false }
    check(delivered.count == 1, "an answer for text that is no longer typed is dropped")
    current = true
    loader.fetch = { _ in nil }
    loader.begin(query: "swi", url: url, isCurrent: { current }, deliver: { delivered.append($0) })
    _ = spin(timeout: 0.3) { false }
    check(delivered.count == 1, "a failed fetch yields no suggestions")
}

do {
    // Open N Tabs in Split View. The chain is the one the native shell runs: each chosen tab
    // joins the one before it on the right, through placeSplit.
    let owner = Bridge(root.appendingPathComponent("split-chosen"))
    let window = UUID()
    _ = owner.request("openWindow", window)
    let tabs = (0..<6).map { id(owner.request("createTab", window, ["url":"https://example.com/sc/\($0)","select":false])) }
    func layoutFacts() -> ChromiumSidebarLayout {
        let sidebar = owner.request("snapshot", window, ["sidebar":true])["sidebar"] as! [String:Any]
        return try! JSONDecoder().decode(ChromiumSidebarLayout.self, from: JSONSerialization.data(withJSONObject: sidebar))
    }
    func place(_ source: UUID, _ target: UUID) -> Bool {
        ok(owner.request("placeSplit", window, ["id":source.uuidString,"target":target.uuidString,"name":"right","expectedSplits":owner.request("snapshot", window)["splits"]!]))
    }
    check(layoutFacts().canSplit([tabs[0], tabs[1]]) && layoutFacts().canSplit(Array(tabs[0...3])), "two to four chosen tabs can open as a split")
    check(!layoutFacts().canSplit([tabs[0]]) && !layoutFacts().canSplit(Array(tabs[0...4])) && !layoutFacts().canSplit([tabs[0], tabs[0]]) && !layoutFacts().canSplit([tabs[0], UUID()]), "one tab, five tabs, a repeated tab or an unknown tab cannot")
    check(place(tabs[1], tabs[0]) && place(tabs[2], tabs[1]), "each chosen tab joins the one before it")
    let group = splitDocument(owner.request("snapshot", window)).groups.first
    check(group?.tabIDs == [tabs[0], tabs[1], tabs[2]] && splitDocument(owner.request("snapshot", window)).groups.count == 1, "the split keeps sidebar order in one group")
    check(Set(layoutFacts().splitTabs) == Set(tabs[0...2]) && !layoutFacts().canSplit([tabs[2], tabs[3]]) && layoutFacts().canSplit([tabs[3], tabs[4]]), "tabs already in a split cannot be chosen again")
}

do {
    // Option-Command-click Quick Window, archiving a closed or unused window, and the global
    // shortcut. The shortcut owner is exercised with a recording registrar: no system-wide hot key is registered here.
    var owner: Bridge? = Bridge(root.appendingPathComponent("quick-window"))
    let window = UUID()
    _ = owner!.request("openWindow", window)
    func info(_ reply: [String:Any]) -> [String:Any] { reply["quickWindow"] as? [String:Any] ?? [:] }
    func opens(_ modifiers: String, _ url: String = "https://example.com/page", isPrivate: Bool = false) -> Bool? {
        info(owner!.request("quickWindowClick", window, ["name":modifiers,"url":url,"isPrivate":isPrivate]))["opens"] as? Bool
    }
    check(opens("option+command") == true, "Option-Command-click on a web link opens Quick Window by default")
    check(opens("command") == false && opens("option") == false && opens("shift+option+command") == false && opens("control+option+command") == false && opens("") == false, "other modifier combinations keep their own meaning")
    check(opens("option+command", "mailto:a@example.com") == false && opens("option+command", "https://u:p@example.com/") == false && opens("option+command", "javascript:1") == false, "only web links without credentials open Quick Window")
    check(opens("option+command", isPrivate: true) == false, "a private window never opens Quick Window")
    _ = owner!.request("setPowerup", window, ["name":"optionCommandClickQuickWindow","select":false])
    check(opens("option+command") == false, "the Option-Command-click setting turns it off")
    _ = owner!.request("setPowerup", window, ["name":"optionCommandClickQuickWindow","select":true])
    check(opens("option+command") == true, "and back on")

    func tabsAndArchive() -> BrowserModel { model(owner!.request("snapshot", window)) }
    let before = tabsAndArchive()
    let archived = owner!.request("archiveQuickWindow", window, ["url":"https://example.com/little?x=1","title":"Little page","used":1_000_000.0])
    let entry = tabsAndArchive().archive.last
    check(ok(archived) && entry?.id == id(archived) && entry?.reason == .quickWindow && entry?.url == "https://example.com/little?x=1" && entry?.title == "Little page", "a closed Quick Window page goes to the Archive as a Quick Window entry")
    check(entry?.lastActiveAt == Date(timeIntervalSince1970: 1_000_000) && tabsAndArchive().currentWorkspace.tabs == before.currentWorkspace.tabs, "the entry keeps when the window was last used and adds no tab")
    check(code(owner!.request("archiveQuickWindow", window, ["title":"No address"])) == "url" && code(owner!.request("archiveQuickWindow", window, ["url":"about:blank"])) == "url" && tabsAndArchive().archive.count == before.archive.count + 1, "a blank or non-web page is not archived")

    func due(_ seconds: Double) -> Bool? { info(owner!.request("quickWindowDue", window, ["used":0.0,"now":seconds]))["due"] as? Bool }
    check(info(owner!.request("quickWindow", window))["archive"] as? String == "hours12" && due(12 * 3600 - 1) == false && due(12 * 3600) == true, "the default interval archives a window unused for 12 hours")
    check(ok(owner!.request("setQuickWindowArchive", window, ["name":"minutes30"])) && due(1799) == false && due(1800) == true, "the chosen interval decides when a window is due")
    check(ok(owner!.request("setQuickWindowArchive", window, ["name":"off"])) && due(1e9) == false, "Never keeps Quick Windows open")
    check(code(owner!.request("setQuickWindowArchive", window, ["name":"weekly"])) == "request" && code(owner!.request("quickWindowDue", window, ["used":0.0])) == "request", "an unknown interval or a missing time is refused")

    // The global shortcut: Off unless the saved setting names a key; nothing real is registered.
    MainActor.assumeIsolated {
        var log: [String] = []
        let hotKey = ChromiumQuickWindowHotKey(registrar: .init(register: { log.append("register \($0.title)"); return nil }, unregister: { log.append("unregister") }))
        hotKey.apply(AppSettings().quickWindowHotKey)
        check(AppSettings().quickWindowHotKey == .off && log == ["unregister"] && hotKey.current == .off, "the shortcut is Off by default and registers nothing")
        hotKey.apply(.optionCommandN)
        check(log == ["unregister", "register ⌥⌘N"] && hotKey.current == .optionCommandN, "a saved shortcut is registered")
        hotKey.apply(.off)
        check(log.last == "unregister" && hotKey.current == .off, "turning it Off releases it")
        hotKey.apply(.controlOptionSpace); hotKey.stop(); hotKey.stop()
        check(log.suffix(3) == ["register ⌃⌥Space", "unregister", "unregister"] && hotKey.current == .off, "quitting releases it, and again harmlessly")
        let refusing = ChromiumQuickWindowHotKey(registrar: .init(register: { _ in "taken" }, unregister: {}))
        refusing.apply(.optionSpace)
        check(refusing.problem == "taken", "a shortcut another app owns is reported")
        refusing.apply(.off)
        check(refusing.problem == nil, "and the report ends when it is switched off")
    }
    check(info(owner!.request("quickWindow", window))["shortcut"] as? String == "off", "the saved shortcut starts Off")
    check(ok(owner!.request("setQuickWindowShortcut", window, ["name":"optionSpace"])) && info(owner!.request("quickWindow", window))["shortcut"] as? String == "optionSpace" && info(owner!.request("quickWindow", window))["shortcutTitle"] as? String == "⌥Space", "choosing a preset saves it")
    check(code(owner!.request("setQuickWindowShortcut", window, ["name":"custom"])) == "request" && code(owner!.request("setQuickWindowShortcut", window, ["name":"nope"])) == "request" && info(owner!.request("quickWindow", window))["shortcut"] as? String == "optionSpace", "an unknown preset is refused and the saved one stays")
    owner = nil
    let reopened = Bridge(root.appendingPathComponent("quick-window"))
    check(info(reopened.request("quickWindow", window))["shortcut"] as? String == "optionSpace" && info(reopened.request("quickWindow", window))["archive"] as? String == "off", "both choices survive owner restart")
}

do {
    // Sidebar width and collapse thresholds, and the full-screen layout. The width rules are the WebKit
    // app's (`SidebarWidthRule`); the geometry is what the SwiftUI frame and the Views window both follow.
    check(SidebarWidthRule.clamped(100) == 220 && SidebarWidthRule.clamped(300) == 300 && SidebarWidthRule.clamped(900) == 380, "the sidebar is 220 to 380 points wide")
    check(SidebarWidthRule.collapses(149.9) && !SidebarWidthRule.collapses(150) && !SidebarWidthRule.collapses(240), "dragging the edge below 150 points collapses the sidebar")
    var settings = AppSettings(); settings.sidebarWidth = 9000
    check(settings.sanitized().sidebarWidth == 380 && AppSettings.defaultSidebarWidth == 242, "saved settings clamp to the same range")
    var owner: Bridge? = Bridge(root.appendingPathComponent("sidebar-width"))
    let window = UUID()
    _ = owner!.request("openWindow", window)
    func width(_ reply: [String:Any]) -> Double? { reply["sidebarWidth"] as? Double }
    func sidebarWidthFact() -> Double? { ((owner!.request("snapshot", window, ["sidebar":true])["sidebar"] as? [String:Any])?["sidebarWidth"]) as? Double }
    check(width(owner!.request("sidebarWidth", window)) == 242 && sidebarWidthFact() == 242, "the sidebar starts at the default width, and the sidebar facts carry it")
    let resized = owner!.request("setSidebarWidth", window, ["width":300.0])
    check(ok(resized) && width(resized) == 300 && resized["collapse"] as? Bool == false && sidebarWidthFact() == 300, "a drag that ends at a usable width saves it")
    let wide = owner!.request("setSidebarWidth", window, ["width":512.0])
    check(width(wide) == 380 && wide["collapse"] as? Bool == false, "a drag past the widest width saves the widest")
    let narrow = owner!.request("setSidebarWidth", window, ["width":160.0])
    check(width(narrow) == 220 && narrow["collapse"] as? Bool == false, "a drag between the threshold and the narrowest saves the narrowest")
    let collapsed = owner!.request("setSidebarWidth", window, ["width":149.0])
    check(ok(collapsed) && collapsed["collapse"] as? Bool == true && width(collapsed) == 220 && sidebarWidthFact() == 220, "a drag past the collapse threshold hides the sidebar and keeps the saved width")
    check(code(owner!.request("setSidebarWidth", window)) == "request" && code(owner!.request("setSidebarWidth", window, ["width":1e9])) == "request", "a missing or absurd width is refused")
    _ = owner!.request("setSidebarWidth", window, ["width":333.0])
    owner = nil
    owner = Bridge(root.appendingPathComponent("sidebar-width"))
    check(width(owner!.request("sidebarWidth", window)) == 333, "the saved width survives owner restart")

    let size = CGSize(width: 1000, height: 700)
    let framed = ChromiumWindowMetrics.page(size: size, sidebar: 240)
    check(framed == CGRect(x: 240, y: 37, width: 755, height: 658) && ChromiumWindowMetrics.card(size: size, sidebar: 240) == CGRect(x: 240, y: 5, width: 755, height: 690), "Flare's frame keeps the 5 pt inset and the 32 pt page bar")
    check(ChromiumWindowMetrics.page(size: size, sidebar: 0) == CGRect(origin: .zero, size: size) && ChromiumWindowMetrics.card(size: size, sidebar: 0) == CGRect(origin: .zero, size: size) && !ChromiumWindowMetrics.showsBar(true, sidebar: 0) && ChromiumWindowMetrics.showsBar(true, sidebar: 240) && !ChromiumWindowMetrics.showsBar(false, sidebar: 240), "a collapsed sidebar gives the page the whole window with no page bar, and the toolbar setting still rules once it returns")
    check(abs(ChromiumWindowMetrics.commandBarTop(height: 1073) - 369.5) < 0.5 && ChromiumWindowMetrics.commandBarTop(height: 40) == 24 && ChromiumWindowMetrics.commandBarWidth == 764, "the command bar is 764 wide and centred (top 369 at 1073 pt), never above 24 points")
    check(ChromiumWindowMetrics.page(size: size, sidebar: 0, immersive: true) == CGRect(origin: .zero, size: size) && ChromiumWindowMetrics.card(size: size, sidebar: 0, immersive: true) == CGRect(origin: .zero, size: size), "an immersive window gives the page the whole window")
    check(ChromiumWindowMetrics.isImmersive(fullScreen: true, sidebar: 0) && !ChromiumWindowMetrics.isImmersive(fullScreen: true, sidebar: 240) && !ChromiumWindowMetrics.isImmersive(fullScreen: false, sidebar: 0) && !ChromiumWindowMetrics.isImmersive(fullScreen: true, sidebar: nil), "full screen is immersive only with the sidebar hidden in Flare's own window")
    check(ChromiumWindowMetrics.nearCorner(CGPoint(x: 72, y: 60)) && !ChromiumWindowMetrics.nearCorner(CGPoint(x: 73, y: 10)) && !ChromiumWindowMetrics.nearCorner(CGPoint(x: 10, y: 61)), "the sidebar button appears when the pointer is within 72 by 60 points of the corner")
    check(ChromiumWindowMetrics.cornerZone.width >= ChromiumWindowMetrics.cornerButton.maxX && ChromiumWindowMetrics.cornerZone.height >= ChromiumWindowMetrics.cornerButton.maxY, "the button lies inside the zone that shows it")
}

do {
    // Extension commands in the command bar. The engine's list is a fixture; nothing here loads an extension.
    let dir = root.appendingPathComponent("extension-commands", isDirectory: true)
    var owner: Bridge? = Bridge(dir)
    let window = UUID()
    _ = owner!.request("openWindow", window)
    let ublock = String(repeating: "a", count: 31) + "b", notes = String(repeating: "c", count: 32)
    func action(_ id: String, _ name: String, enabled: Bool = true) -> [String: Any] { ["id": id, "name": name, "title": name + " title", "enabled": enabled] }
    func ask(_ query: String, _ list: [[String: Any]]) -> [[String: Any]] {
        (owner!.request("palette", window, ["name": query, "url": "https://example.com/", "extensions": list])["palette"] as? [[String: Any]]) ?? []
    }
    let list = [action(ublock, "uBlock Origin Lite"), action(notes, "Page Notes"), action(String(repeating: "d", count: 32), "Hidden Here", enabled: false)]
    let found = ask("ublock", list)
    let row = found.first { $0["title"] as? String == "Open uBlock Origin Lite" }
    check(row != nil && row?["kind"] as? String == "command" && (row?["subtitle"] as? String) == "uBlock Origin Lite · Extension", "an installed extension's action is a command bar result")
    check((row?["step"] as? [String: Any])?["operation"] as? String == "runExtension" && (row?["step"] as? [String: Any])?["name"] as? String == ublock, "choosing it runs that extension's action by its engine ID")
    check(ask("notes", list).contains { $0["title"] as? String == "Open Page Notes" } && !ask("notes", list).contains { $0["title"] as? String == "Open uBlock Origin Lite" }, "search narrows the extensions by name")
    check(ask("extension", list).filter { ($0["subtitle"] as? String)?.hasSuffix("· Extension") == true }.count == 2, "searching for extension lists the enabled ones")
    check(!ask("hidden", list).contains { $0["title"] as? String == "Open Hidden Here" }, "an action disabled on this page is not offered")
    check(!ask("ublock", []).contains { ($0["subtitle"] as? String)?.hasSuffix("· Extension") == true }, "with no extension list (stock engine) nothing is offered")
    let bad: [[String: Any]] = [action("short", "Bad Id"), action(String(repeating: "z", count: 32), "Not A To P"), action(ublock, "  "), action(notes, "Page Notes"), action(notes, "Page Notes Again")]
    let kept = ask("extension", bad).filter { ($0["subtitle"] as? String)?.hasSuffix("· Extension") == true }
    check(kept.count == 1 && kept[0]["title"] as? String == "Open Page Notes", "malformed or repeated engine IDs and empty names are dropped")
    check(ChromiumExtensionCommands.installation(for: ublock) == ChromiumExtensionCommands.installation(for: ublock) && ChromiumExtensionCommands.installation(for: ublock) != ChromiumExtensionCommands.installation(for: notes), "an extension keeps one identity across queries")
    let many = (0..<80).map { n in action(String(repeating: "e", count: 30) + String(UnicodeScalar(97 + n / 10)!) + String(UnicodeScalar(97 + n % 10)!), "Ext \(n)") }
    check(ChromiumExtensionCommands.descriptors((try? JSONDecoder().decode([ChromiumExtensionAction].self, from: JSONSerialization.data(withJSONObject: many))) ?? []).descriptors.count == ChromiumExtensionCommands.maxActions, "the list is bounded")
    check(code(owner!.request("palette", window, ["name": "x", "extensions": [["id": 1]]])) == "request", "a malformed extension list is refused")
    owner = nil
}

runChromiumDownloadTests(root: root)
runChromiumSitePermissionTests(root: root)
runChromiumMediaTests(root: root)
MainActor.assumeIsolated { runToastPeekHintTests(root: root) }
MainActor.assumeIsolated { runFindBarTests(root: root) }
MainActor.assumeIsolated { runBlankWindowAndUnloadTests(root: root) }
runBoostScriptTests(root: root)
do { let boostEditorBridge = Bridge(root.appendingPathComponent("boost-script-editor", isDirectory: true)); runBoostScriptEditorTests { boostEditorBridge.request($0, UUID(), $1) } }
do { let autofillBridge = Bridge(root.appendingPathComponent("autofill-layout", isDirectory: true)); runAutofillSettingsTests { autofillBridge.request($0, UUID(), $1) } }
do {
    let commandsBridge = Bridge(root.appendingPathComponent("extension-shortcuts-layout", isDirectory: true))
    let commandsWindow = UUID()
    _ = commandsBridge.request("openWindow", commandsWindow)
    runExtensionCommandTests { commandsBridge.request($0, commandsWindow, $1) }
}
MainActor.assumeIsolated { runExtensionCommandModelTests() }
MainActor.assumeIsolated { runChromiumTranslationTests(); runCaptureTests(root: root); runChromiumFaviconTests(root: root); runClipboardActionsTests(); runWorkspaceSwipeSeamTests(); runWorkspaceSwipeRegionTests(); workspaceAppearanceTests() }
MainActor.assumeIsolated { runTabIconAndQuoteTests() }
// UI test files, one per area.
MainActor.assumeIsolated { runSidebarTests(root: root); runBridgeTests(root: root); runThemePickerTests(root: root); runLibraryTests(root: root); runSettingsTests(root: root); runPageToolsTests(root: root); runCreateSpaceTests(); runThemeLivePreviewTests() }
MainActor.assumeIsolated { runSpaceDragTests(root: root) }
MainActor.assumeIsolated { runSidebarActionTests(root: root) }
MainActor.assumeIsolated { runTopStripTests() }
MainActor.assumeIsolated { runArchiveRestoreTests() }
MainActor.assumeIsolated { runPanelKitTests() }
MainActor.assumeIsolated { runPanelConversionTests() }
MainActor.assumeIsolated { runPanelCaptureTranslateTests() }
MainActor.assumeIsolated { runThemeDesignerPanelTests() }
MainActor.assumeIsolated { runSettingsWindowFrameTests() }
MainActor.assumeIsolated { runSplitStripAddressTests() }
MainActor.assumeIsolated { runSpaceDeletionTests(root: root) }
MainActor.assumeIsolated { runThemeCardTests() }
MainActor.assumeIsolated { runPastelThemeLibraryTests() }
MainActor.assumeIsolated { runPrivateStartPageTests() }
MainActor.assumeIsolated { runDeveloperHostTests() }
MainActor.assumeIsolated { runStartPageTests() }
MainActor.assumeIsolated { runNewTabCommandBarTests() }
MainActor.assumeIsolated { runRadiantSpaceSleepTests() }
MainActor.assumeIsolated { runPageCardFullscreenTests() }
MainActor.assumeIsolated { runTrafficLightAlignTests() }
MainActor.assumeIsolated { runPeekCardAlignTests() }
MainActor.assumeIsolated { runPeekCardRevealTopTests() }
MainActor.assumeIsolated { runPageCardOverlayTests() }
runBrowserMigrationTests(root: root)
MainActor.assumeIsolated { runSpaceShareTests() }
MainActor.assumeIsolated { runChromiumFaviconRulesTests(root: root); runChromiumPerformanceSourceTests() }
MainActor.assumeIsolated { runFaviconRowSelectionTests() }
MainActor.assumeIsolated { runLibraryStartPageTests() }
MainActor.assumeIsolated { runSidebarTabsUXTests() }
MainActor.assumeIsolated { runSettingsPanelsUXTests() }
MainActor.assumeIsolated { runFindBarAccessibilityTests() }
MainActor.assumeIsolated { runSplitAddressFadeTests() }
MainActor.assumeIsolated { runSidebarResizeBandTests() }
MainActor.assumeIsolated { runNavHistoryButtonsTests() }
MainActor.assumeIsolated { runSidebarBottomTopStripTests() }
MainActor.assumeIsolated { runSidebarHeaderTests() }
MainActor.assumeIsolated { runCommandBarRulesTests() }
MainActor.assumeIsolated { runSidebarCardsTests() }
MainActor.assumeIsolated { runFirstClickTests() }
MainActor.assumeIsolated { runFlareIconTests() }
runEmptyWindowTests()
runWindowsPlanTests()
runPowerupsProviderTests()
print("\(checks) Chromium layout checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
