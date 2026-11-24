// NativeTube engine: runs youtubei.js inside a hidden WKWebView.
// All network traffic is handed to Swift (URLSession) through the "native" message handler,
// so there are no CORS limits and headers like User-Agent are sent as-is.
// Every exported function returns plain JSON-safe objects for Swift's Codable models.
import { Innertube } from 'youtubei.js/web';

const native = (msg) => window.webkit.messageHandlers.native.postMessage(msg);

const toB64 = (u8) => {
  let s = '';
  for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
  return btoa(s);
};
const fromB64 = (b64) => {
  const s = atob(b64 || '');
  const u8 = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) u8[i] = s.charCodeAt(i);
  return u8;
};

async function bodyBytes(body) {
  if (body == null) return null;
  if (typeof body === 'string') return new TextEncoder().encode(body);
  if (body instanceof URLSearchParams) return new TextEncoder().encode(body.toString());
  if (body instanceof ArrayBuffer) return new Uint8Array(body);
  if (ArrayBuffer.isView(body)) return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
  if (body instanceof Blob) return new Uint8Array(await body.arrayBuffer());
  return new TextEncoder().encode(String(body));
}

async function nativeFetch(input, init = {}) {
  const isReq = input instanceof Request;
  const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
  const method = (init.method || (isReq ? input.method : 'GET')).toUpperCase();
  // Read headers from init first: a standalone Headers object keeps User-Agent, a Request's does not.
  const headers = {};
  new Headers(init.headers || (isReq ? input.headers : undefined)).forEach((v, k) => { headers[k] = v; });
  let body = init.body;
  if (body == null && isReq && method !== 'GET' && method !== 'HEAD') body = await input.arrayBuffer();
  const bytes = await bodyBytes(body);

  const r = await native({ type: 'fetch', url, method, headers, body: bytes ? toB64(bytes) : null });
  const nullBody = [101, 204, 205, 304].includes(r.status);
  const response = new Response(nullBody ? null : fromB64(r.body), { status: r.status, headers: r.headers });
  Object.defineProperty(response, 'url', { value: r.url });
  return response;
}

let ytPromise;
const yt = () => (ytPromise ??= Innertube.create({ fetch: nativeFetch, retrieve_player: false }));

const text = (t) => (t == null ? null : typeof t === 'string' ? t : t.toString?.() || null);
const thumb = (list) => {
  if (!Array.isArray(list) || !list.length) return null;
  const best = [...list].sort((a, b) => (b.width || 0) - (a.width || 0))[0];
  return best?.url ? best.url.replace(/^\/\//, 'https://') : null;
};

function mapVideo(v) {
  const id = v.video_id || v.id;
  if (!id) return null;
  return {
    id,
    title: text(v.title) || '',
    author: v.author?.name ?? null,
    channelId: v.author?.id ?? null,
    duration: text(v.duration?.text) ?? text(v.length_text) ?? null,
    thumbnail: thumb(v.thumbnails),
    views: text(v.short_view_count) ?? text(v.view_count) ?? null,
    published: text(v.published) ?? null,
  };
}

function mapFormat(f) {
  return {
    itag: f.itag,
    url: f.url,
    mimeType: f.mime_type,
    width: f.width ?? null,
    height: f.height ?? null,
    bitrate: f.bitrate ?? 0,
    fps: f.fps ?? null,
    initRange: f.init_range ? { start: +f.init_range.start, end: +f.init_range.end } : null,
    indexRange: f.index_range ? { start: +f.index_range.start, end: +f.index_range.end } : null,
    contentLength: f.content_length != null ? +f.content_length : null,
    hasVideo: !!f.has_video,
    hasAudio: !!f.has_audio,
    isDrc: !!f.is_drc,
    audioTrackId: f.audio_track?.id ?? null,
    audioTrackName: f.audio_track?.display_name ?? null,
    isDefaultAudio: f.audio_track ? !!f.audio_track.audio_is_default : true,
  };
}

async function search({ query }) {
  const res = await (await yt()).search(query, { type: 'video' });
  return { videos: (res.videos || []).map(mapVideo).filter(Boolean) };
}

async function video({ id }) {
  const info = await (await yt()).getBasicInfo(id, { client: 'IOS' });
  const b = info.basic_info;
  const status = info.playability_status;
  if (status?.status && status.status !== 'OK') {
    throw new Error(status.reason || `Video is not playable (${status.status})`);
  }
  const sd = info.streaming_data || {};
  return {
    id,
    title: b.title || '',
    author: b.author ?? null,
    channelId: b.channel_id ?? null,
    description: b.short_description ?? null,
    lengthSeconds: b.duration ?? null,
    viewCount: b.view_count ?? null,
    isLive: !!b.is_live,
    hlsManifestUrl: sd.hls_manifest_url ?? null,
    formats: [...(sd.formats || []), ...(sd.adaptive_formats || [])].filter((f) => f.url).map(mapFormat),
  };
}

window.engine = { search, video };
for (const level of ['warn', 'error']) {
  const orig = console[level];
  console[level] = (...args) => {
    orig.apply(console, args);
    try { native({ type: 'log', level, message: args.map(String).join(' ').slice(0, 2000) }); } catch {}
  };
}
native({ type: 'ready' });
