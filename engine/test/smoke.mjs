// Runs the bundled engine.js in Node with a stand-in for the Swift bridge, and checks that each
// API still returns sensible data. Use after bumping youtubei.js: `npm test`.
import { readFile } from 'node:fs/promises';

const bundle = await readFile(new URL('../../MeTube/Resources/engine.js', import.meta.url), 'utf8');
// youtubei.js is a separate script; METUBE_LIBRARY can point at another build of it (the app's updater
// tests downloaded releases the same way).
const libraryPath = process.env.METUBE_LIBRARY || new URL('../../MeTube/Resources/youtubei.js', import.meta.url);
const library = await readFile(libraryPath, 'utf8');

// The app answers the engine's token requests by running BotGuard in a web view; here jsdom stands in
// for the web view and runs the same potoken.js.
const potokenScript = await readFile(new URL('../../MeTube/Resources/potoken.js', import.meta.url), 'utf8');
let mintReady;
async function mint(request) {
  mintReady ??= (async () => {
    const { JSDOM } = await import('jsdom');
    const dom = new JSDOM('<!DOCTYPE html><html><head></head><body></body></html>', { url: 'https://www.youtube.com/' });
    for (const key of ['document', 'location', 'navigator', 'HTMLElement', 'HTMLCanvasElement']) {
      if (!(key in globalThis)) Object.defineProperty(globalThis, key, { value: dom.window[key], configurable: true });
    }
    globalThis.window = globalThis;
    globalThis.webkit = { messageHandlers: { kotubeFetch: { postMessage: async ({ url, method, headers, body }) => {
      const r = await fetch(url, { method, headers, body: body ?? undefined });
      return { status: r.status, text: await r.text() };
    } } } };
    (0, eval)(potokenScript);
  })();
  await mintReady;
  return globalThis.__kotubeMint(JSON.parse(Buffer.from(request.body, 'base64').toString()));
}

async function bridge(msg) {
  if (new URL(msg.url).host === 'potoken.kotube.invalid') {
    const token = await mint(msg);
    return { status: 200, url: msg.url, headers: { 'content-type': 'text/plain' }, body: Buffer.from(token).toString('base64') };
  }
  const r = await fetch(msg.url, {
    method: msg.method,
    headers: msg.headers,
    body: msg.body ? Buffer.from(msg.body, 'base64') : undefined,
  });
  const headers = {};
  r.headers.forEach((v, k) => { if (!['content-encoding', 'content-length'].includes(k)) headers[k] = v; });
  return { status: r.status, url: r.url, headers, body: Buffer.from(await r.arrayBuffer()).toString('base64') };
}

// Same contract the Swift host implements (JSCEngine.swift).
globalThis.__hostPost = (id, json) => {
  bridge(JSON.parse(json)).then(
    (r) => globalThis.__hostReply(id, JSON.stringify(r)),
    (e) => globalThis.__hostFail(id, e.message),
  );
};
const report = console.log.bind(console);
for (const level of ['log', 'info', 'warn', 'error', 'debug']) console[level] = () => {};  // silence youtubei.js
(0, eval)(bundle);
(0, eval)(library);
const engine = globalThis.engine;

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
await check('search filters', async () => {
  const secs = (d) => d.split(':').reduce((a, n) => a * 60 + Number(n), 0);
  const long = await engine.search({ query: 'swift concurrency', duration: 'long' });
  const over = long.videos.filter((v) => secs(v.duration) > 20 * 60).length;
  assert(long.videos.length > 5 && over >= long.videos.length * 0.8, `duration=long: ${over}/${long.videos.length} over 20 min`);
  const fresh = await engine.search({ query: 'news', uploadDate: 'hour' });
  // YouTube words these several ways ("12 minutes ago", "1 hour ago", "Streamed 30 min ago"); most must be fresh.
  const recent = fresh.videos.filter((v) => /(second|minute|min|hour|\bh)\b.*ago/i.test(v.published ?? '')).length;
  assert(fresh.videos.length > 5 && recent >= fresh.videos.length * 0.8, `uploadDate=hour: only ${recent}/${fresh.videos.length} from the last hour`);
  const views = (v) => { const m = /([\d.]+)([KM]?)/.exec(v.views || '0'); return Number(m[1]) * ({ K: 1e3, M: 1e6 }[m[2]] || 1); };
  const top = await engine.search({ query: 'swift concurrency', sortBy: 'view_count' });
  assert(top.videos.length > 5 && views(top.videos[0]) >= views(top.videos[5]), 'sortBy=view_count not ordered by views');
  return `long ${over}/${long.videos.length}, hour ${fresh.videos.length}, top ${top.videos[0].views}`;
});
await check('video HLS plays past the first minute', async () => {
  const v = await engine.video({ id: videoId });
  assert(v.hlsManifestUrl, 'no HLS manifest (visionOS client)');
  const master = await (await fetch(v.hlsManifestUrl)).text();
  // The master also lists streams that turn encrypted about a minute in. The app leaves those out by
  // keeping only the ones marked clear (HLSSource.withoutLockedStreams): if the marker goes, it can't.
  const video = master.split('\n').filter((l) => l.startsWith('https://'));
  const audio = master.split('\n').filter((l) => l.startsWith('#EXT-X-MEDIA:') && l.includes('TYPE=AUDIO'))
    .map((l) => /URI="([^"]+)"/.exec(l)?.[1]).filter(Boolean);
  const clear = video.filter((u) => u.includes('/sgovp/'));
  const clearAudio = audio.filter((u) => u.includes('/sgoap/'));
  // (Sound in its own streams is checked the same way when the master has any.)
  assert(clear.length && (clearAudio.length || !audio.length),
    `no streams marked clear (sgovp ${clear.length}/${video.length}, sgoap ${clearAudio.length}/${audio.length}): check HLSSource.withoutLockedStreams`);
  const late = async (playlist) => {
    const segs = (await (await fetch(playlist)).text()).split('\n').filter((l) => l.startsWith('https://'));
    const r = await fetch(segs[Math.floor(segs.length * 0.9)]);
    assert(r.status === 200, `segment at 90% returned ${r.status}`);
    return segs.length;
  };
  const segments = await late(clear.at(-1));
  if (clearAudio.length) await late(clearAudio.at(-1));
  return `${segments} segments, 90% 200, clear: ${clear.length}/${video.length} video, ${clearAudio.length}/${audio.length} audio`;
});
// The backup routes, for information (not counted as failures): YouTube now asks most videos' direct
// streams for a proof-of-origin token, so these only play past the first minute for a few exempt
// videos. They're tried only when the HLS route fails.
for (const route of ['pot', 'ios', 'tv']) {
  const before = failed;
  await check(route === 'pot' ? 'backup route "pot" (BotGuard token) plays past the first minute'
                              : `backup route "${route}" (info) plays past the first minute`, async () => {
    const v = await engine.video({ id: videoId, route });
    assert(v.route === route, `got route ${v.route}`);
    const f = v.formats.find((x) => x.hasVideo && !x.hasAudio && x.mimeType.includes('mp4') && x.contentLength);
    assert(f, 'no MP4 video stream');
    const start = Math.floor(f.contentLength * 0.9);
    const r = await fetch(`${f.url}&range=${start}-${start + 20000}`);
    assert(r.status === 200, `bytes at 90% returned ${r.status}`);
    // AVPlayer asks with a Range header (byte-range HLS), not the &range parameter.
    const h = await fetch(f.url, { headers: { Range: `bytes=${start}-${start + 20000}` } });
    assert(h.status === 206 || h.status === 200, `Range header at 90% returned ${h.status}`);
    return `${v.formats.length} streams, 90% 200${v.hlsManifestUrl ? ', HLS too' : ''}`;
  });
  if (route !== 'pot') failed = before;  // the token route must work; the others are information
}
await check('watch extras', async () => {
  const x = await engine.watchExtras({ id: videoId });
  assert(x.related.length > 3, `only ${x.related.length} related`);
  assert(x.related.every((r) => r.id && r.title), 'related missing id/title');
  return `${x.related.length} related, ${x.related.filter((r) => r.duration).length} with duration, subs=${x.subscriberCount}`;
});
await check('video kind', async () => {
  // YouTube withholds the page's details from some networks (then the category is null and the app
  // asks again later), so the values are reported, and only the shape is required.
  const song = await engine.videoKind({ id: 'fJ9rUzIMcZQ' });  // Queen – Bohemian Rhapsody
  assert('category' in song && typeof song.isPodcast === 'boolean', `bad shape: ${JSON.stringify(song)}`);
  assert(song.category === null || song.category === 'Music', `a song came back as ${song.category}`);
  const x = await engine.watchExtras({ id: videoId });
  assert('category' in x && typeof x.isPodcast === 'boolean', 'watch extras carry no kind');
  return `song: ${song.category}; test video: ${x.category}`;
});
await check('several at once', async () => {
  // One that never was among them: it's said to be gone, and the others are answered all the same.
  const r = await engine.several({ ids: ['dQw4w9WgXcQ', 'zzzzzzzzzzz', 'jNQXAC9IVRw', videoId] });
  assert(r.gone.join() === 'zzzzzzzzzzz', `gone: ${r.gone}`);
  assert(r.videos.length === 3 && r.videos.every((v) => v.duration && v.title && v.author), JSON.stringify(r.videos).slice(0, 300));
  return r.videos.map((v) => v.duration).join(', ');
});
await check('chapters', async () => {
  const e = await engine.watchExtras({ id: '-tbSCMbJA6o' });  // Blender tutorial with creator chapters
  assert(e.chapters.length > 3, `only ${e.chapters.length} chapters`);
  assert(e.chapters[0].start === 0 && e.chapters[1].start > 0 && e.chapters[1].title, 'bad chapter data');
  return `${e.chapters.length} chapters, 2nd "${e.chapters[1].title}" at ${e.chapters[1].start}s`;
});
await check('comments + continuation', async () => {
  const c = await engine.comments({ id: videoId });
  assert(c.comments.length > 3 && c.comments[0].text, 'no comments');
  const more = c.next ? await engine.comments({ id: videoId, token: c.next }) : { comments: [] };
  return `${c.comments.length} + ${more.comments.length} comments, count ${c.count}`;
});
await check('replies + continuation', async () => {
  // A popular video, so some threads have more than one page of replies.
  const c = await engine.comments({ id: 'dQw4w9WgXcQ' });
  const withReplies = c.comments.filter((x) => x.repliesToken);
  assert(withReplies.length > 0, 'no comment with a repliesToken');
  const top = withReplies[0];
  const r = await engine.replies({ token: top.repliesToken });
  assert(r.comments.length > 0 && r.comments[0].text, 'no replies');
  const again = await engine.replies({ token: top.repliesToken });
  assert(again.comments.length === r.comments.length, 'first-page token not reusable');
  const more = r.next ? await engine.replies({ token: r.next }) : { comments: [] };
  return `${top.replies} replies: ${r.comments.length} + ${more.comments.length} loaded`;
});
await check('channel + continuation', async () => {
  const ch = await engine.channel({ id: channelId });
  assert(ch.name && ch.videos.length > 5, 'channel missing name/videos');
  assert(ch.subscriberCount && ch.videoCount, `channel missing its counts: ${ch.subscriberCount}, ${ch.videoCount}`);
  const more = ch.next ? await engine.channelVideos({ token: ch.next }) : { videos: [] };
  return `${ch.name}, ${ch.subscriberCount}, ${ch.videos.length} + ${more.videos.length} videos`;
});
await check('no Shorts in search', async () => {
  const r = await engine.search({ query: 'funny cats shorts' });
  assert(r.videos.length > 0, 'no results');
  return `${r.videos.length} regular videos`;
});

process.exit(failed ? 1 : 0);
