# Design

Rules for the look of dlx. The values live in `lib/ui/theme.dart`; change them
there, not in widgets.

## Principles

- **The state comes first.** Name, progress and state must be readable at a glance,
  everything else is quieter.
- **No control without effect.** Every switch and button does what it says. A
  feature that isn't there has no placeholder.
- **One view for a download.** The main window and download windows use the same
  widgets from `ui/widgets/`.
- **Errors say what happened** in place, in words the user understands.

## Color

Use `context.colors`. All colors exist in a light and a dark version.

| Name | Use |
| --- | --- |
| `background`, `panel`, `raised` | Window, cards on it, things on cards |
| `line` | Borders and dividers; there are no shadows |
| `text`, `muted`, `faint` | Main text, secondary text, inactive |
| `accent`, `onAccent` | Main button, selection, running downloads |
| `good`, `warn`, `bad` | Completed, paused, failed |

`colors.phase(phase)` gives the color of a state and `colors.series(i)` those of
chart bands. A state is never shown by color alone, its name stands next to it.

## Type

Inter, included with the app. `TextSizes`: `title` 18, `heading` 14, `body` 13.5,
`small` 12 and `number` 13 with digits of equal width, for values that change while
you look at them.

## Space and shape

`Gap`: 4, 8, 12, 16, 24. Cards have a radius of 10 (`cornerRadius`), controls 8,
dialogs 14.

## Behavior

- Windows are usable from 420 × 480 pixels. The sidebar and the detail panel give
  way on narrow windows.
- Progress is rounded down; "100%" appears only when a download is complete.
- Speeds are smoothed. Idle downloads cause no repaints.
- Deleting data asks first or says what is kept.
