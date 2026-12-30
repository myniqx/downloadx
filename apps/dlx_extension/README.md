# Browser extension for dlx

Sends downloads from Chrome and other Chromium browsers to the
[dlx app](../dlx_ui) on the same computer. The app must be running; it may be
hidden.

- **Popup**: lists the files and media the current tab has loaded or links to.
  "Download" starts right away, "Options…" opens a dlx window with all options
  first. The progress is shown in the list.
- **Right click** on a link, image, video or audio: "Download with dlx" opens its
  own window. Several can be open at once.
- **Logins work**: the cookies, login header, referrer and user agent the browser
  would send are passed on to the app for that download.

Which file types are listed, and whether pages are watched at all, is set in the app
under **Settings → Browser extension**.

## Install

1. Open `chrome://extensions` and turn on "Developer mode".
2. "Load unpacked" and choose this folder (`apps/dlx_extension`).

There is no build step.

## Develop

```bash
npm test    # Node 22 or newer, no dependencies
```

| File | Responsibility |
| --- | --- |
| `src/background.js` | Service worker: context menu, requests of the popup, badge |
| `src/connection.js` | WebSocket to the app at `127.0.0.1:46582`, reconnects by itself |
| `src/captured.js` | Watches requests and remembers downloads per tab for the session |
| `src/media.js` | File names, types and sizes; no browser API, covered by tests |
| `src/popup.*` | The popup. Text from pages is only ever set as text |

The app accepts this connection by the extension's origin, which web pages can't
fake.
