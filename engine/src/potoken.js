// Runs inside a hidden web view (Mac, iPhone, iPad): YouTube's BotGuard check, which proves the session
// comes from a real browser, then mints a proof-of-origin (PO) token for the session's visitor ID.
// The app passes the token to the engine; YouTube then serves the TV player's streams in full.
// Network requests go through the app (window.webkit.messageHandlers.kotubeFetch), not the page.
import { BotGuardClient } from 'bgutils-js/botguard';
import { WebPoMinter } from 'bgutils-js/webpo';
import { buildURL, GOOG_API_KEY } from 'bgutils-js/utils';

const REQUEST_KEY = 'O43z0dpjhgX20SCx4KAo';

const pageFetch = async (url, init = {}) => {
  if (typeof window.fetch !== 'function' || !window.location?.origin?.includes('youtube')) return hostFetch(url, init);
  try {
    const r = await window.fetch(url, { method: init.method || 'GET', headers: init.headers || {}, body: init.body ?? undefined });
    return { status: r.status, text: await r.text() };
  } catch {
    return hostFetch(url, init);
  }
};

const hostFetch = (url, init = {}) => window.webkit.messageHandlers.kotubeFetch.postMessage({
  url, method: init.method || 'GET', headers: init.headers || {}, body: init.body ?? null,
});

// Google sometimes answers the integrity-token request empty; a second try a moment later works.
window.__kotubeMint = async (challenge) => {
  try {
    return await mintOnce(challenge);
  } catch (e) {
    await new Promise((resolve) => setTimeout(resolve, 1500));
    return await mintOnce(challenge);
  }
};

const mintOnce = async ({ visitorData, program, globalName, interpreterUrl }) => {
  const script = await hostFetch(interpreterUrl.startsWith('//') ? `https:${interpreterUrl}` : interpreterUrl);
  if (script.status !== 200) throw new Error(`BotGuard script: HTTP ${script.status}`);
  new Function(script.text)();
  const client = await BotGuardClient.create({ program, globalName, globalObject: window });
  const webPoSignalOutput = [];
  const snapshot = await client.snapshot({ webPoSignalOutput });
  // Asked from the page itself (youtube.com origin, the browser's own identity), as YouTube's site does;
  // through the app if the page can't (the Node test harness).
  const it = await pageFetch(buildURL('GenerateIT', true), {
    method: 'POST',
    headers: { 'content-type': 'application/json+protobuf', 'x-goog-api-key': GOOG_API_KEY, 'x-user-agent': 'grpc-web-javascript/0.1' },
    body: JSON.stringify([REQUEST_KEY, snapshot]),
  });
  if (it.status !== 200) throw new Error(`Integrity token: HTTP ${it.status}`);
  const [integrityToken] = JSON.parse(it.text);
  if (!integrityToken) throw new Error(`No integrity token: ${it.text.slice(0, 200)}`);
  const minter = await WebPoMinter.create({ integrityToken }, webPoSignalOutput);
  return await minter.mintAsWebsafeString(visitorData);
};
