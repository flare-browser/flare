import Foundation

struct PageTranslationSegment: Codable, Equatable {
    let id: String
    let text: String
}

struct PageTranslationSnapshot: Decodable, Equatable {
    let token: String
    let segments: [PageTranslationSegment]
}

/// Keeps text identities separate from translation output. A complete validated batch is committed once.
enum PageTranslationRules {
    static let maxSegments = 512
    static let maxCharacters = 64_000 // UTF-16 units, matching WebKit strings.
    static let maxSegmentCharacters = 6_000
    static let maxResponseCharacters = maxCharacters * 4
    static let maxSnapshotBytes = maxCharacters * 6 + maxSegments * 100

    static func snapshot(_ json: String, token: String) throws -> PageTranslationSnapshot {
        guard json.utf8.count <= maxSnapshotBytes else { throw FailureReason("This page is too large to translate in place.") }
        let result = try JSONDecoder().decode(PageTranslationSnapshot.self, from: Data(json.utf8))
        guard result.token == token, !result.segments.isEmpty, result.segments.count <= maxSegments else {
            throw FailureReason("This page has no supported text or exceeds the translation limit.")
        }
        var ids = Set<String>(), count = 0
        for (index, segment) in result.segments.enumerated() {
            guard ids.insert(segment.id).inserted, segment.id == String(index),
                  !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  segment.text.utf16.count <= maxSegmentCharacters else { throw FailureReason("The page returned an invalid text segment.") }
            count += segment.text.utf16.count
        }
        guard count <= maxCharacters else { throw FailureReason("This page is too large to translate in place.") }
        return result
    }

    static func responses(_ results: [PageTranslationSegment], for snapshot: PageTranslationSnapshot) throws -> [PageTranslationSegment] {
        guard results.count == snapshot.segments.count else { throw FailureReason("Translation did not return every text segment. The page was left unchanged.") }
        let expected = Set(snapshot.segments.map(\.id))
        var seen = Set<String>(), count = 0
        for result in results {
            guard expected.contains(result.id), seen.insert(result.id).inserted,
                  !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FailureReason("Translation returned an invalid text segment. The page was left unchanged.")
            }
            count += result.text.utf16.count
        }
        guard count <= maxResponseCharacters else { throw FailureReason("The translated page exceeds the size limit. The page was left unchanged.") }
        return results
    }
}


/// Exact-origin language choice, owned by the Profile's site-preference store.
struct PageTranslationPreference: Codable, Equatable {
    var source: String
    var target: String
    var sanitized: Self? {
        func valid(_ value: String) -> Bool {
            !value.isEmpty && value.count <= 80 && value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
        }
        guard (source == "auto" || valid(source)), valid(target), target != "auto", source != target else { return nil }
        return self
    }
}

/// The page-side steps of an in-place translation, as function bodies. They take string arguments (`token`, and `output` for
/// apply) and return a value, so each engine runs them in the isolated world or evaluation it has: WebKit through
/// `callAsyncJavaScript`, Chromium through `wrapped`. Page text only ever leaves as JSON data and returns as data.
enum PageTranslationScripts {
    static let capture = """
    const previous=window.__flarePageTranslation;
    if(previous && previous.applied)return JSON.stringify({error:'Restore the original before translating again.'});
    const entries=[], segments=[];let size=0, examined=0;
    if(!document.body)return JSON.stringify({error:'This document has no page text.'});
    const excluded='script,style,noscript,textarea,input,select,option,code,pre,svg,math,[contenteditable]:not([contenteditable="false"]),[translate="no"],.notranslate,[hidden]';
    function blocked(element){
      let current=element;
      while(current){if(current.closest(excluded))return true;const root=current.getRootNode();current=root&&root.host?root.host:null;}
      return false;
    }
    const roots=[document.body];
    if(document.body.shadowRoot)roots.push(document.body.shadowRoot);
    while(roots.length){
      const root=roots.pop(),walk=document.createTreeWalker(root,NodeFilter.SHOW_TEXT|NodeFilter.SHOW_ELEMENT);
      while(walk.nextNode()){
        if(++examined>20000)return JSON.stringify({error:'This document exceeds the translation scan limit.'});
        const node=walk.currentNode;
        if(node.nodeType===Node.ELEMENT_NODE){if(node.shadowRoot&&!blocked(node))roots.push(node.shadowRoot);continue;}
        const parent=node.parentElement||(node.parentNode&&node.parentNode.host),text=node.data;
        if(!parent || !text.trim() || blocked(parent))continue;
        if(parent.getClientRects().length===0 || getComputedStyle(parent).visibility==='hidden')continue;
        size+=text.length;
        if(entries.length>=512 || size>64000 || text.length>6000)return JSON.stringify({error:'This page exceeds the in-place translation limit. Select a shorter passage to translate instead.'});
        const id=String(entries.length);entries.push({node:node,original:text,translated:null});segments.push({id:id,text:text});
      }
    }
    window.__flarePageTranslation={token:token,entries:entries,applied:false};
    return JSON.stringify({token:token,segments:segments});
    """
    static let apply = """
    const state=window.__flarePageTranslation, items=JSON.parse(output);
    if(!state || state.token!==token || state.applied || items.length!==state.entries.length)return false;
    for(const entry of state.entries){if(!entry.node.isConnected || entry.node.data!==entry.original)return false;}
    const replacements=[];
    for(const item of items){const index=Number(item.id);if(!Number.isInteger(index)||!state.entries[index]||typeof item.text!=='string')return false;
      const e=state.entries[index],leading=(e.original.match(/^\\s*/)||[''])[0],trailing=(e.original.match(/\\s*$/)||[''])[0];
      replacements.push({entry:e,text:leading+item.text.trim()+trailing});}
    for(const replacement of replacements){replacement.entry.translated=replacement.text;replacement.entry.node.data=replacement.text;}
    state.applied=true;return true;
    """
    static let restore = """
    const state=window.__flarePageTranslation;if(!state||state.token!==token)return -1;
    let restored=0;for(const e of state.entries){if(e.node.isConnected && e.node.data===e.translated){e.node.data=e.original;restored++;}}
    delete window.__flarePageTranslation;return restored;
    """

    /// One body as a self-contained expression: the arguments become JSON string literals bound to the body's parameter names.
    static func wrapped(_ body: String, arguments: [String: String]) -> String {
        let names = arguments.keys.sorted()
        let values = names.map { name -> String in
            let data = (try? JSONEncoder().encode(arguments[name] ?? "")) ?? Data("\"\"".utf8)
            return String(decoding: data, as: UTF8.self)
        }
        return "(function(\(names.joined(separator: ","))){\n\(body)\n})(\(values.joined(separator: ",")))"
    }
}
