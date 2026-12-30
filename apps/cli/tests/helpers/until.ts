import type { DownloadInfo } from '../../src/ipc.ts';
import type { TestEnv } from './env.ts';

/** Polls the list until `check` accepts it. */
export async function until(env: TestEnv, check: (list: DownloadInfo[]) => boolean): Promise<DownloadInfo[]> {
  for (let i = 0; i < 100; i += 1) {
    const list = await env.json('list');
    if (check(list)) return list;
  }
  throw new Error(`condition not met: ${await env.dx('list')}`);
}
