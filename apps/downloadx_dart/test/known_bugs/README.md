# Known bugs

These tests describe the **correct** behaviour for bugs that are not fixed yet,
so a red test here is an open TODO item. Run only this list with:

```bash
npx vitest run tests/known-bugs          # apps/downloadx
dart test test/known_bugs                # apps/downloadx_dart
```

- Test IDs (`INT-01`, `HLS-03`, ...) are shared by the TypeScript and Dart
  suites. A bug is done when its ID is green in both.
- Some IDs are red in only one core; the green side is a parity guard.
- Do not skip or loosen a test to get it green. If the intended behaviour
  changes, change it in both suites.

| Prefix | Area |
| ------ | ---- |
| `INT`  | File integrity |
| `SEC`  | Security |
| `HLS`  | HLS playlists and segments |
| `CTL`  | Lifecycle, retries, network control |
| `CFG`  | Configuration and reporting |
| `PAR`  | Parity between the two cores |
