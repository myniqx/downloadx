import { VERSION } from '../constants.ts';
import { EVENT_NAMES } from '../ipc.ts';
import { EXIT_CODES } from '../shared/errors.ts';
import { SETTINGS, type SettingDef } from '../shared/settings.ts';
import { COMMANDS, COMMON_FLAGS, type CommandSpec, type FlagSpec } from './spec.ts';

const EXIT_CODE_HELP: ReadonlyArray<readonly [number, string]> = [
  [0, 'success'],
  [EXIT_CODES.error, 'other error'],
  [EXIT_CODES.usage, 'wrong arguments, or --force is needed'],
  [EXIT_CODES.not_found, 'no such download'],
  [EXIT_CODES.download_failed, 'waited for a download that did not complete'],
  [EXIT_CODES.timeout, '--timeout passed'],
  [EXIT_CODES.daemon_mismatch, 'another version runs in the background'],
];

type Row = readonly [string, string];

function table(rows: readonly Row[], indent = 2): string[] {
  const width = Math.max(...rows.map(([left]) => left.length)) + 2;
  return rows.map(([left, right]) => `${' '.repeat(indent)}${left.padEnd(width)}${right}`);
}

function groups<T extends { group: string }>(items: readonly T[]): Map<string, T[]> {
  const result = new Map<string, T[]>();
  for (const item of items) result.set(item.group, [...(result.get(item.group) ?? []), item]);
  return result;
}

const typeHint: Record<SettingDef['type'], string> = {
  size: 'size',
  duration: 'time',
  integer: 'n',
  number: 'n',
  boolean: 'true|false',
  enum: 'name',
  path: 'dir',
  text: 'text',
  map: 'text',
};

function settingUsage(s: SettingDef): string {
  const key = s.type === 'map' ? '.<key>' : '';
  return `--${s.name}${key} <${s.values?.join('|') ?? typeHint[s.type]}>`;
}

function flagRow(f: FlagSpec): Row {
  const names = [`--${f.name}`, ...(f.aliases ?? []).map((a) => (a.length === 1 ? `-${a}` : `--${a}`))];
  return [`${names.join(', ')}${f.value === undefined ? '' : ` <${f.value}>`}`, f.description];
}

export function mainHelp(): string {
  const lines = [
    `downloadx ${VERSION} - downloads files in the background, in parallel chunks, with resume`,
    '',
    'Usage: downloadx <command> [arguments] [--options]',
  ];
  for (const [group, commands] of groups(COMMANDS)) {
    lines.push('', `${group}:`);
    lines.push(...table(commands.map((c) => [`${c.name} ${c.args}`.trim(), c.summary])));
  }
  lines.push('', 'Settings (options of add, keys of set and get; * = global, not for add):');
  for (const [group, settings] of groups(SETTINGS)) {
    lines.push(`  ${`${group}:`.padEnd(10)}${settings.map((s) => s.name + (s.scope === 'global' ? '*' : '')).join(', ')}`);
  }
  lines.push(
    '',
    '<#|id> is the number shown by list, the id, or the start of the id.',
    'Sizes: 500kb, 3mb, 1.5gb. Times: 500ms, 30s, 5m.',
    '',
    'Scripts and AI agents:',
    '  1. downloadx add <url> --wait --json     downloads and reports the result',
    '  2. read "state" and "filePath" from stdout; errors are JSON on stderr',
    '  - Large file: add --timeout 90s; exit code 5 means it goes on, so run wait again.',
    '  - Every command takes --json. Nothing asks questions without a terminal;',
    '    clear and restart need --force there.',
    '  - downloadx help --json describes all commands and settings.',
    '',
    'Exit codes:',
    ...table(EXIT_CODE_HELP.map(([code, text]) => [String(code), text])),
    '',
    "Run 'downloadx help <command>' for options and examples.",
  );
  return lines.join('\n');
}

export function commandHelp(spec: CommandSpec): string {
  const lines = [
    spec.summary,
    '',
    `Usage: downloadx ${`${spec.name} ${spec.args}`.trim()} [--options]`,
  ];
  if (spec.aliases !== undefined) lines.push(`Also: ${spec.aliases.join(', ')}`);
  lines.push('', 'Options:', ...table([...spec.flags, ...COMMON_FLAGS].map(flagRow)));
  if (spec.settings !== undefined) {
    for (const [group, settings] of groups(spec.settings)) {
      lines.push('', `${group}:`, ...table(settings.map((s) => [settingUsage(s), s.description])));
    }
  }
  if (spec.name === 'set' || spec.name === 'get') lines.push('', ...settingsTable(SETTINGS));
  if (spec.name === 'watch') lines.push('', `Events: ${EVENT_NAMES.join(', ')}`);
  if (spec.notes !== undefined) lines.push('', ...spec.notes);
  lines.push('', 'Examples:', ...spec.examples.map((e) => `  ${e}`), '', `--json prints: ${spec.json}`);
  return lines.join('\n');
}

export function settingsTable(settings: readonly SettingDef[]): string[] {
  const scopes = { global: 'global only', download: 'needs --id', both: '' };
  return [...groups(settings)].flatMap(([group, items], i) => [
    ...(i === 0 ? [] : ['']),
    `${group}:`,
    ...table(
      items.map((s) => {
        const scope = scopes[s.scope] === '' ? '' : ` [${scopes[s.scope]}]`;
        return [`${s.name}${s.type === 'map' ? '.<key>' : ''}`, `${s.description}${scope}. Example: ${s.example}`];
      }),
    ),
  ]);
}

export function describeSetting({ name, group, type, scope, description, example, values }: SettingDef): object {
  return { name, group, type, scope, description, example, ...(values === undefined ? {} : { values }) };
}

export function helpJson(): object {
  return {
    version: VERSION,
    usage: 'downloadx <command> [arguments] [--options]',
    commonFlags: COMMON_FLAGS,
    commands: COMMANDS.map(({ settings, maxArgs: _m, ...c }) => ({
      ...c,
      ...(settings === undefined ? {} : { settingFlags: settings.map((s) => s.name) }),
    })),
    settings: SETTINGS.map(describeSetting),
    events: EVENT_NAMES,
    exitCodes: Object.fromEntries(EXIT_CODE_HELP),
    errorOutput: 'With --json, errors are printed to stderr as {"error":{"code","message","hint"}}',
  };
}
