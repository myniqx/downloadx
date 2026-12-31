import { randomBytes } from 'node:crypto';
import { createServer, type IncomingMessage } from 'node:http';
import type { AddressInfo } from 'node:net';

import { onCleanup } from './env.ts';

export interface TestServer {
  url: (path: string) => string;
  body: Buffer;
  requests: IncomingMessage[];
}

/**
 * Serves `body` with range support.
 *   /slow/*  sends about 160 KB/s per connection
 *   /missing answers 404
 *   /master.m3u8 is a playlist with two qualities
 */
export async function startServer(size = 300_000): Promise<TestServer> {
  const body = randomBytes(size);
  const requests: IncomingMessage[] = [];
  const server = createServer((req, res) => {
    requests.push(req);
    const path = req.url ?? '/';
    if (path.startsWith('/missing')) {
      res.writeHead(404).end();
      return;
    }
    if (path.startsWith('/master.m3u8')) {
      const text = ['#EXTM3U', '#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=640x360', 'low.m3u8',
        '#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720', 'high.m3u8'].join('\n');
      res.writeHead(200, { 'content-type': 'application/vnd.apple.mpegurl', 'content-length': text.length });
      res.end(req.method === 'HEAD' ? undefined : text);
      return;
    }
    const range = /^bytes=(\d+)-(\d*)$/.exec(req.headers.range ?? '');
    const start = range === null ? 0 : Number(range[1]);
    const end = range?.[2] ? Number(range[2]) : size - 1;
    const part = body.subarray(start, end + 1);
    res.writeHead(range === null ? 200 : 206, {
      'accept-ranges': 'bytes',
      'content-length': part.length,
      etag: '"v1"',
      ...(range === null ? {} : { 'content-range': `bytes ${start}-${end}/${size}` }),
    });
    if (req.method === 'HEAD') {
      res.end();
      return;
    }
    if (!path.startsWith('/slow')) {
      res.end(part);
      return;
    }
    let sent = 0;
    const timer = setInterval(() => {
      if (sent >= part.length) {
        clearInterval(timer);
        res.end();
        return;
      }
      res.write(part.subarray(sent, sent + 8192));
      sent += 8192;
    }, 50);
    res.on('close', () => clearInterval(timer));
  });
  await new Promise<void>((resolve) => {
    server.listen(0, '127.0.0.1', resolve);
  });
  onCleanup(() => {
    server.closeAllConnections();
    server.close();
  });
  const { port } = server.address() as AddressInfo;
  return { url: (path) => `http://127.0.0.1:${port}/${path}`, body, requests };
}
