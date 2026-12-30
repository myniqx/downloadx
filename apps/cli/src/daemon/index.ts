import { appendFile, mkdir, open, stat, unlink, writeFile } from 'node:fs/promises';
import { connect, createServer, type Server, type Socket } from 'node:net';

import {
  CACHE_DIR,
  CONFIG_FILE,
  DATA_DIR,
  IDLE_SHUTDOWN_MS,
  LOG_FILE,
  PID_FILE,
  SOCKET_PATH,
  START_LOCK,
  VERSION,
} from '../constants.ts';
import {
  readMessages,
  writeMessage,
  type CommandName,
  type Commands,
  type IpcRequest,
  type IpcResponse,
} from '../ipc.ts';
import { DxError, errorMessage } from '../shared/errors.ts';
import { loadConfig } from './config.ts';
import { DaemonManager } from './manager.ts';

const LOCK_STALE_MS = 15_000;
const EXIT_GRACE_MS = 5_000;

type Handlers = {
  [K in Exclude<CommandName, 'watch' | 'shutdown'>]: (
    req: Commands[K]['req'],
    signal: AbortSignal,
  ) => Commands[K]['res'] | Promise<Commands[K]['res']>;
};

async function log(msg: string): Promise<void> {
  await appendFile(LOG_FILE, `[${new Date().toISOString()}] ${msg}\n`).catch(() => undefined);
}

function createHandlers(manager: DaemonManager, startedAt: number): Handlers {
  return {
    ping: () => ({
      version: VERSION,
      pid: process.pid,
      uptimeMs: Date.now() - startedAt,
      dataDir: DATA_DIR,
      cacheDir: CACHE_DIR,
      configFile: CONFIG_FILE,
      logFile: LOG_FILE,
      downloads: manager.select('all').length,
      active: manager.activeCount,
    }),
    add: ({ url, settings, id, start }) =>
      manager.add(url, settings, { start, ...(id === undefined ? {} : { id }) }),
    probe: ({ url, headers }) => manager.probe(url, headers),
    list: () => manager.infos(),
    find: ({ targets }) => manager.infos(manager.select(targets)),
    status: ({ target }) => manager.details(target),
    logs: ({ target }) => [...manager.find(target).renderedLogs],
    pause: ({ targets }) => manager.pause(targets),
    resume: ({ targets }) => manager.resume(targets),
    restart: ({ targets }) => manager.restart(targets),
    cancel: ({ targets }) => manager.cancel(targets),
    clear: ({ targets }) => manager.clear(targets),
    wait: ({ targets, timeoutMs }, signal) => manager.wait(targets, timeoutMs, signal),
    set: ({ key, value, target, override }) =>
      manager.set(key, value, { override, ...(target === undefined ? {} : { target }) }),
    get: ({ key, target }) => manager.get(key, target),
  };
}

class Daemon {
  private readonly server: Server;
  private readonly sockets = new Set<Socket>();
  private readonly handlers: Handlers;
  private idleSince = Date.now();
  private stopping: Promise<number> | null = null;

  constructor(private readonly manager: DaemonManager) {
    this.handlers = createHandlers(manager, Date.now());
    this.server = createServer((socket) => this.accept(socket));
  }

  async listen(): Promise<void> {
    await new Promise<void>((resolve, reject) => {
      this.server.once('error', reject);
      this.server.listen(SOCKET_PATH, resolve);
    });
    setInterval(() => this.checkIdle(), Math.min(1000, IDLE_SHUTDOWN_MS));
  }

  private accept(socket: Socket): void {
    const closed = new AbortController();
    this.sockets.add(socket);
    socket.on('error', () => undefined);
    socket.on('close', () => {
      this.sockets.delete(socket);
      closed.abort();
    });
    readMessages(socket, (line) => {
      void this.answer(socket, line, closed.signal).then(
        (response) => writeMessage(socket, response),
        (err: unknown) => {
          writeMessage(socket, {
            ok: false,
            error: errorMessage(err),
            code: err instanceof DxError ? err.code : 'error',
            hint: err instanceof DxError ? err.hint : undefined,
          } satisfies IpcResponse);
        },
      );
    });
  }

  private async answer(socket: Socket, line: string, signal: AbortSignal): Promise<IpcResponse> {
    const req = JSON.parse(line) as IpcRequest;
    if (req.cmd === 'shutdown') {
      const unfinished = await this.stop('stop command');
      // Leave time for the answer to go out.
      setTimeout(() => process.exit(0), 50);
      return { ok: true, data: { unfinished } };
    }
    if (req.cmd === 'watch') {
      const unsubscribe = this.manager.subscribe((event) => writeMessage(socket, event));
      signal.addEventListener('abort', unsubscribe, { once: true });
      return { ok: true, data: null };
    }
    if (!Object.hasOwn(this.handlers, req.cmd)) {
      throw new DxError('usage', `Unknown command: ${req.cmd}`);
    }
    const handler = this.handlers[req.cmd] as (r: IpcRequest, s: AbortSignal) => unknown;
    return { ok: true, data: await handler(req, signal) };
  }

  private checkIdle(): void {
    if (this.sockets.size > 0 || this.manager.activeCount > 0) {
      this.idleSince = Date.now();
    } else if (Date.now() - this.idleSince >= IDLE_SHUTDOWN_MS) {
      void this.stop('idle').finally(() => process.exit(0));
    }
  }

  /** Frees the socket first, so a new daemon can take over while this one ends. */
  stop(reason: string): Promise<number> {
    this.stopping ??= (async () => {
      this.server.close();
      await unlink(PID_FILE).catch(() => undefined);
      const timeout = new Promise<number>((resolve) => {
        setTimeout(() => resolve(-1), EXIT_GRACE_MS).unref();
      });
      const unfinished = await Promise.race([this.manager.shutdown(), timeout]);
      await log(`Stopped (${reason}). Unfinished downloads: ${unfinished}`);
      return unfinished;
    })();
    return this.stopping;
  }
}

function isDaemonAlive(): Promise<boolean> {
  return new Promise((resolve) => {
    const socket = connect(SOCKET_PATH);
    socket.once('connect', () => {
      socket.destroy();
      resolve(true);
    });
    socket.once('error', () => resolve(false));
  });
}

/** Commands started side by side may all spawn a daemon; only one may survive. */
async function withStartLock<T>(fn: () => Promise<T>): Promise<T> {
  for (;;) {
    try {
      await (await open(START_LOCK, 'wx')).close();
      break;
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== 'EEXIST') throw err;
      const age = await stat(START_LOCK).then((s) => Date.now() - s.mtimeMs, () => 0);
      if (age > LOCK_STALE_MS) await unlink(START_LOCK).catch(() => undefined);
      await new Promise((r) => setTimeout(r, 50));
    }
  }
  try {
    return await fn();
  } finally {
    await unlink(START_LOCK).catch(() => undefined);
  }
}

export async function runDaemon(): Promise<void> {
  await mkdir(DATA_DIR, { recursive: true });
  process.on('unhandledRejection', (err) => void log(`Unhandled rejection: ${errorMessage(err)}`));

  const daemon = await withStartLock(async () => {
    if (await isDaemonAlive()) return null;
    await unlink(SOCKET_PATH).catch(() => undefined);
    const created = new Daemon(await DaemonManager.create(await loadConfig()));
    await writeFile(PID_FILE, String(process.pid), 'utf8');
    await created.listen();
    return created;
  });
  if (daemon === null) process.exit(0);

  const onSignal = (signal: string): void => {
    void daemon.stop(signal).finally(() => process.exit(0));
  };
  process.on('SIGTERM', onSignal);
  process.on('SIGINT', onSignal);
  await log(`Daemon ${VERSION} ready. PID=${process.pid} socket=${SOCKET_PATH}`);
}
