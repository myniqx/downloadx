import { VERSION } from '../constants.ts';
import type { Commands, DownloadInfo, LogLine, Targets } from '../ipc.ts';
import { DxError } from '../shared/errors.ts';
import { formatBytes, formatDuration, parseDuration } from '../shared/format.ts';
import {
  DOWNLOAD_SETTINGS,
  formatSetting,
  GLOBAL_SETTINGS,
  resolveSetting,
} from '../shared/settings.ts';
import { findCommand, normalizeSetting, usageLine, type ParsedArgs } from './args.ts';
import { ensureDaemon, findDaemon, request, stopDaemon } from './client.ts';
import { commandHelp, describeSetting, helpJson, mainHelp, settingsTable } from './help.ts';
import { confirm, displayName, printDetails, printDownloads, printJson, summaryLine } from './output.ts';
import { STATES, type CommandSpec } from './spec.ts';
import { runWatch } from './watch.ts';

export interface Context {
  spec: CommandSpec;
  args: ParsedArgs;
  json: boolean;
}

type Handler = (ctx: Context) => Promise<void> | void;

// ---------------------------------------------------------------------------
// Choosing downloads
// ---------------------------------------------------------------------------

function refs({ args }: Context): string[] {
  return [...args.positionals, ...args.values('id')];
}

function oneRef(ctx: Context): string {
  const [ref, extra] = refs(ctx);
  if (ref === undefined || extra !== undefined) {
    throw new DxError('usage', 'Name exactly one download', `${usageLine(ctx.spec)} (quote '#1' or write 1)`);
  }
  return ref;
}

/** Resolves arguments, `--all` and `--state` to a list of downloads. */
async function selectDownloads(ctx: Context): Promise<DownloadInfo[]> {
  const { args, spec } = ctx;
  const named = refs(ctx);
  const all = args.has('all') || (named.length === 1 && named[0] === 'all');
  const state = args.has('completed') ? 'completed' : args.value('state');
  assertState(state);
  if (args.has('all') && named.length > 0) {
    throw new DxError('usage', 'Use either --all or a list of downloads, not both');
  }
  if (named.length === 0 && !all && state === undefined) {
    throw new DxError(
      'usage',
      `${spec.name}: which download?`,
      `${usageLine(spec)} | --all | --state <state> (in a shell, quote '#1' or write 1)`,
    );
  }
  await ensureDaemon();
  const targets: Targets = named.length === 0 || all ? 'all' : named;
  const found = await request('find', { targets });
  return state === undefined ? found : found.filter((d) => d.state === state);
}

function assertState(state: string | undefined): void {
  if (state === undefined || (STATES as readonly string[]).includes(state)) return;
  throw new DxError('invalid_value', `Unknown state '${state}'`, `Valid: ${STATES.join(', ')}`);
}

function ids(downloads: DownloadInfo[]): string[] {
  return downloads.map((d) => d.id);
}

// ---------------------------------------------------------------------------
// Waiting
// ---------------------------------------------------------------------------

function waitTimeout({ args }: Context): number {
  const raw = args.value('timeout');
  return raw === undefined ? 0 : parseDuration(raw, true);
}

/** Checked before anything is started, so a typo has no side effects. */
function assertWaitFlags(ctx: Context): void {
  if (ctx.args.has('timeout') && !ctx.args.has('wait')) {
    throw new DxError('usage', '--timeout needs --wait', 'For a network timeout: downloadx set requestTimeout 30s');
  }
  waitTimeout(ctx);
}

/** Prints the outcome, then fails unless every download completed. */
async function waitAndReport(
  ctx: Context,
  targets: string[],
  decorate: (d: DownloadInfo) => object = (d) => d,
): Promise<void> {
  const { timedOut, downloads } = await request('wait', { targets, timeoutMs: waitTimeout(ctx) });
  if (ctx.json) printJson(downloads.map(decorate));
  else printDownloads(downloads);
  if (timedOut) {
    throw new DxError('timeout', 'Still downloading', "The downloads go on; run 'downloadx wait' again");
  }
  const missing = targets.length - downloads.length;
  const bad = downloads.filter((d) => d.state !== 'completed');
  if (bad.length + missing === 0) return;
  const reasons = bad.map((d) => `#${d.index} ${d.errorMessage ?? d.state}`);
  if (missing > 0) reasons.push(`${missing} removed`);
  throw new DxError(
    'download_failed',
    `Not completed: ${reasons.join('; ')}`,
    bad[0] === undefined ? undefined : `Details: downloadx logs ${bad[0].index} --level warn`,
  );
}

// ---------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------

async function add(ctx: Context): Promise<void> {
  const { args, json } = ctx;
  const urls = [...args.positionals, ...args.values('url')];
  if (urls.length === 0) throw new DxError('usage', 'add: which URL?', usageLine(ctx.spec));
  const id = args.value('id');
  if (urls.length > 1 && (id !== undefined || 'filename' in args.settings)) {
    throw new DxError('usage', '--id and --filename work with one URL only');
  }
  for (const url of urls) {
    if (!URL.canParse(url)) throw new DxError('invalid_value', `'${url}' is not an http(s) URL`);
  }
  const start = !args.has('no-start');
  if (!start && args.has('wait')) throw new DxError('usage', '--wait and --no-start exclude each other');
  assertWaitFlags(ctx);

  await ensureDaemon();
  const results: Commands['add']['res'][] = [];
  for (const url of urls) {
    results.push(
      await request('add', { url, start, settings: args.settings, ...(id === undefined ? {} : { id }) }),
    );
  }
  const created = new Map(results.map((r) => [r.download.id, r.created]));
  const decorate = (d: DownloadInfo): object => ({ created: created.get(d.id) ?? false, ...d });

  if (!json) {
    for (const { created: isNew, download: d } of results) {
      if (isNew) console.log(`Added #${d.index} [${d.id}] ${displayName(d)}`);
      else {
        const next = d.state === 'completed' ? `; to download it again: downloadx restart ${d.index}` : '';
        console.log(`Already in the list${next}\n${summaryLine(d)}`);
      }
    }
  }
  if (args.has('wait')) await waitAndReport(ctx, [...created.keys()], decorate);
  else if (json) printJson(results.map((r) => decorate(r.download)));
}

async function probe({ args, json, spec }: Context): Promise<void> {
  const [url, extra] = [...args.positionals, ...args.values('url')];
  if (url === undefined || extra !== undefined) throw new DxError('usage', 'probe: which URL?', usageLine(spec));
  const headers = Object.fromEntries(
    Object.entries(args.settings).map(([k, v]) => [k.slice('headers.'.length), v]),
  );
  await ensureDaemon();
  const result = await request('probe', { url, headers });
  if (json) return printJson(result);
  const rows = {
    filename: result.filename,
    size: result.totalSize === null ? 'unknown' : `${result.totalSize} (${formatBytes(result.totalSize)})`,
    type: `${result.contentType ?? 'unknown'}${result.isHls ? ' (HLS playlist)' : ''}`,
    resumable: result.acceptsRanges ? 'yes' : 'no',
    ...(result.finalUrl === url ? {} : { redirect: result.finalUrl }),
  };
  for (const [k, v] of Object.entries(rows)) console.log(`${k.padEnd(10)} ${v}`);
}

async function list(ctx: Context): Promise<void> {
  const state = ctx.args.value('state');
  assertState(state);
  await ensureDaemon();
  const all = await request('list', {});
  const shown = state === undefined ? all : all.filter((d) => d.state === state);
  if (ctx.json) printJson(shown);
  else printDownloads(shown);
}

async function status(ctx: Context): Promise<void> {
  const target = oneRef(ctx);
  await ensureDaemon();
  const details = await request('status', { target });
  if (ctx.json) printJson(details);
  else printDetails(details);
}

async function logs(ctx: Context): Promise<void> {
  const target = oneRef(ctx);
  const levels: Array<LogLine['level']> = ['info', 'warn', 'error'];
  const min = levels.indexOf((ctx.args.value('level') ?? 'info') as LogLine['level']);
  if (min === -1) throw new DxError('invalid_value', 'Unknown --level', `Valid: ${levels.join(', ')}`);
  const limit = Number(ctx.args.value('limit') ?? 50);
  if (!Number.isInteger(limit) || limit < 0) throw new DxError('invalid_value', '--limit must be a whole number');
  await ensureDaemon();
  const lines = (await request('logs', { target })).filter((l) => levels.indexOf(l.level) >= min);
  const shown = limit === 0 ? lines : lines.slice(-limit);
  if (ctx.json) return printJson(shown);
  for (const l of shown) {
    console.log(`${new Date(l.timestamp).toISOString()}  ${l.level.padEnd(5)}  ${l.message}`);
  }
}

async function wait(ctx: Context): Promise<void> {
  waitTimeout(ctx);
  await waitAndReport(ctx, ids(await selectDownloads(ctx)));
}

function control(cmd: 'pause' | 'resume' | 'cancel'): Handler {
  return async (ctx) => {
    if (cmd === 'resume') assertWaitFlags(ctx);
    const targets = ids(await selectDownloads(ctx));
    const result = await request(cmd, { targets });
    if (ctx.args.has('wait')) return waitAndReport(ctx, targets);
    if (ctx.json) printJson(result);
    else printDownloads(result, 'No matching downloads.');
  };
}

async function restart(ctx: Context): Promise<void> {
  assertWaitFlags(ctx);
  const downloads = await selectDownloads(ctx);
  if (downloads.length > 0 && !ctx.args.has('force')) {
    const what = downloads.length === 1 ? `'${displayName(downloads[0]!)}'` : `${downloads.length} downloads`;
    const ok = await confirm(`${what} will start again from zero; partial data is deleted.`, ctx.json);
    if (!ok) return console.log('Aborted.');
  }
  const targets = ids(downloads);
  const result = await request('restart', { targets });
  if (ctx.args.has('wait')) return waitAndReport(ctx, targets);
  if (ctx.json) printJson(result);
  else printDownloads(result, 'No matching downloads.');
}

async function clear(ctx: Context): Promise<void> {
  const downloads = await selectDownloads(ctx);
  const unfinished = downloads.filter((d) => d.state !== 'completed').length;
  if (unfinished > 0 && !ctx.args.has('force')) {
    const ok = await confirm(`${unfinished} unfinished download(s) will be removed; partial data is deleted.`, ctx.json);
    if (!ok) return console.log('Aborted.');
  }
  const removed = await request('clear', { targets: ids(downloads) });
  if (ctx.json) printJson(removed);
  else if (removed.length === 0) console.log('No matching downloads.');
  else for (const d of removed) console.log(`Removed ${displayName(d)}`);
}

async function set({ args, json }: Context): Promise<void> {
  const [key, raw] = args.positionals;
  const target = args.value('id');
  const scope = target === undefined ? 'global' : 'download';
  if (key === undefined || raw === undefined) {
    const available = scope === 'global' ? GLOBAL_SETTINGS : DOWNLOAD_SETTINGS;
    const shown = key === undefined ? available : [resolveSetting(key, scope).def];
    if (json) printJson(shown.map(describeSetting));
    else console.log(settingsTable(shown).join('\n'));
    return;
  }
  const { def, subKey } = resolveSetting(key, scope);
  if (args.has('override') && target !== undefined) {
    throw new DxError('usage', '--override is for global settings', 'Leave out --id');
  }
  const changes = Object.entries(normalizeSetting(def, raw, subKey));
  await ensureDaemon();
  let result: Commands['set']['res'] | undefined;
  for (const [k, value] of changes) {
    result = await request('set', {
      key: k,
      value,
      override: args.has('override'),
      ...(target === undefined ? {} : { target }),
    });
  }
  if (result === undefined) return;
  if (json) printJson(result);
  else console.log(`${def.name} = ${formatSetting(def, result.value)}${target === undefined ? '' : ` (download ${target})`}`);
}

async function get({ args, json }: Context): Promise<void> {
  const [key] = args.positionals;
  const target = args.value('id');
  await ensureDaemon();
  const values = await request('get', {
    ...(key === undefined ? {} : { key }),
    ...(target === undefined ? {} : { target }),
  });
  if (json) return printJson(values);
  for (const [name, value] of Object.entries(values)) {
    const { def } = resolveSetting(name, target === undefined ? 'global' : 'download');
    console.log(`${name} = ${formatSetting(def, value)}`);
  }
}

async function info({ json }: Context): Promise<void> {
  const daemon = await findDaemon();
  if (json) return printJson({ running: daemon !== null, cliVersion: VERSION, ...daemon });
  console.log(`version    ${VERSION}`);
  if (daemon === null) return console.log('daemon     not running (any other command starts it)');
  if (daemon.pid === undefined) return console.log(`daemon     ${daemon.version}`);
  console.log(`daemon     ${daemon.version}, pid ${daemon.pid}, up ${formatDuration(daemon.uptimeMs)}`);
  console.log(`downloads  ${daemon.downloads}, ${daemon.active} active`);
  console.log(`config     ${daemon.configFile}\ncache      ${daemon.cacheDir}\nlog        ${daemon.logFile}`);
}

async function stop({ json }: Context): Promise<void> {
  const running = (await findDaemon()) !== null;
  const unfinished = running ? await stopDaemon() : 0;
  if (json) return printJson({ stopped: running, unfinished });
  if (!running) return console.log('The daemon is not running.');
  console.log('Daemon stopped.');
  if (unfinished > 0) {
    console.log(`${unfinished} unfinished download(s) are paused; continue with: downloadx resume --all`);
  }
}

function help({ args, json }: Context): void {
  const [name] = args.positionals;
  if (json) printJson(helpJson());
  else console.log(name === undefined ? mainHelp() : commandHelp(findCommand(name)));
}

export const HANDLERS: Record<string, Handler> = {
  add,
  probe,
  wait,
  list,
  status,
  logs,
  watch: async (ctx) => {
    const named = refs(ctx);
    await ensureDaemon();
    const watched = named.length === 0 ? null : ids(await request('find', { targets: named }));
    await runWatch({ ...ctx, ids: watched });
  },
  pause: control('pause'),
  resume: control('resume'),
  restart,
  cancel: control('cancel'),
  clear,
  set,
  get,
  info,
  stop,
  help,
};
