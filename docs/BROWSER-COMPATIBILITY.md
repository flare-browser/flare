# Extensions and browser transfer

Flare runs on Chromium (CEF). It does not yet provide full Chrome compatibility.

## Extensions

On macOS 15.4 or later, open **File → Extensions** or **Settings → Advanced → Manage Extensions**.
Choose **Load Unpacked**, select a folder containing `manifest.json`, and review its permissions and websites.
The installation belongs to the Profile named in that confirmation.
The page tools panel provides buttons for enabled extension actions.

Flare loads extensions through Chromium's extension system, including supported Manifest V3 features.
It does not emulate missing Chrome APIs.
Chrome Web Store extensions install from their store page with Page Tools ▸ Install This Store Extension, which shows
Chromium's permission dialog (checked with uBlock Origin Lite, which stays enabled after a restart). The store's own
"Add to Chrome" button is not the supported path. CRX files, native messaging applications and some window/tab
operations remain unsupported; automatic updates of store extensions are untested.
Unpacked extensions from their developers also work.
Installed extensions must be reviewed individually; fixture tests do not certify all extensions.

Each Profile has a separate extension controller and storage identity.
Private windows have no extension controller.
Disable stops the extension; reload existing pages to clear changes it already made.
Removal revokes authorization and unloads the extension, while retaining its package as an inactive local backup.
Removing a Profile first revokes its extensions.
Inactive packages and Chromium-managed extension storage can remain after removal; this control is not secure data erasure.

Flare copies packages to its data directory and records a fingerprint after permission approval.
Changed installed files cannot reuse that approval; remove the installation and review a fresh copy.
Packages cannot contain symbolic links or special files.
Limits are 32 installations, 4,096 files per package, 16 MB per file, and 128 MB per package.
Flare data exports exclude extension packages, permissions, and runtime storage. Reinstall extensions after restoring an export.

## Import into Flare

Open **File → Import from Another Browser**.
Choose a detected browser and its source Profile, then review the preview and capacity warnings.
Nothing changes in Flare until you press **Import**. Source files are never overwritten.

| Source | Data currently read |
|---|---|
| Chrome, Brave, Edge, Vivaldi, Chromium, Opera, Opera GX | Bookmarks and folders, plus recent history, from each Profile (Opera keeps one Profile) |
| Safari | Bookmarks and history; macOS requires Full Disk Access, and Flare says so instead of listing nothing |
| Firefox, Zen | Bookmarks and history from every profile's `places.sqlite` |
| Selected files | Netscape bookmark HTML, Chromium `Bookmarks` JSON, or Safari bookmark plist |

**Choose Bookmark File** works even when the source browser is absent.
The HTML reader does not execute scripts or fetch resources.
Imports add new Spaces. History merges into the Flare Profile selected when you press **Import**.
History import is unavailable in private windows.

Passwords, cookies, login sessions, extensions, open-tab sessions of other browsers, and browser settings are not migrated.
Imported Spaces are added after your own; a Space whose name is taken gets a numbered name.

History is capped at the most recent 5,000 entries per selected source Profile.
Bookmark files are limited to 16 MB, 100,000 entries, and 64 levels before Flare's Space limits apply.
Flare shows predicted omissions before import and reports actual imported and omitted counts afterward.
Only HTTP and HTTPS page addresses are retained. Embedded URL credentials are removed; queries and fragments are preserved.

SQLite history reads use a consistent backup snapshot, including committed write-ahead log data.
Busy databases, permission failures, damaged formats, and incomplete reads produce errors.
If access fails, close the source browser and retry; macOS can require Full Disk Access.

## Export from Flare

**File → Export Bookmarks** writes standard bookmark HTML.
Each Space becomes a folder containing its Favorites, pinned folders, and open web tabs.
It excludes blank tabs, unsafe address schemes, and embedded URL credentials.

[Chrome](https://support.google.com/chrome/answer/96816?hl=en) and
[Brave](https://support.brave.com/hc/en-us/articles/360019782291-How-do-I-import-or-export-browsing-data)
document HTML bookmark import.
Destination browsers control how folders appear after import.

**Export Flare Data** additionally copies supported Flare documents and media with checksums.
Use **Restore Data Copy** to verify and restore that package to a new directory.
This retains Flare-specific data; other browsers do not understand Flare document JSON.

## Saved forms

### Saved forms

**File → Saved Logins** provides explicit inspection, save, update, fill, and removal.
Passwords stay in macOS Keychain. Metadata belongs to the selected Profile.
Eligible login forms use HTTPS, POST, a same-origin action, and one visible username/password pair.
Private windows, embedded forms, multi-step logins, and passkeys are unsupported.

**File → Saved Addresses** manages local contact addresses for that Profile.
Inspection lists separate shipping and billing sections from explicit HTML autocomplete labels.
Filling preserves existing values and requires the inspected document, nodes, and same-origin form action to remain unchanged.
Payment fields and passwords are excluded. No form submits automatically.
Neither workflow dispatches field-change events. Some framework-controlled sites require manual editing after filling.
The website can read values that the user chooses to fill.
These panels also appear in page tools. Profile changes and navigation dismiss them.

### Acceptance limits

The core compatibility tests use temporary data and cover extension package fingerprints and transfer fixtures.
Extension runtime behavior (content scripts, Manifest V3 workers, storage, request blocking, revocation) is not covered by them.
Native popup presentation, installation dialogs, real third-party extensions, and imports from every released source-browser version still need manual acceptance.
