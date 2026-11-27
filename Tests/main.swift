// Headless self-test of the pure Core and Engine logic that the Chromium app still compiles.
// Creates no windows and touches no user data: everything lives under a temporary directory.
import AppKit

_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)

let root = FileManager.default.temporaryDirectory.appendingPathComponent("flare-selftest-\(UUID().uuidString)", isDirectory: true)
try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

runCoreTests(root: root)
runSoftwareUpdateTests(root: root)
runPortableDataTests(root: root)
runPortableVideoExportTests(root: root)
runSidebarItemTests(root: root)
runShortcutBindingTests()
runIdentityCardTests(root: root)
runThemeDesignTests(root: root)
runThemeColorFieldTests()
runActionSymbolTests()
MainActor.assumeIsolated {
    runTranslationPreferenceTests(root: root)
    var videoTestsDone = false
    Task { @MainActor in await runMediaVideoTests(root: root); videoTestsDone = true }
    check(spin(timeout: 60) { videoTestsDone }, "local video integration tests complete")
    runMonochromeTests(root: root)
    runDynamicFaviconTests(root: root)
    runBoostStyleTests(root: root)
    runDeveloperToolsTests(root: root)
    runSitePreferencesTests(root: root)
    runMediaTests(root: root)
    runBoostTests(root: root)
    runBrowserCompatibilityTests(root: root)
    runExtensionTests(root: root)
    runExportTests(root: root)
    runChromeCorrectnessTests()
    runAssistantSetupTests()
    runPowerupTransportTests()
}
runAssistantTests(root: root)
runModelTests(root: root)
runNewTabSettingsTests()
MainActor.assumeIsolated { runPreservationTests(root: root) }
MainActor.assumeIsolated {
    runWorkspaceFavoriteTests(root: root)
    runSplitDirectionalTests(root: root)
    runCaptureTests(root: root)
}

try? FileManager.default.removeItem(at: root)
print(failures == 0 ? "OK: \(checks) checks passed" : "FAILED: \(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
