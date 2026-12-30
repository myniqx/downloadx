# Changelog

## 0.4.0 (unreleased)

Needs `@downloadx/core` 0.4.0. Stop a running 0.3 daemon once with
`downloadx stop`; existing downloads and settings are kept.

- **Easier arguments.** URLs and downloads are positional and can be several
  (`add <url> <url>`, `pause 1 3`); `--url` and `--id` still work. Options also
  accept `--kebab-case` and `--name=value`, headers also `-H "Name: value"`.
  Unknown options are an error with a suggestion instead of being ignored.
- **Made for scripts and AI agents.** Every command takes `--json`; errors are
  JSON on stderr with a code and a hint; failures have distinct exit codes; no
  command waits for an answer without a terminal; `help --json` describes the
  whole command line.
- **New commands:** `wait`, `probe`, `logs`, `info`, `help <command>`. New
  options: `add --wait --timeout --no-start --id`, `--state` for choosing
  downloads, `watch [id]` and `watch --events`.
- **New settings:** `chunkMode`, `maxRetries`, `retryDelay`, `retryBackoff`,
  `requestTimeout`.
- `list` shows waiting downloads as `queued`, reports `index` and `filePath`, and
  says why a download failed. The qualities of an HLS master playlist are linked
  to their playlist.
- Fixed: the daemon did not start when installed with `npm install -g`.
- Fixed: `maxParallel` had no effect.
- Fixed: `restart` lost all settings and the list position.
- Fixed: a relative `targetPath` was resolved in the daemon's directory.
- Fixed: commands started side by side could start two daemons.
- Fixed: finished files could not be moved to another disk without being loaded
  into memory.
- Fixed: `--override` had no effect on `speedLimit` and `targetPath`.
- Fixed: global headers were not applied after a daemon restart.
- `stop` pauses downloads and saves their progress before the daemon ends. The
  daemon also ends by itself after a minute without downloads or clients.
- **Changed output:** `list --json` no longer contains `chunks` and
  `recentIssues` (use `status --json`); the `diagnostic` watch event is now `log`.
