# Third-party notices

The MIT license covers the project-owned code in this source distribution.
It does not relicense system frameworks, external services, imported content, or third-party trademarks.

## System dependencies

Flare links frameworks and libraries supplied by macOS and Apple's SDK.
These include AppKit, SwiftUI, Translation, EventKit, AVKit, PDFKit, Security, and SQLite.
The app does not bundle copies of these frameworks.
Their respective owners' terms continue to apply.
SF Symbols and system fonts come from the operating system; they are not separate assets in this source package.

## Branding and artwork

The Flare app icon (the `.icns` files in `Resources/`) is original artwork made for Flare with the help of an AI
image tool, and is released with the project under its MIT license. Local identity-card artwork is drawn by project code.
Browser and service names in import tools or integrations identify their external products.
Those references do not imply endorsement or grant rights to external brands.

## Runtime content

Websites, favicons, downloaded files, imported bookmarks, and imported media retain their own rights and terms.
A Flare data export is user data, not part of Flare's source license.
Optional local models and external integration services retain their own licenses and terms.
Flare does not distribute a model in this source package.

## Chromium Embedded Framework

`Flare.app` bundles the Chromium Embedded Framework distribution pinned in `Chromium/cef.lock.json`. It is not
covered by Flare's MIT license. CEF's BSD license is copied into the app's Resources directory as `CEF-LICENSE.txt`.
Chromium's third-party acknowledgements are available at `chrome://credits`, and its framework resources must be
retained. The source package contains Flare's host code and dependency metadata, not CEF binaries.

When adding third-party code or assets, keep their copyright and license notices and record their origin and license
here.

## Engine patches

`Chromium/cef-patches/` modifies the Chromium Embedded Framework and Chromium source. Each patch is a change to
files distributed under those projects' BSD-style licenses, and the changed files remain under those licenses:

- CEF: `Chromium/licenses/CEF-LICENSE.txt` (Copyright Marshall A. Greenblatt; BSD 3-Clause style).
- Chromium: `Chromium/licenses/Chromium-LICENSE.txt` (Copyright The Chromium Authors; BSD 3-Clause style).

New files added by the patches carry the same BSD-style terms so they can be merged upstream. Flare's own shell
code outside `Chromium/cef-patches/` is MIT-licensed.
