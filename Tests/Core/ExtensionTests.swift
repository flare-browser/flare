import AppKit
import Network
import WebKit

@MainActor
func runExtensionTests(root: URL) {
    let source = freshDirectory(root, "extension-source")
    write(#"{"manifest_version":3,"name":"Flare Compatibility Probe","description":"Local integration fixture","version":"1.0","permissions":["storage","tabs","declarativeNetRequest"],"commands":{"probe_command":{"description":"Probe command","suggested_key":{"mac":"Command+Shift+Y","default":"Ctrl+Shift+Y"}}},"declarative_net_request":{"rule_resources":[{"id":"rules","enabled":true,"path":"rules.json"}]},"background":{"service_worker":"worker.js"},"content_scripts":[{"matches":["http://127.0.0.1/*"],"js":["content.js"]}],"action":{"default_popup":"popup.html"}}"#, to: source.appendingPathComponent("manifest.json"))
    write("chrome.commands.onCommand.addListener(command => chrome.storage.local.set({lastCommand:command})); chrome.runtime.onMessage.addListener((message, sender, reply) => { Promise.all([chrome.storage.local.set({probe: 'stored'}), chrome.tabs.query({})]).then(results => reply({worker: 'ok', tabs:results[1].length})); return true; });", to: source.appendingPathComponent("worker.js"))
    write("chrome.runtime.sendMessage({probe:true}, reply => { if (chrome.runtime.lastError) { document.documentElement.dataset.extensionError = chrome.runtime.lastError.message; return; } chrome.storage.local.get('probe').then(data => { document.documentElement.dataset.flareExtension = JSON.stringify({worker:reply.worker,storage:data.probe,tabs:reply.tabs}); }); });", to: source.appendingPathComponent("content.js"))
    write(#"[{"id":1,"priority":1,"action":{"type":"block"},"condition":{"urlFilter":"/blocked.js","resourceTypes":["script"]}}]"#, to: source.appendingPathComponent("rules.json"))
    write("<!doctype html><title>Extension popup</title><script src='popup.js'></script>", to: source.appendingPathComponent("popup.html"))
    write("chrome.runtime.sendMessage({probe:true}, reply => { document.title = reply.worker; });", to: source.appendingPathComponent("popup.js"))
    do {
        let inventory = try ExtensionPackage.inventory(source)
        let target = root.appendingPathComponent("extension-copy")
        let copied = try ExtensionPackage.copy(source, to: target)
        check(copied.fingerprint == inventory.fingerprint && copied.entries.count == 6, "extension package copy preserves all resource bytes and its fingerprint")
        write("changed", to: target.appendingPathComponent("worker.js"))
        let changed = try ExtensionPackage.inventory(target)
        check(changed.fingerprint != inventory.fingerprint, "changed extension code changes the authorization fingerprint")
        let link = source.appendingPathComponent("escape.js")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target.appendingPathComponent("worker.js"))
        do { _ = try ExtensionPackage.inventory(source); check(false, "linked extension resources are refused") }
        catch { check(true, "linked extension resources are refused") }
        try FileManager.default.removeItem(at: link)
    } catch { check(false, "extension package fixture: \(error)") }
}
