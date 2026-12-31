// The connection to the dlx app on this computer.

import { t } from './i18n.js';

const APP_URL = 'ws://127.0.0.1:46582';
const RETRY_MS = 3000;
// Chrome stops a service worker that is quiet for 30 seconds.
const KEEP_ALIVE_MS = 20000;
const REPLY_MS = 10000;
// Two addresses must fit into the time Chrome holds a download.
const TAKE_OVER_REPLY_MS = 6000;

let socket = null;
let retry = null;
let keepAlive = null;
let onEvent = () => {};
/** @type {Set<{url: string, done: (error: string | null) => void}>} */
const waiting = new Set();

export const isConnected = () => socket?.readyState === WebSocket.OPEN;

/** Connects, and again whenever the connection is lost. */
export function startConnection(listener) {
  onEvent = listener;
  connect();
}

function connect() {
  clearTimeout(retry);
  if (socket && socket.readyState <= WebSocket.OPEN) return;
  const current = (socket = new WebSocket(APP_URL));
  current.onopen = () => {
    keepAlive = setInterval(() => current.send('{"action":"list"}'), KEEP_ALIVE_MS);
    onEvent({ type: 'connected' });
  };
  current.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (message.type === 'added') settle(message.url, null);
    if (message.type === 'error') settle(message.url, message.message);
    onEvent(message);
  };
  current.onclose = () => {
    clearInterval(keepAlive);
    for (const entry of waiting) entry.done(t('appClosed'));
    onEvent({ type: 'disconnected' });
    retry = setTimeout(connect, RETRY_MS);
  };
}

function settle(url, error) {
  for (const entry of waiting) {
    if (entry.url === url) return entry.done(error);
  }
}

/** Waits for a connection attempt; the worker may just have been woken up. */
function connected() {
  connect();
  if (isConnected()) return Promise.resolve(true);
  const current = socket;
  return new Promise((resolve) => {
    current.addEventListener('open', () => resolve(true));
    current.addEventListener('close', () => resolve(false));
  });
}

export async function send(message) {
  if (!(await connected())) return false;
  socket.send(JSON.stringify(message));
  return true;
}

/** Hands a download to the app. Resolves to an error text, or null. */
export const addDownload = (message) => ask({ ...message, action: 'add-url' }, REPLY_MS);

/** The same for a download Chrome has begun; the app checks that it can get it. */
export const takeOverDownload = (message) =>
  ask({ ...message, action: 'take-over' }, TAKE_OVER_REPLY_MS);

async function ask(message, timeout) {
  if (!(await connected())) return t('appNotRunning');
  return new Promise((resolve) => {
    const entry = { url: message.url, done: finish };
    const timer = setTimeout(() => finish(t('noAnswer')), timeout);
    function finish(error) {
      clearTimeout(timer);
      waiting.delete(entry);
      resolve(error);
    }
    waiting.add(entry);
    socket.send(JSON.stringify(message));
  });
}
