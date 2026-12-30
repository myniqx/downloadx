# dlx: the desktop download manager

A Flutter app for Linux and Windows, also buildable for Android, on top of the
[Dart engine](../downloadx_dart). It works together with the
[browser extension](../dlx_extension) and with agents over MCP.

## What it does

- **All downloads in one list**: search, filters, resume all, pause all, clear
  finished. Opening one shows its progress, connections, options and log.
- **A window per download.** Links from the browser and "New download" from the
  tray open their own small window. It first asks for the options and then shows
  the progress, with the same view as the main window. Any number can be open at
  once; closing one never stops its download.
- **Runs in the background.** Closing the main window hides it. Starting dlx again
  or the tray icon brings it back. "Quit" pauses the downloads and ends the app;
  they can be resumed later.
- **HLS streams.** A playlist with several qualities lets you choose; each quality
  is a download of its own.
- **Every engine option**, globally and per download: folder, speed limit,
  connections, smallest part size, mode, retries with delay and backoff, HTTP
  headers, diagnostic log. File name, note and metadata can be set per download,
  the number of parallel downloads and the idle timeout globally. Changes apply
  to running downloads.
- Light and dark appearance.

Files are never overwritten: a taken name becomes `name (1).ext`.

On Android there is only the main window: no separate windows, tray, extension or
MCP server.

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
```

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
| `lib/ui/` | Screens and widgets, colors in `theme.dart`; see [design.md](./design.md) |

A download window is a separate process of the same program. It only displays and
controls, the engine stays in the main process. That is why closing or crashing a
window can't affect a download. Widgets use `DownloadItem` and `DownloadsApi` and
can't tell which process they are in: `DownloadService` implements the API in the
app, `BridgeClient` in a window.
