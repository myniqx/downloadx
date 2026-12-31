import { spawn } from 'node:child_process';
import { closeSync, mkdirSync, openSync, readFileSync, realpathSync } from 'node:fs';
import { connect } from 'node:net';

import {
  DAEMON_STARTUP_POLL_MS,
  DAEMON_STARTUP_TIMEOUT_MS,
  DATA_DIR,
  IPC_REQUEST_TIMEOUT_MS,
  LOG_FILE,
  SOCKET_PATH,
  VERSION,
} from '../constants.ts';
import {
  readMessages,
  writeMessage,
  type CommandName,
  type Commands,
  type DaemonInfo,
  type IpcEvent,
  type IpcResponse,
} from '../ipc.ts';
import { DxError } from '../shared/errors.ts';

/** Requests that legitimately take as long as the network does. */
const UNBOUNDED: ReadonlySet<CommandName> = new Set(['wait', 'probe']);
const SLOW: ReadonlySet<CommandName> = new Set(['pause', 'cancel', 'clear', 'restart', 'shutdown']);

function delay(ms: number): Promise<void> {
  return new Promise((r) => setTimeout(r, ms));
}

export function request<K extends CommandName>(
  cmd: K,
  params: Commands[K]['req'],
): Promise<Commands[K]['res']> {
  return new Promise((resolve, reject) => {
    const socket = connect(SOCKET_PATH);
    const limit = SLOW.has(cmd) ? 6 * IPC_REQUEST_TIMEOUT_MS : IPC_REQUEST_TIMEOUT_MS;
    const timer = UNBOUNDED.has(cmd)
      ? undefined
      : setTimeout(() => {
          finish(() => reject(new DxError('error', 'The daemon did not answer', `See ${LOG_FILE}`)));
        }, limit);
    const finish = (settle: () => void): void => {
      clearTimeout(timer);
      settle();
      socket.destroy();
    };
    socket.on('connect', () => writeMessage(socket, { cmd, ...params }));
    socket.on('error', (err) => finish(() => reject(err)));
    socket.on('close', () => {
      finish(() => reject(new DxError('error', 'The daemon closed the connection', `See ${LOG_FILE}`)));
    });
    readMessages(socket, (line) => {
      const msg = JSON.parse(line) as IpcResponse<Commands[K]['res']>;
      finish(() => {
        if (msg.ok) resolve(msg.data);
        else reject(new DxError(msg.code ?? 'error', msg.error, msg.hint));
      });
    });
  });
}

/** Describes the running daemon; null when there is none. */
export async function findDaemon(): Promise<DaemonInfo | null> {
  try {
    return await request('ping', {});
  } catch (err) {
    // Versions before 0.4 don't know `ping`, but they do answer.
    if (err instanceof DxError && err.message.startsWith('Unknown command')) {
      return { version: 'older than 0.4.0' } as DaemonInfo;
    }
    if (err instanceof DxError) throw err;
    return null;
  }
}

/** Starts the process; the result tells whether it has already failed. */
function spawnDaemon(): () => boolean {
  mkdirSync(DATA_DIR, { recursive: true });
  // A compiled binary is its own script. Otherwise argv[1] may be the symlink
  // npm puts on the PATH, which has no extension.
  const isCompiled = /\$bunfs|~BUN/.test(import.meta.url);
  const script = isCompiled ? [] : [realpathSync(process.argv[1] ?? '')];
  const logFd = openSync(LOG_FILE, 'a');
  // Not the caller's directory: that would keep it busy for unmounting.
  let failed = false;
  const child = spawn(process.execPath, [...script, '--daemon'], {
    cwd: DATA_DIR,
    env: { ...process.env, ...(process.env['WORKING_DIR'] ? { WORKING_DIR: DATA_DIR } : {}) },
    detached: true,
    stdio: ['ignore', 'ignore', logFd],
  });
  // Code 0 means that a daemon started by another command won.
  child.once('exit', (code) => (failed = code !== 0));
  child.once('error', () => (failed = true));
  child.unref();
  closeSync(logFd);
  return () => failed;
}

function lastLogLine(): string {
  const line = readFileSync(LOG_FILE, 'utf8').trimEnd().split('\n').at(-1) ?? '';
  return line.replace(/^\[[^\]]*\] (?:Daemon failed to start: )?/, '');
}

/** Ends the daemon and returns once it no longer answers. */
export async function stopDaemon(): Promise<number> {
  // Versions before 0.4 answer with null, before they have ended.
  const result = (await request('shutdown', {})) as Commands['shutdown']['res'] | null;
  const deadline = Date.now() + DAEMON_STARTUP_TIMEOUT_MS;
  while (Date.now() < deadline && (await findDaemon().catch(() => null)) !== null) {
    await delay(DAEMON_STARTUP_POLL_MS);
  }
  return result?.unfinished ?? 0;
}

/** Makes sure a daemon of this version is running, starting one if needed. */
export async function ensureDaemon(): Promise<DaemonInfo> {
  const running = await findDaemon();
  if (running?.version === VERSION) return running;
  if (running !== null) {
    if (running.active !== 0) {
      throw new DxError(
        'daemon_mismatch',
        `The background process has version ${running.version}, this is ${VERSION}`,
        "Run 'downloadx stop', then 'downloadx resume --all' to continue the downloads",
      );
    }
    await stopDaemon();
  }
  const hasFailed = spawnDaemon();
  const deadline = Date.now() + DAEMON_STARTUP_TIMEOUT_MS;
  while (Date.now() < deadline && !hasFailed()) {
    await delay(DAEMON_STARTUP_POLL_MS);
    const info = await findDaemon();
    if (info !== null) return info;
  }
  const reason = hasFailed() ? `: ${lastLogLine()}` : '';
  throw new DxError('error', `The background process did not start${reason}`, `See ${LOG_FILE}`);
}

/** Streams events until the daemon goes away; the result closes the stream. */
export function openWatchStream(onEvent: (event: IpcEvent) => void, onEnd: () => void): () => void {
  const socket = connect(SOCKET_PATH);
  socket.on('connect', () => writeMessage(socket, { cmd: 'watch' }));
  socket.on('error', () => undefined);
  socket.on('close', onEnd);
  readMessages(socket, (line) => {
    const msg = JSON.parse(line) as IpcResponse | IpcEvent;
    if ('event' in msg) onEvent(msg);
  });
  return () => {
    socket.off('close', onEnd);
    socket.destroy();
  };
}
