# downloadx

An IDM-style download manager: as a library for TypeScript and Dart, a command
line tool, a desktop app and a browser extension.

This repository holds the download engine in two languages and the programs
built on it. Both engines have the same features and the same resume files.

| Project | Path | Description |
| --- | --- | --- |
| [`@downloadx/core`](./apps/downloadx/README.md) | `apps/downloadx` | The engine for TypeScript: parallel chunks, dynamic splitting, resume across restarts, HLS. I/O is injected, so it runs in any runtime. |
| [`@downloadx/cli`](./apps/cli/README.md) | `apps/cli` | Command line. Downloads go on in the background after the terminal is closed. Made for people, scripts and agents. |
| [`downloadx` (Dart)](./apps/downloadx_dart/README.md) | `apps/downloadx_dart` | The engine for Dart and Flutter, with a built-in `dart:io` backend. |
| [`dlx`](./apps/dlx_ui/README.md) | `apps/dlx_ui` | Desktop app (Linux, Windows; also Android) on the Dart engine, with a window per download and an MCP server for agents. |
| [Browser extension](./apps/dlx_extension/README.md) | `apps/dlx_extension` | Chrome extension that sends links and media to the running dlx app. |

The TypeScript packages are published to npm:

- [`@downloadx/core`](https://npmjs.com/package/@downloadx/core)
- [`@downloadx/cli`](https://npmjs.com/package/@downloadx/cli)

## Development

```bash
bun install
bun run build       # core first, the CLI uses its output
bun run test        # vitest, both packages
bun run typecheck   # tsc, both packages
```

The Dart engine, the app and the extension have their own tools:

```bash
(cd apps/downloadx_dart && dart pub get && dart analyze && dart test)
(cd apps/dlx_ui && flutter pub get && flutter analyze && flutter test)
(cd apps/dlx_extension && npm test)
```

Each package's README documents its own test layout and commands. See
**[proje.md](./proje.md)** for a file-by-file guide to the codebase and the
rules to follow when making changes.

## License

MIT
