import { DOWNLOAD_SETTINGS, SETTINGS, type SettingDef } from '../shared/settings.ts';

/**
 * Every command with its arguments. The parser, `help`, `help <command>` and
 * `help --json` all read this table, so they cannot disagree.
 */

export interface FlagSpec {
  name: string;
  /** Placeholder for the value; a flag without one is a switch. */
  value?: string;
  description: string;
  aliases?: readonly string[];
}

export interface CommandSpec {
  name: string;
  aliases?: readonly string[];
  group: 'Download' | 'Inspect' | 'Control' | 'Settings' | 'Daemon';
  /** Positional arguments as shown in the usage line. */
  args: string;
  maxArgs: number;
  summary: string;
  flags: readonly FlagSpec[];
  /** Settings accepted as flags (`--speedLimit 3mb`, `--headers.X-Key v`). */
  settings?: readonly SettingDef[];
  notes?: readonly string[];
  examples: readonly string[];
  /** What `--json` prints. */
  json: string;
}

export const STATES = [
  'idle',
  'queued',
  'probing',
  'downloading',
  'paused',
  'completed',
  'error',
  'cancelled',
] as const;

const ID: FlagSpec = { name: 'id', value: '#|id', description: 'Same as the positional argument' };
const ALL: FlagSpec = { name: 'all', description: 'Every download in the list' };
const STATE: FlagSpec = {
  name: 'state',
  value: 'state',
  description: `Only downloads in this state: ${STATES.join(', ')}`,
};
const FORCE: FlagSpec = { name: 'force', aliases: ['yes', 'y'], description: 'Do not ask for confirmation' };
const WAIT: FlagSpec = { name: 'wait', description: 'Return when the downloads have ended, not right away' };
const TIMEOUT: FlagSpec = {
  name: 'timeout',
  value: 'time',
  description: 'Stop waiting after this long (30s, 10m); the downloads go on',
};
const TARGET_FLAGS = [ID, ALL, STATE] as const;
const INFO_ARRAY = 'Array of downloads, same fields as list';

const HEADERS = SETTINGS.filter((s) => s.name === 'headers');

export const COMMON_FLAGS: readonly FlagSpec[] = [
  { name: 'json', description: 'Machine-readable output' },
  { name: 'help', aliases: ['h'], description: 'Help for this command' },
];

export const COMMANDS: readonly CommandSpec[] = [
  {
    name: 'add',
    group: 'Download',
    args: '<url>...',
    maxArgs: Infinity,
    summary: 'Add downloads and start them in the background',
    flags: [
      { name: 'url', value: 'url', description: 'Same as the positional argument' },
      { name: 'id', value: 'name', description: 'Your own id for the download (default: hash of the URL)' },
      { name: 'no-start', description: 'Only add it; start later with resume' },
      WAIT,
      TIMEOUT,
    ],
    settings: DOWNLOAD_SETTINGS,
    notes: [
      'Adding a URL that is already in the list resumes it; its settings are not changed.',
      'An existing file is never overwritten: the new one is saved as "name (1).ext".',
    ],
    examples: [
      'downloadx add https://example.com/file.zip',
      'downloadx add https://example.com/file.zip --targetPath ~/Downloads --speedLimit 3mb',
      'downloadx add https://example.com/file.zip --headers.Authorization "Bearer x" --wait --json',
    ],
    json: 'Array of downloads with an extra "created" (false = was already in the list)',
  },
  {
    name: 'probe',
    group: 'Download',
    args: '<url>',
    maxArgs: 1,
    summary: 'Show size, name and resume support of a URL without downloading it',
    flags: [{ name: 'url', value: 'url', description: 'Same as the positional argument' }],
    settings: HEADERS,
    examples: ['downloadx probe https://example.com/file.zip --json'],
    json: 'Object: url, finalUrl, totalSize, acceptsRanges, filename, contentType, isHls, etag, lastModified',
  },
  {
    name: 'wait',
    group: 'Download',
    args: '<#|id>...',
    maxArgs: Infinity,
    summary: 'Wait until downloads have ended',
    flags: [...TARGET_FLAGS, TIMEOUT],
    notes: ['Exit code 0 = all completed, 4 = one failed or was paused, 5 = timeout.'],
    examples: ['downloadx wait 1 2', 'downloadx wait --all --timeout 10m --json'],
    json: INFO_ARRAY,
  },
  {
    name: 'list',
    aliases: ['ls'],
    group: 'Inspect',
    args: '',
    maxArgs: 0,
    summary: 'List all downloads',
    flags: [STATE],
    examples: ['downloadx list', 'downloadx list --state error --json'],
    json: 'Array: index, id, state, filename, filePath, percent, downloadedBytes, totalBytes, totalSpeedBps, etaMs, errorMessage, ...',
  },
  {
    name: 'status',
    group: 'Inspect',
    args: '<#|id>',
    maxArgs: 1,
    summary: 'Show one download in detail, with its chunks and recent problems',
    flags: [ID],
    examples: ['downloadx status 1', 'downloadx status 1 --json'],
    json: 'Object: the fields of list plus chunks and recentIssues',
  },
  {
    name: 'logs',
    aliases: ['log'],
    group: 'Inspect',
    args: '<#|id>',
    maxArgs: 1,
    summary: 'Show what happened to a download (retries, errors, setting changes)',
    flags: [
      ID,
      { name: 'level', value: 'level', description: 'Lowest level to show: info, warn, error (default info)' },
      { name: 'limit', value: 'n', description: 'Newest n lines, 0 = all (default 50)' },
    ],
    examples: ['downloadx logs 1', 'downloadx logs 1 --level warn'],
    json: 'Array: timestamp, level, message',
  },
  {
    name: 'watch',
    group: 'Inspect',
    args: '[#|id]...',
    maxArgs: Infinity,
    summary: 'Live progress until Ctrl+C',
    flags: [
      ID,
      { name: 'simple', description: 'Plain lines instead of the full-screen view (default without a terminal)' },
      { name: 'events', value: 'names', description: 'With --json: only these events, comma-separated' },
    ],
    notes: ['Never ends by itself. Scripts should use wait.'],
    examples: ['downloadx watch', 'downloadx watch --json --events stateChange,completed,error'],
    json: 'One event per line, each with "event" and "downloadId"',
  },
  {
    name: 'pause',
    group: 'Control',
    args: '<#|id>...',
    maxArgs: Infinity,
    summary: 'Pause downloads; resume continues from the same byte',
    flags: TARGET_FLAGS,
    examples: ['downloadx pause 1', 'downloadx pause --all'],
    json: INFO_ARRAY,
  },
  {
    name: 'resume',
    aliases: ['start'],
    group: 'Control',
    args: '<#|id>...',
    maxArgs: Infinity,
    summary: 'Start or continue downloads, also failed and cancelled ones',
    flags: [...TARGET_FLAGS, WAIT, TIMEOUT],
    examples: ['downloadx resume 1 3', 'downloadx resume --state error --wait'],
    json: INFO_ARRAY,
  },
  {
    name: 'restart',
    group: 'Control',
    args: '<#|id>...',
    maxArgs: Infinity,
    summary: 'Download again from zero, with the same settings',
    flags: [...TARGET_FLAGS, FORCE, WAIT, TIMEOUT],
    examples: ['downloadx restart 1 --force'],
    json: INFO_ARRAY,
  },
  {
    name: 'cancel',
    group: 'Control',
    args: '<#|id>...',
    maxArgs: Infinity,
    summary: 'Stop running downloads and mark them cancelled; they stay in the list',
    flags: TARGET_FLAGS,
    examples: ['downloadx cancel 1'],
    json: INFO_ARRAY,
  },
  {
    name: 'clear',
    aliases: ['remove', 'rm'],
    group: 'Control',
    args: '<#|id>...',
    maxArgs: Infinity,
    summary: 'Remove downloads from the list and delete their partial data',
    flags: [
      ...TARGET_FLAGS,
      { name: 'completed', description: 'Same as --state completed' },
      FORCE,
    ],
    notes: ['Finished files are never deleted.'],
    examples: ['downloadx clear 1', 'downloadx clear --completed', 'downloadx clear --all --force'],
    json: 'Array of the removed downloads',
  },
  {
    name: 'set',
    group: 'Settings',
    args: '[key] [value]',
    maxArgs: 2,
    summary: 'Change a setting; without arguments, list all settings',
    flags: [
      { name: 'id', value: '#|id', description: 'Change it for this download only' },
      { name: 'override', description: 'Also replace the values of downloads that have their own' },
    ],
    notes: [
      'Takes effect at once, also for running downloads, and is kept after a restart.',
      'null goes back to the default, or with --id to the global value.',
    ],
    examples: [
      'downloadx set speedLimit 3mb',
      'downloadx set headers.Authorization "Bearer x"',
      'downloadx set filename video.mp4 --id 2',
      'downloadx set speedLimit null --id 2',
    ],
    json: 'Object: key, value (without a value: the settings with type and description)',
  },
  {
    name: 'get',
    group: 'Settings',
    args: '[key]',
    maxArgs: 1,
    summary: 'Show one or all settings',
    flags: [{ name: 'id', value: '#|id', description: 'Values in effect for this download' }],
    examples: ['downloadx get', 'downloadx get speedLimit --id 2 --json'],
    json: 'Object: setting name to value (sizes in bytes, times in ms)',
  },
  {
    name: 'info',
    group: 'Daemon',
    args: '',
    maxArgs: 0,
    summary: 'Show version, folders and state of the background process',
    flags: [],
    examples: ['downloadx info'],
    json: 'Object: running, version, pid, dataDir, cacheDir, configFile, logFile, ...',
  },
  {
    name: 'stop',
    group: 'Daemon',
    args: '',
    maxArgs: 0,
    summary: 'Pause everything and end the background process',
    flags: [],
    notes: ['Any other command starts it again. Downloads stay paused until resume.'],
    examples: ['downloadx stop'],
    json: 'Object: stopped, unfinished',
  },
  {
    name: 'help',
    group: 'Daemon',
    args: '[command]',
    maxArgs: 1,
    summary: 'Show help',
    flags: [],
    examples: ['downloadx help add', 'downloadx help --json'],
    json: 'Object: all commands, flags, settings and exit codes',
  },
];
