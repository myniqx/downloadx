# dlx: the desktop download manager

A Flutter app for Linux and Windows, also buildable for Android, on top of the
[Dart engine](../downloadx_dart). It works together with the
[browser extension](../dlx_extension) and with agents over MCP.

## What it does

- **All downloads in one list**: search, filters, sorting, resume all, pause all,
  clear finished. Opening one shows its progress, connections, options and log.
  Several can be selected at once; see [Keyboard](#keyboard).
- **Adding is quick.** Paste one address or a whole list, or drag links onto the
  window. The form shows name and size first and warns when the disk is too small.
- **A window per download.** Links from the browser and "New download" from the
  tray open their own small window. It first asks for the options and then shows
  the progress, with the same view as the main window. Any number can be open at
  once; closing one never stops its download.
- **Runs in the background.** Closing the main window hides it. Starting dlx again
  or the tray icon brings it back. "Quit" ends the app; what was running continues
  at the next start. dlx can start when you log in, and tells you when a download
  finishes or fails while you are elsewhere.
- **The queue is yours.** Sort by "Queue order" and drag what waits, or choose
  "Start next".
- **Hours.** Download only between two times, or keep to a lower speed during them.
- **Expired links.** When a server refuses a link, "Change address…" continues the
  same download from a new one. A new link to a file that is half finished in your
  list is recognised, and the form offers to continue it.
- **A folder for each kind of file**, if you want: videos, music, archives and so on.
- **HLS streams.** A playlist with several qualities lets you choose; each quality
  is a download of its own.
- **Every engine option**, globally and per download: folder, speed limit,
  connections, smallest part size, mode, retries with delay and backoff, HTTP
  headers, diagnostic log. File name, note and metadata can be set per download,
  the number of parallel downloads and the idle timeout globally. Changes apply
  to running downloads.
- Light and dark appearance, in English or Turkish.

Files are never overwritten: a taken name becomes `name (1).ext`.

## Keyboard

| Key | What it does |
| --- | --- |
| Ctrl+N, Ctrl+F | New download, search |
| ↑ ↓, with Shift | Move in the list, extend the selection |
| Ctrl+A, Esc | Select all, nothing |
| Enter | Open the file, or show the download |
| Space | Pause or resume |
| Delete, with Shift | Remove from the list, also delete the files |

Click with Ctrl or Shift to select several. A right click opens the menu for all
selected downloads; on a touch screen, a long press starts selecting.

## `dlx://` links

A release build registers itself for these links at its first start (on Linux with a
file in `~/.local/share/applications`). The browser extension uses them to start the
app. Web pages can open them too, so they never start a download or open a file:

| Link | What it does |
| --- | --- |
| `dlx://open` | Starts dlx or brings it up |
| `dlx://add?url=<encoded address>` | Opens the form for a new download |

`dlx_ui --hidden` starts without showing the window.

## Android

There is only the main window: no separate windows, tray, extension or MCP server.
Instead:

- **Share → dlx** in a browser or any other app opens the form with the link. Only
  the link arrives, no cookies, so a file behind a login may fail.
- Files go to `Download/dlx`. Other folders have to be inside Download or Documents,
  Android doesn't let apps write elsewhere.
- Downloads go on in the background, with a notification that shows the progress and
  can pause them. Android 15 and newer allow about six hours a day of this; then dlx
  pauses and can be resumed by opening it.
- "Open" uses the app for that kind of file. For an `.apk`, and for "Show in folder",
  it opens the Downloads app.

## Agents (MCP)

Turn on **Settings → Agents (MCP)**; it is off by default. "Copy Claude Code
command" and "Copy JSON configuration" give you what the agent needs. The command
looks like this:

```bash
claude mcp add --transport http dlx http://127.0.0.1:46583/mcp \
  --header 'Authorization: Bearer <token>'
```

| Tool | What it does |
| --- | --- |
| `list_downloads` | All downloads, optionally in one state |
| `get_download` | One download with settings, connections and log |
| `add_download` | Add a URL, with any per-download option |
| `wait_for_download` | Wait until it is completed, failed, paused or removed |
| `probe_url` | Name, size and type without downloading |
| `resume_downloads`, `pause_downloads` | Start or continue, pause |
| `restart_downloads` | Discard the progress and start over |
| `remove_downloads` | Take off the list; finished files are kept |
| `configure_download` | Change the options of one download |
| `change_address` | Continue from a new URL of the same file |
| `move_in_queue` | Change what runs next |
| `get_settings`, `update_settings` | Global engine settings |

The server listens on this computer only and refuses requests without the token.
"Replace token" locks out everyone who had the old one. Agents see the names of
HTTP headers but not their values. They can't delete finished files, open files, or
change the settings of the app itself.

## Local connections

| Port | Used by | Who gets in |
| --- | --- | --- |
| 46582 | Browser extension, download windows, a second start of the app | Browser extensions by origin; our own processes by a token that changes at every start |
| 46583 | MCP | Requests with the token from Settings, only while turned on |

Both are bound to `127.0.0.1`. If 46582 is taken, download windows still work but
the extension can't connect; Settings shows this.

## Run and build

Needs Flutter 3.50 or newer.

```bash
flutter pub get
flutter run -d linux                           # or: -d windows, an Android device
flutter run -d linux --dart-define=DLX_DEMO=true   # made-up downloads, no network
flutter build linux --release
flutter build apk --release
```

A release for Android needs a key of your own; without one it is signed with the
debug key. Create it once and keep it safe, updates must be signed with the same key:

```bash
keytool -genkey -v -keystore android/release.jks -keyalg RSA -keysize 2048 \
  -validity 10000 -alias dlx
```

Then write `android/key.properties`. Git ignores both files.

```properties
storeFile=release.jks
storePassword=...
keyAlias=dlx
keyPassword=...
```

## Add a language

Texts are written in English where they are used, as `tr('Pause')`. Copy
`lib/l10n/turkish.dart`, translate the right-hand sides and list the file in
`lib/l10n/l10n.dart`. `flutter test test/l10n_test.dart` names every text that is
missing or no longer used. The extension has its own files, see
[its README](../dlx_extension/README.md).

## Develop

```bash
dart format lib test
flutter analyze
flutter test
```

| Path | Responsibility |
| --- | --- |
| `lib/main.dart` | Starts either the app or, in a second process, a download window |
| `lib/desktop.dart` | Window size and closing, tray |
| `lib/download_window.dart` | The window of one download: form, then progress |
| `lib/models/` | `DownloadInfo` (immutable picture of a download), `DownloadItem` (its listenable), `Settings` |
| `lib/services/download_service.dart` | Owns the engine; the only place that changes downloads |
| `lib/services/downloads_api.dart` | What widgets can do with downloads |
| `lib/services/bridge_server.dart`, `bridge_client.dart` | Connection to download windows and the extension |
| `lib/services/window_launcher.dart`, `single_instance.dart` | Start a window process; bring up the app that already runs |
| `lib/services/mcp_service.dart` | MCP server and tools |
| `lib/services/finish_watcher.dart`, `desktop_notifier.dart` | Notice finished downloads; show them on the desktop |
| `lib/services/system_links.dart`, `link_drop.dart` | `dlx://`, start at login; links dropped on the window (on Linux the other end is `my_application.cc`) |
| `lib/l10n/` | `tr()` and the translations |
| `lib/services/android.dart` | Notifications, shared links and opening files; the other end is `AppHost.kt` and `TransferService.kt` |
| `lib/ui/` | Screens and widgets, colors in `theme.dart`; see [design.md](./design.md) |

A download window is a separate process of the same program. It only displays and
controls, the engine stays in the main process. That is why closing or crashing a
window can't affect a download. Widgets use `DownloadItem` and `DownloadsApi` and
can't tell which process they are in: `DownloadService` implements the API in the
app, `BridgeClient` in a window.
