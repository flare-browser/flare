#!/usr/bin/env bash
# Exercises the real domain/store bridge. Never opens Chromium or user profiles.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/flare-layout-tests.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
sources=()
while IFS= read -r source; do sources+=("$source"); done < <(python3 - <<'PY'
import json
for source in json.load(open('App/layout-sources.json'))['sources']: print(source)
PY
)
swiftc -module-name FlareLayoutTests "${sources[@]}" Tests/Core/Harness.swift Tests/App/WorkspaceSwipeTests.swift Tests/App/WorkspaceAppearanceTests.swift Tests/App/ClipboardActionsTests.swift Tests/App/FaviconTests.swift Tests/App/ChromiumFaviconRulesTests.swift Tests/App/DownloadTests.swift Tests/App/SitePermissionTests.swift Tests/App/TranslationTests.swift Tests/App/MediaTests.swift Tests/App/ToastPeekHintTests.swift Tests/App/FindBarTests.swift Tests/App/BlankWindowAndUnloadTests.swift Tests/App/BoostScriptTests.swift Tests/App/ExtensionCommandTests.swift Tests/App/AutofillSettingsTests.swift Tests/App/BoostScriptEditorTests.swift Tests/App/TabIconAndQuoteTests.swift Tests/App/SidebarTests.swift Tests/App/BridgeTests.swift Tests/App/ThemePickerTests.swift Tests/App/LibraryTests.swift Tests/App/SettingsTests.swift Tests/App/PageToolsTests.swift Tests/App/CreateSpaceTests.swift Tests/App/SpaceDragTests.swift Tests/App/TopStripTests.swift Tests/App/ArchiveRestoreTests.swift Tests/App/SidebarActionTests.swift Tests/App/PanelKitTests.swift Tests/App/PanelConversionTests.swift Tests/App/PanelSharedRulesTests.swift Tests/App/ThemeDesignerPanelTests.swift Tests/App/SettingsWindowFrameTests.swift Tests/App/SplitStripAddressTests.swift Tests/App/SpaceDeletionTests.swift Tests/App/ThemeCardTests.swift Tests/App/PastelThemeLibraryTests.swift Tests/App/PrivateStartPageTests.swift Tests/App/DeveloperHostTests.swift Tests/App/StartPageTests.swift Tests/App/NewTabCommandBarTests.swift Tests/App/RadiantSpaceSleepTests.swift Tests/App/PageCardFullscreenTests.swift Tests/App/TrafficLightAlignTests.swift Tests/App/BrowserMigrationTests.swift Tests/App/SpaceShareTests.swift Tests/App/LibraryStartPageTests.swift Tests/App/SidebarTabsUXTests.swift Tests/App/SettingsPanelsUXTests.swift Tests/App/FindBarAccessibilityTests.swift Tests/App/SplitAddressFadeTests.swift Tests/App/SidebarResizeBandTests.swift Tests/App/NavHistoryButtonsTests.swift Tests/App/SidebarBottomTopStripTests.swift Tests/App/SidebarHeaderTests.swift Tests/App/CommandBarRulesTests.swift Tests/App/SidebarCardsTests.swift Tests/App/FlareIconTests.swift Tests/App/FirstClickTests.swift Tests/App/EmptyWindowTests.swift Tests/App/WindowsPlanTests.swift Tests/App/PowerupsProviderTests.swift Tests/App/main.swift -o "$stage/layout-tests"
"$stage/layout-tests"
