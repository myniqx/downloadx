# Browser extension for dlx

Sends downloads from Chrome and other Chromium browsers to the
[dlx app](../dlx_ui) on the same computer. The app must be running; it may be
hidden. If it isn't, the popup offers to start it.

- **Normal clicks**: when the browser starts to download a file of a type dlx
  handles, a dlx window opens instead. dlx first checks that it gets the same
  file. If it doesn't, or isn't running, the browser simply carries on. This is so
  for forms, links that work once and pages that need the browser. Private windows
  are left alone, and so are files below the size set in the app. The popup can
  turn this off for the current site, or pause it everywhere for an hour or until
  you turn it on again.
- **Popup**: lists the files and media the current tab has loaded or links to.
  "Download" starts right away, "Options…" opens a dlx window with all options
  first. The list shows the progress, with buttons to pause, resume and try again,
  and to open a finished file or show its folder. Long lists can be searched,
  filtered by type and downloaded in selections.
  Unfinished downloads from elsewhere are listed below.
- **Right click** on a link, image, video or audio: "Download with dlx" opens its
  own window. Several can be open at once.
- **Logins work**: the cookies, login header, referrer and user agent the browser
  would send are passed on to the app for that download.

Which file types count, whether pages are watched, and whether and from which size
downloads are taken over is set in the app under **Settings → Browser extension**.
The language follows the app too, or the browser if none is chosen there.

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
| `src/takeover.js` | Offers downloads that Chrome begins to the app |
| `src/captured.js` | Watches requests and remembers downloads per tab for the session |
| `src/media.js` | File names, types, sizes and what may be taken over; no browser API, covered by tests |
| `src/rules.js` | Which sites are left to the browser, pausing, the smallest size |
| `src/list.js` | Types and search for the popup's list; no browser API |
| `src/i18n.js`, `src/languages/` | Texts, one file per language |
| `src/popup.*` | The popup. Text from pages is only ever set as text |

To add a language, copy `src/languages/en.js`, translate it and add it to
`LANGUAGES` in `src/i18n.js`. The tests check that nothing is missing.

The app accepts this connection by the extension's origin, which web pages can't
fake.
