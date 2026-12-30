import { describe, expect, it } from 'vitest';

import { makeBytes } from '../helpers/fixtures.js';
import { URL_A, interceptFetch, setup } from './helpers.js';

// Known bugs — see README.md in this directory. IDs match the Dart suite.
describe('known bugs — security', () => {
  it('SEC-01 Content-Disposition cannot escape the target directory', async () => {
    const h = setup();
    h.fetch.route(URL_A, {
      body: makeBytes(10),
      contentDisposition: 'attachment; filename="../../etc/evil"',
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    expect(d.filename).not.toMatch(/[/\\]/);
  });

  it('SEC-02 an encoded URL segment cannot escape the target directory', async () => {
    const h = setup();
    const url = 'https://x.test/..%2f..%5cevil';
    h.fetch.route(url, { body: makeBytes(10) });
    const d = await h.manager.addUrl(url);
    await d.start();
    expect(d.state).toBe('completed');
    expect(d.filename).not.toMatch(/[/\\]/);
  });

  it('SEC-03 credentials are not forwarded to a redirected foreign host', async () => {
    const h = setup();
    const cdn = 'https://cdn.other/f';
    h.fetch.route(URL_A, { body: makeBytes(200) });
    h.fetch.route(cdn, { body: makeBytes(200) });
    interceptFetch(h, async (_url, _init, proceed) => ({ ...(await proceed()), url: cdn }));
    const d = await h.manager.addUrl(URL_A, {
      headers: { Authorization: 'secret', Cookie: 'sid=1', 'X-Plain': 'ok' },
    });
    await d.start();
    expect(d.state).toBe('completed');
    const leaked = h.fetch.calls
      .filter((c) => c.url === cdn)
      .flatMap((c) => Object.keys(c.init?.headers ?? {}))
      .filter((k) => ['authorization', 'cookie'].includes(k.toLowerCase()));
    expect(leaked).toEqual([]);
  });

  it('SEC-04 header secrets never reach the persistent log', async () => {
    const h = setup();
    const d = await h.manager.addUrl(URL_A, { headers: { Cookie: 'top-secret' } });
    d.setHeaders({ Authorization: 'top-secret' });
    expect(JSON.stringify([d.logs, d.renderedLogs])).not.toContain('top-secret');
  });
});
