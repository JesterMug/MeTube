// Runs the bundled engine.js in Node with a stand-in for the Swift bridge, and checks that each
// API still returns sensible data. Use after bumping youtubei.js: `npm test`.
import { readFile } from 'node:fs/promises';

const bundle = await readFile(new URL('../../Sources/NativeTube/Resources/engine.js', import.meta.url), 'utf8');

async function bridge(msg) {
  if (msg.type !== 'fetch') return true;
  const r = await fetch(msg.url, {
    method: msg.method,
    headers: msg.headers,
    body: msg.body ? Buffer.from(msg.body, 'base64') : undefined,
  });
  const headers = {};
  r.headers.forEach((v, k) => { if (!['content-encoding', 'content-length'].includes(k)) headers[k] = v; });
  return { status: r.status, url: r.url, headers, body: Buffer.from(await r.arrayBuffer()).toString('base64') };
}

const window = { webkit: { messageHandlers: { native: { postMessage: bridge } } } };
globalThis.window = window;
const report = console.log.bind(console);
for (const level of ['log', 'info', 'warn', 'error', 'debug']) console[level] = () => {};  // silence youtubei.js
(0, eval)(bundle);
const engine = window.engine;

let failed = 0;
async function check(name, fn) {
  const started = Date.now();
  try {
    const detail = await fn();
    report(`✓ ${name} (${Date.now() - started} ms) ${detail ?? ''}`);
  } catch (e) {
    failed++;
    report(`✗ ${name}: ${e.message}`);
  }
}
const assert = (cond, msg) => { if (!cond) throw new Error(msg); };

let videoId, channelId;
await check('search', async () => {
  const r = await engine.search({ query: 'blender donut tutorial' });
  assert(r.videos.length > 5, `only ${r.videos.length} results`);
  ({ id: videoId, channelId } = r.videos[0]);
  assert(videoId && channelId && r.videos[0].thumbnail && r.videos[0].title, 'missing fields');
  return `${r.videos.length} videos`;
});
await check('video streams', async () => {
  const v = await engine.video({ id: videoId });
  const avc = v.formats.filter((f) => f.mimeType.includes('avc1') && f.indexRange);
  const aac = v.formats.filter((f) => f.mimeType.includes('mp4a') && f.indexRange);
  assert(avc.length && aac.length, 'no H.264/AAC streams with segment index');
  const probe = await fetch(avc[0].url, { headers: { Range: 'bytes=0-999' } });
  assert(probe.status === 206, `stream probe returned ${probe.status}`);
  return `${avc.length} H.264 + ${aac.length} AAC, probe 206`;
});
await check('watch extras', async () => {
  const x = await engine.watchExtras({ id: videoId });
  assert(x.related.length > 3, `only ${x.related.length} related`);
  assert(x.related.every((r) => r.id && r.title), 'related missing id/title');
  return `${x.related.length} related, ${x.related.filter((r) => r.duration).length} with duration, subs=${x.subscriberCount}`;
});
await check('comments + continuation', async () => {
  const c = await engine.comments({ id: videoId });
  assert(c.comments.length > 3 && c.comments[0].text, 'no comments');
  const more = c.next ? await engine.comments({ id: videoId, token: c.next }) : { comments: [] };
  return `${c.comments.length} + ${more.comments.length} comments`;
});
await check('channel + continuation', async () => {
  const ch = await engine.channel({ id: channelId });
  assert(ch.name && ch.videos.length > 5, 'channel missing name/videos');
  const more = ch.next ? await engine.channelVideos({ token: ch.next }) : { videos: [] };
  return `${ch.name}, ${ch.subscriberCount}, ${ch.videos.length} + ${more.videos.length} videos`;
});

process.exit(failed ? 1 : 0);
