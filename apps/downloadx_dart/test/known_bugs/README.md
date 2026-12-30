# Known bugs

Regression tests for bugs found while reviewing both cores. All of them are
fixed, so everything here should be green. To track a new bug, add a test that
describes the **correct** behaviour; it stays red until the bug is fixed. Run
only this list with:

```bash
npx vitest run tests/known-bugs          # apps/downloadx
dart test test/known_bugs                # apps/downloadx_dart
```

- Test IDs (`INT-01`, `HLS-03`, ...) are shared by the TypeScript and Dart
  suites. A bug is done when its ID is green in both.
- Some bugs existed in only one core; the other side is a parity guard.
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
