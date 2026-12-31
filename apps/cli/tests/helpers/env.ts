import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

import { afterEach } from 'vitest';

import type { DownloadInfo } from '../../src/ipc.ts';

export const CLI = new URL('../../dist/cli.js', import.meta.url).pathname;

export interface ExecResult {
  code: number;
  stdout: string;
  stderr: string;
}

export interface TestEnv {
  workingDir: string;
  downloadsDir: string;
  env: NodeJS.ProcessEnv;
  /** Runs a command that must succeed. */
  dx: (...args: string[]) => Promise<string>;
  /** Runs a command and returns whatever happened. */
  run: (args: string[], options?: { cli?: string[]; cwd?: string }) => Promise<ExecResult>;
  /** Runs a command with --json and parses stdout. */
  json: <T = DownloadInfo[]>(...args: string[]) => Promise<T>;
  /** Runs a command with --json that must fail and parses stderr. */
  fail: (...args: string[]) => Promise<{ exit: number; code: string; message: string; hint?: string }>;
  spawn: (...args: string[]) => ChildProcess;
}

const cleanups: Array<() => Promise<unknown> | void> = [];

export function onCleanup(fn: () => Promise<unknown> | void): void {
  cleanups.push(fn);
}

afterEach(async () => {
  while (cleanups.length > 0) await cleanups.pop()!();
});

function exec(cmd: string[], env: NodeJS.ProcessEnv, cwd?: string): Promise<ExecResult> {
  return new Promise((resolve) => {
    execFile(cmd[0]!, cmd.slice(1), { env, cwd, timeout: 20_000 }, (err, stdout, stderr) => {
      const code = err === null ? 0 : typeof err.code === 'number' ? err.code : -1;
      resolve({ code, stdout: stdout.trim(), stderr: stderr.trim() });
    }).stdin?.end();
  });
}

/** An isolated data directory with its own daemon, stopped after the test. */
export async function createTestEnv(extra: NodeJS.ProcessEnv = {}): Promise<TestEnv> {
  // Unix socket paths are limited to about 100 characters.
  const workingDir = join(tmpdir(), `dx-${randomUUID().slice(0, 8)}`);
  await mkdir(workingDir, { recursive: true });
  const env = { ...process.env, WORKING_DIR: workingDir, ...extra };

  const run: TestEnv['run'] = (args, options = {}) =>
    exec([...(options.cli ?? [process.execPath, CLI]), ...args], env, options.cwd);
  const dx: TestEnv['dx'] = async (...args) => {
    const result = await run(args);
    if (result.code !== 0) throw new Error(`dx ${args.join(' ')} -> ${result.code}: ${result.stderr}`);
    return result.stdout;
  };

  onCleanup(async () => {
    await run(['stop']);
    await rm(workingDir, { recursive: true, force: true });
  });
  return {
    workingDir,
    downloadsDir: join(workingDir, 'downloads'),
    env,
    run,
    dx,
    json: async <T>(...args: string[]) => JSON.parse(await dx(...args, '--json')) as T,
    fail: async (...args) => {
      const { code, stderr } = await run([...args, '--json']);
      const { error } = JSON.parse(stderr) as { error: { code: string; message: string; hint?: string } };
      return { exit: code, ...error };
    },
    spawn: (...args) => {
      const child = spawn(process.execPath, [CLI, ...args], { env });
      onCleanup(() => void child.kill('SIGKILL'));
      return child;
    },
  };
}
