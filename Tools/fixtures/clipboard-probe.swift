import AppKit
import Foundation

// Original pasteboard data lives only in this process. Never serialize it or its types.
@main
struct ClipboardProbe {
    @MainActor static func main() {
        let board = NSPasteboard.general
        var saved: [[(NSPasteboard.PasteboardType, Data)]]?
        var lastOwnedWrite: Int?
        var snapshotCount: Int?
        func restore() -> Bool {
            guard let saved else { return false }
            guard let owned = lastOwnedWrite else { return board.changeCount == snapshotCount }
            guard board.changeCount == owned else { return false }
            let items = saved.map { values in
                let item = NSPasteboardItem()
                for (type, data) in values { item.setData(data, forType: type) }
                return item
            }
            board.clearContents()
            let ok = items.isEmpty || board.writeObjects(items)
            lastOwnedWrite = ok ? nil : board.changeCount
            return ok
        }
        defer { _ = restore() }
        while let line = readLine() {
            var ok = false
            if let data = line.data(using: .utf8), let command = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                switch command["operation"] {
                case "snapshot":
                    if saved == nil {
                        let before = board.changeCount
                        var snapshot: [[(NSPasteboard.PasteboardType, Data)]] = []
                        var complete = !(board.pasteboardItems?.isEmpty ?? true) || (board.types?.isEmpty ?? true)
                        for item in board.pasteboardItems ?? [] {
                            var values: [(NSPasteboard.PasteboardType, Data)] = []
                            for type in item.types {
                                guard let data = item.data(forType: type) else { complete = false; break }
                                values.append((type, data))
                            }
                            snapshot.append(values)
                        }
                        if complete && before == board.changeCount { saved = snapshot; snapshotCount = before; ok = true }
                    }
                case "ready":
                    if saved != nil { ok = board.changeCount == (lastOwnedWrite ?? snapshotCount) }
                case "expect":
                    if saved != nil, let expected = command["text"] {
                        let before = board.changeCount
                        ok = board.string(forType: .string) == expected && before == board.changeCount
                        if ok { lastOwnedWrite = before }
                    }
                case "seed":
                    if saved != nil, let text = command["text"] {
                        // Refuse to overwrite a clipboard changed since our last proven fixture write.
                        guard board.changeCount == (lastOwnedWrite ?? snapshotCount) else { break }
                        board.clearContents()
                        ok = board.setString(text, forType: .string)
                        lastOwnedWrite = board.changeCount
                    }
                case "restore": ok = restore(); if ok { saved = nil }
                default: break
                }
            }
            let response: [String: Any] = ["ok": ok, "count": board.changeCount]
            if let data = try? JSONSerialization.data(withJSONObject: response), let text = String(data: data, encoding: .utf8) {
                print(text); fflush(stdout)
            }
        }
    }
}
