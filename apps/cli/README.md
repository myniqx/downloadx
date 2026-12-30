# @downloadx/cli

A command-line download manager built on
[`@downloadx/core`](https://npmjs.com/package/@downloadx/core): parallel chunks,
resume, HLS, speed limits.

Downloads run in a small background process, so they go on after the terminal is
closed. The process starts with the first command and ends by itself when there is
nothing left to do.

> **Platform:** Linux and macOS. Windows is not supported.

```bash
npm install -g @downloadx/cli
```

## Quick start

```bash
downloadx add https://example.com/file.zip          # start in the background
downloadx add <url> --targetPath ~/Downloads --speedLimit 3mb
downloadx list                                      # numbers, progress, files
downloadx watch                                     # live view
downloadx pause 1
downloadx resume 1
```

`downloadx help` lists everything, `downloadx help <command>` shows the options
and examples of one command.

## Commands

| Command             | What it does                                                        |
| ------------------- | ------------------------------------------------------------------- |
| `add <url>...`      | Add downloads and start them. `--wait`, `--no-start`, `--id <name>` |
| `probe <url>`       | Size, name and resume support, without downloading                  |
| `wait <#\|id>...`   | Wait until downloads have ended. `--timeout 10m`                    |
| `list`              | All downloads. `--state error`                                      |
| `status <#\|id>`    | One download in detail                                              |
| `logs <#\|id>`      | What happened to it. `--level warn`, `--limit 20`                   |
| `watch [#\|id]...`  | Live progress. `--simple`, `--json`                                 |
| `pause <#\|id>...`  | Pause                                                               |
| `resume <#\|id>...` | Start or continue, also after an error                              |
| `restart <#\|id>...`| Download again from zero with the same settings                     |
| `cancel <#\|id>...` | Stop and mark as cancelled                                          |
| `clear <#\|id>...`  | Remove from the list. Finished files are never deleted              |
| `set [key] [value]` | Change a setting, with `--id` for one download                      |
| `get [key]`         | Show settings                                                       |
| `info` / `stop`     | State of the background process / end it                            |

`<#|id>` is the number shown by `list`, the id, or the start of the id. Write `1`
or `'#1'`; an unquoted `#1` is a comment in most shells. Instead of naming
downloads, use `--all` or `--state <state>`:

```bash
downloadx resume --state error
downloadx clear --completed
```

States: `idle`, `queued`, `probing`, `downloading`, `paused`, `completed`,
`error`, `cancelled`.

## Settings

Every setting has one name. It is an option of `add`, and a key of `set` and `get`:

```bash
downloadx add <url> --speedLimit 1mb      # when adding
downloadx set speedLimit 1mb --id 2       # one download, also while it runs
downloadx set speedLimit 3mb              # global
downloadx set speedLimit null --id 2      # back to the global value
downloadx get --id 2                      # values in effect
```

| Setting            | Default        | For         | Description                                              |
| ------------------ | -------------- | ----------- | -------------------------------------------------------- |
| **Files**          |                |             |                                                          |
| `targetPath`       | data directory | both        | Directory for finished files                             |
| `filename`         | from server    | download    | Name of the finished file                                |
| **Speed**          |                |             |                                                          |
| `speedLimit`       | `0`            | both        | Bytes per second, `0` = unlimited. The global limit is shared by all downloads |
| `maxParallel`      | `3`            | global      | Downloads running at the same time                       |
| `targetChunkCount` | `4`            | both        | Parallel connections per download                        |
| `minChunkSize`     | `1mb`          | both        | Chunks smaller than this are not split further           |
| `chunkMode`        | `auto`         | both        | `auto` or `single` (one connection)                      |
| **Network**        |                |             |                                                          |
| `headers.<key>`    | none           | both        | HTTP headers; per-download ones are added to the global  |
| `maxRetries`       | `5`            | both        | Failed attempts in a row before giving up                |
| `retryDelay`       | `1s`           | both        | Wait before the first retry                              |
| `retryBackoff`     | `2`            | both        | The wait is multiplied by this after every retry         |
| `requestTimeout`   | `30s`          | global      | Retry a connection that sends no data for this long      |
| **Notes**          |                |             |                                                          |
| `description`      | none           | download    | Free-form note                                           |
| `metadata.<key>`   | none           | download    | Your own key/value data                                  |
| `journal`          | `true`         | both        | NDJSON event file for each download, in the cache directory |

Sizes: `500kb`, `3mb`, `1.5gb`. Times: `500ms`, `30s`, `5m`. `null` restores the
default. A global change does not touch downloads with their own value unless
`--override` is given.

Headers work in both styles:

```bash
downloadx add <url> --headers.Authorization "Bearer x"
downloadx add <url> -H "Authorization: Bearer x"
```

They are stored unencrypted in the data directory.

## Scripts and AI agents

```bash
downloadx add <url> --wait --timeout 90s --json
```

prints an array with one object per download once they have ended:

```json
[
  {
    "created": true,
    "index": 1,
    "id": "5a1c9e0f3b7d2468",
    "state": "completed",
    "filename": "file.zip",
    "filePath": "/home/me/.local/share/downloadx/downloads/file.zip",
    "percent": 100,
    "errorMessage": null
  }
]
```

(shortened; `list --json` returns the same fields)

- Every command takes `--json`. The result goes to stdout. Errors go to stderr as
  `{"error":{"code","message","hint"}}`.
- Without a terminal nothing asks a question: `restart`, and `clear` for unfinished
  downloads, need `--force`.
- `downloadx help --json` describes all commands, options, settings and exit codes.
- `watch --json` prints one event per line and never ends; use `wait` to wait.
- An HLS master playlist completes with a `streams` list. Each entry is a download
  of its own; `resume` the quality you want.

| Exit code | Meaning                                                        |
| --------- | -------------------------------------------------------------- |
| `0`       | Success                                                        |
| `1`       | Other error                                                    |
| `2`       | Wrong arguments, or `--force` is needed                        |
| `3`       | No such download                                               |
| `4`       | Waited for a download that did not complete                    |
| `5`       | `--timeout` passed; the downloads go on                        |
| `6`       | A background process of another version runs: `downloadx stop` |

## Files

Everything is in `~/.local/share/downloadx` (`$XDG_DATA_HOME/downloadx`, or
`$WORKING_DIR` when set): `config.json`, `daemon.log`, `cache/` with partial data,
and `downloads/` as the default target.

## Development

```bash
bun install
bun run --filter @downloadx/core build     # the CLI uses its build output
bun run --filter @downloadx/cli test       # builds the CLI, then runs the tests
bun run --filter @downloadx/cli typecheck
bun run --filter @downloadx/cli lint
```

Commands and options are declared in `src/cli/spec.ts`, settings in
`src/shared/settings.ts`; parser and help are derived from them. The integration
tests run the built CLI with a real daemon against a local HTTP server.

## License

MIT
