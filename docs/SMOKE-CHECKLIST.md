# Flare smoke checklist (run by hand on every packaged build)

A build is shippable only when every line passes on `build/Flare.app`. Note the build log number and any failure.

1. **Launch**: the app opens on the last session in under 2 s. There is no Chromium landing page and no start page.
2. **New tab**: ⌘T and the sidebar's New Tab open the command bar, and no tab is created until something is chosen. Esc closes the bar and leaves no tab.
3. **Search**: type `linkedin` and press Return (or choose the Google search). The results load in a new tab.
4. **Address**: type `example.com` and press Return. The page loads, and its row title and favicon appear.
5. **Close and reopen**: ⌘W closes the tab and the app does not crash. ⌘⇧T brings it back. Closing the last tab leaves the blank window.
6. **Space switch**: click a Space dot or swipe. The tabs and theme change, with no flash.
7. **Pin and favorite**: right-click and choose Pin, then Add to Favorites. The tile appears in the Favorites row, and Remove takes it out.
8. **Split**: right-click a tab and choose Add Split. Both panes load. Separate splits them again.
9. **Find**: ⌘F, type a word, and confirm the matches highlight. Esc closes find.
10. **Download**: download a file. It shows in Downloads and opens from there.
11. **Sign in**: log in to Google. Quit and relaunch, and you are still logged in (the keychain prompt does not appear again).
12. **Powerups**: Settings ▸ Powerups ▸ Groq. Save a key, then Check Connection lists models. Ask on Page answers.
