// MeTube engine: runs youtubei.js inside JavaScriptCore (macOS, iOS, tvOS).
// youtubei.js itself is loaded separately (MeTube/Resources/youtubei.js, or a newer release the app
// downloaded) and found at globalThis.__youtubei, so the app can update it without a rebuild.
// All network traffic is handed to the host (Swift URLSession, or Node in tests) through
// __hostPost, so there are no CORS limits and headers like User-Agent are sent as-is.
// Every exported function returns plain JSON-safe objects for Swift's Codable models.
//
// Host contract:
//   __hostPost(id, jsonMessage)          JS → host; host answers with __hostReply / __hostFail
//   __engineCall(callId, fn, jsonArgs)   host → JS; result comes back via __hostDone / __hostError
import './polyfills.js';

const pending = new Map();
let nextRequestId = 1;
// Tells the host it may hand over an answer that is text as text, apart from `json`. (As base64 inside it,
// every answer was packed and then unpacked here a character at a time: a tenth of a second and more for one
// page, with everything else waiting.) An app from before this still sends `body` in base64.
globalThis.__engineTakesText = true;
globalThis.__hostReply = (id, json, text) => {
  const p = pending.get(id);
  if (!p) return;
  pending.delete(id);
  try {
    const reply = JSON.parse(json);
    if (typeof text === 'string') reply.text = text;
    p.resolve(reply);
  } catch (e) { p.reject(e); }
};
globalThis.__hostFail = (id, message) => {
  const p = pending.get(id);
  if (!p) return;
  pending.delete(id);
  p.reject(new Error(message));
};
const native = (msg) => new Promise((resolve, reject) => {
  const id = nextRequestId++;
  pending.set(id, { resolve, reject });
  globalThis.__hostPost(id, JSON.stringify(msg));
});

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
  const response = new Response(nullBody ? null : r.text ?? fromB64(r.body), { status: r.status, headers: r.headers });
  Object.defineProperty(response, 'url', { value: r.url });
  return response;
}

let ytPromise;
const library = () => {
  const lib = globalThis.__youtubei;
  if (!lib?.Innertube) throw new Error('youtubei.js is not loaded');
  return lib;
};
// (One that couldn't be made, for want of a connection, is made again the next time.)
const yt = () => (ytPromise ??= library().Innertube.create({ fetch: nativeFetch, retrieve_player: false })
  .catch((e) => { ytPromise = undefined; throw e; }));

const text = (t) => {
  const s = t == null ? null : typeof t === 'string' ? t : t.toString?.() || null;
  return s && s.trim() !== 'N/A' ? s : null;  // YouTube uses "N/A" for hidden values (e.g. collab videos)
};
const thumb = (list) => {
  if (!Array.isArray(list) || !list.length) return null;
  const best = [...list].sort((a, b) => (b.width || 0) - (a.width || 0))[0];
  return best?.url ? best.url.replace(/^\/\//, 'https://') : null;
};

const isShortsEndpoint = (e) =>
  e?.metadata?.page_type === 'WEB_PAGE_TYPE_SHORTS' || e?.name === 'reelWatchEndpoint' || /^\/shorts\//.test(e?.metadata?.url || '');

// Shorts are left out everywhere unless the app turns them on (Settings › Show Shorts).
let includeShorts = false;
function configure({ shorts }) { includeShorts = !!shorts; return { ok: true }; }

// A Short's card (channel Shorts tab, shelves): vertical thumbnail, title and views.
function mapShortsLockup(s) {
  const id = s.on_tap_endpoint?.payload?.videoId;
  if (!id) return null;
  const images = s.thumbnail_view_model?.image || s.thumbnail || [];
  const vertical = images.find((i) => i.height > i.width) || images[0];
  return {
    id,
    title: text(s.overlay_metadata?.primary_text) || (s.accessibility_text || '').replace(/, [^,]* views - play Short$/, ''),
    author: null,
    channelId: null,
    duration: null,
    thumbnail: vertical?.url ? vertical.url.replace(/^\/\//, 'https://') : `https://i.ytimg.com/vi/${id}/oar2.jpg`,
    views: text(s.overlay_metadata?.secondary_text) ?? null,
    published: null,
    isShort: true,
  };
}

// `withShorts`: Shorts too (as chosen in Settings, unless told).
function mapVideo(v, withShorts = includeShorts) {
  if (v?.type === 'LockupView') return mapLockup(v, withShorts);
  if (v?.type === 'ShortsLockupView') return withShorts ? mapShortsLockup(v) : null;
  const short = /Shorts|Reel/.test(v?.type || '') || isShortsEndpoint(v?.endpoint);
  if (short && !withShorts) return null;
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
    ...(short ? { isShort: true } : {}),
  };
}

// YouTube's newer "lockup" card, used for related videos and channel video tabs.
function mapLockup(l, withShorts = includeShorts) {
  if (l.content_type && l.content_type !== 'VIDEO') return null;
  const short = isShortsEndpoint(l.renderer_context?.command_context?.on_tap);
  if (short && !withShorts) return null;
  const id = l.content_id;
  if (!id) return null;
  const rows = (l.metadata?.metadata?.metadata_rows || []).map((r) => (r.metadata_parts || []).map((p) => {
    const said = text(p.text) || text(p.avatar_stack?.text);
    const runs = [...(p.text?.runs || []), ...(p.avatar_stack?.text?.runs || [])];
    const channel = [...runs.map((run) => run.endpoint), p.avatar_stack?.renderer_context?.command_context?.on_tap]
      .map((e) => e?.payload?.browseId).find((id) => id?.startsWith('UC'));
    return { said, channel, pictured: !!p.avatar_stack };
  }).filter((p) => p.said));
  const all = rows.flat();
  const parts = all.map((p) => p.said);
  // The parts come in different shapes: [[author], [views, age]] on related cards, [[views, age]] or
  // just [[age], []] on a channel's tab, [[author, "and 2 more", views, age]] for a video made with
  // other channels, and [[views, age], [author beside its picture], [the description's first words]]
  // in some search results. So each part is known by what it says, not by where it is.
  const isViews = (p) => /^(no|[\d.,]+\s*[KMB]?)\s+(views?|watching|waiting)\b/i.test(p) || /^[\d.,]+\s*[KMB]?$/i.test(p);
  const isAge = (p) => /\bago$/i.test(p) || /^(streamed|premiered?|scheduled)\b/i.test(p);
  const isOthers = (p) => /^and\s/i.test(p);
  const isName = (p) => !isViews(p) && !isAge(p) && !isOthers(p);
  const picture = l.metadata?.image;
  const pictured = /^Go to channel (.+)$/i.exec(picture?.a11y_label || '')?.[1];
  // The one that links to its channel or sits beside its picture; plain text only where a name goes
  // (the first row), never the description's words further down.
  const named = all.find((p) => p.channel && isName(p.said)) ?? all.find((p) => p.pictured && isName(p.said));
  const author = named?.said.trim()
    ?? rows[0]?.map((p) => p.said).find((p) => isName(p) && p.length <= 100 && !(p.length > 40 && /(\.\.\.|…)$/.test(p)))
    ?? pictured ?? null;
  const channelId = picture?.renderer_context?.command_context?.on_tap?.payload?.browseId ?? named?.channel ?? null;
  const viewsText = parts.find(isViews) ?? null;
  let duration = null;
  for (const o of l.content_image?.overlays || []) {
    const badge = o.badges?.map((b) => text(b.text)).find(Boolean);
    if (badge) { duration = badge; break; }
  }
  return {
    id,
    title: text(l.metadata?.title) || '',
    author,
    channelId,
    duration,
    thumbnail: thumb(l.content_image?.image),
    // Channel tabs say just "1M"; everywhere else it's "1M views".
    views: viewsText ? (/view|watching/i.test(viewsText) ? viewsText : `${viewsText} views`) : null,
    published: parts.find(isAge) ?? null,
    ...(short ? { isShort: true } : {}),
  };
}

const videos = (list, withShorts) => (list || []).map((v) => mapVideo(v, withShorts)).filter(Boolean);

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

// Search filters are a small protobuf in the `params` of the search request: field 1 = sort, field 2 =
// { 1: upload date, 2: type, 3: duration }. youtubei.js 18.3.0 only exposes some of these (no
// "last hour", no sort by date/rating/views, and its duration enum uses the newer 3-minute cut-off),
// so the bytes are built here. Values are the ones the YouTube site itself sends.
const SORT = { relevance: 0, rating: 1, upload_date: 2, view_count: 3 };
const UPLOAD_DATE = { hour: 1, today: 2, week: 3, month: 4, year: 5 };
const DURATION = { short: 1, long: 2, medium: 3 };  // under 4 min, over 20 min, 4-20 min
const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const base64 = (bytes) => {
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const n = (bytes[i] << 16) | ((bytes[i + 1] ?? 0) << 8) | (bytes[i + 2] ?? 0);
    out += B64[n >> 18] + B64[(n >> 12) & 63] + (i + 1 < bytes.length ? B64[(n >> 6) & 63] : '=') + (i + 2 < bytes.length ? B64[n & 63] : '=');
  }
  return out;
};
function searchParams({ uploadDate, duration, sortBy }) {
  const sort = SORT[sortBy], date = UPLOAD_DATE[uploadDate], length = DURATION[duration];
  const filters = [];
  if (date) filters.push(0x08, date);
  filters.push(0x10, 1);  // type: video
  if (length) filters.push(0x18, length);
  const bytes = [];
  if (sort) bytes.push(0x08, sort);
  bytes.push(0x12, filters.length, ...filters);
  return encodeURIComponent(base64(bytes));
}

// The first list of images anywhere inside a node (a channel's picture sits at different depths
// depending on the layout YouTube sends).
function firstImages(node, depth = 0) {
  if (!node || typeof node !== 'object' || depth > 8) return null;
  if (Array.isArray(node)) return node.length && node.every((i) => i && typeof i.url === 'string') ? node : null;
  for (const value of Object.values(node)) {
    const found = firstImages(value, depth + 1);
    if (found) return found;
  }
  return null;
}

// A channel in search results, in either of the layouts YouTube sends: the older Channel item, where
// the @handle sits in the subscriber field and the subscriber count in the video field (so each is
// found by what it looks like), or the newer lockup.
function mapChannelResult(c) {
  if (c?.type === 'LockupView' && c.content_type === 'CHANNEL' && c.content_id) {
    const parts = (c.metadata?.metadata?.metadata_rows || []).flatMap((r) => (r.metadata_parts || []).map((p) => text(p.text)).filter(Boolean));
    return {
      id: c.content_id,
      name: text(c.metadata?.title) || '',
      handle: parts.find((p) => p.startsWith('@')) ?? null,
      subscribers: parts.find((p) => /subscriber/i.test(p)) ?? null,
      // The picture: in the lockup's image, or (as with playlists' avatars) beside the title.
      avatar: thumb(firstImages(c.content_image) ?? firstImages(c.metadata)),
    };
  }
  if (c?.type !== 'Channel') return null;
  const id = c.id ?? c.author?.id;
  if (!id) return null;
  const parts = [text(c.subscriber_count), text(c.video_count)].filter(Boolean);
  return {
    id,
    name: c.author?.name ?? text(c.short_byline) ?? '',
    handle: parts.find((p) => p.startsWith('@')) ?? null,
    subscribers: parts.find((p) => /subscriber/i.test(p)) ?? null,
    avatar: thumb(c.author?.thumbnails),
  };
}

// A playlist in search results: its title, who made it, how many videos, and its cover.
function mapPlaylistResult(l) {
  if (l?.type !== 'LockupView' || l.content_type !== 'PLAYLIST' || !l.content_id) return null;
  const rows = (l.metadata?.metadata?.metadata_rows || []).map((r) => (r.metadata_parts || []).map((p) => text(p.text)).filter(Boolean));
  const cover = l.content_image?.primary_thumbnail;
  const count = (cover?.overlays || []).flatMap((o) => o.badges || []).map((b) => text(b.text)).find(Boolean);
  return {
    id: l.content_id,
    title: text(l.metadata?.title) || '',
    author: rows[0]?.[0] ?? null,
    videoCount: count ?? null,
    thumbnail: thumb(cover?.image),
  };
}

// One page of results, whatever kind was searched for.
function searchPage(page) {
  const items = page.results || [];
  const channels = items.map(mapChannelResult).filter(Boolean);
  const playlists = items.map(mapPlaylistResult).filter(Boolean);
  const found = videos(page.videos);
  // Results of a kind this can't read (YouTube changed a layout): said, so the app can log it.
  const unread = !found.length && !channels.length && !playlists.length && items.length
    ? [...new Set(items.map((i) => `${i.type}${i.content_type ? `:${i.content_type}` : ''}`))].slice(0, 6) : null;
  return {
    videos: found,
    ...(channels.length ? { channels } : {}),
    ...(playlists.length ? { playlists } : {}),
    ...(unread ? { unread } : {}),
    next: stash(page),
  };
}

async function search({ query, uploadDate, duration, sortBy, kind, token }) {
  if (token) return searchPage(await more(token));
  const client = await yt();
  // Channels and playlists: YouTube's own Type filter (its date, length and sort filters are for videos).
  if (kind === 'channel' || kind === 'playlist') return searchPage(await client.search(query, { type: kind }));
  if (!uploadDate && !duration && !sortBy) {
    const res = await client.search(query, { type: 'video' });
    return { videos: videos(res.videos), next: stash(res) };
  }
  const params = searchParams({ uploadDate, duration, sortBy });
  const response = await client.actions.execute('/search', { query, params, parse: true });
  const res = new (library().YT.Search)(client.actions, response);
  return { videos: videos(res.videos), next: stash(res) };
}

// Autocomplete, as typed in YouTube's search box.
async function suggestions({ query }) {
  const list = await (await yt()).getSearchSuggestions(query);
  return { suggestions: (list || []).slice(0, 8) };
}

// Stream URLs from every client now stop working about a minute in unless the request carries a
// proof-of-origin token, so seeking or watching on fails with 403. The visionOS client also returns
// YouTube's own HLS manifest, whose segments play end to end without one, so it's tried first;
// the iOS client is the fallback for videos where that fails.
// A second Innertube that downloads YouTube's player script, for the TV route: its stream URLs are
// signed with ciphers the player script undoes. Made only if that route is needed.
// What youtubei.js works out from the player script, kept by the app between launches (an app from before
// this has nowhere to keep it). Only that: a session is always new.
const kept = globalThis.__hostKept && globalThis.__hostKeep ? {
  cache_dir: '',
  get: async (key) => { const s = globalThis.__hostKept(key); return s ? fromB64(s).buffer : undefined; },
  set: async (key, value) => { globalThis.__hostKeep(key, toB64(new Uint8Array(value))); },
  remove: async (key) => { globalThis.__hostKeep(key, null); },
} : undefined;
const withPlayer = { fetch: nativeFetch, retrieve_player: true, cache: kept, enable_session_cache: false };

let ytWithPlayerPromise;
const ytWithPlayer = () => (ytWithPlayerPromise ??= (async () => {
  const lib = library();
  lib.Log?.setLevel?.(lib.Log.Level.NONE);
  // youtubei.js hands the player's decipher functions to the platform to run.
  lib.Platform.shim.eval = async (data, env) => {
    const parts = [];
    if (env.n) parts.push(`n: exportedVars.nFunction(${JSON.stringify(env.n)})`);
    if (env.sig) parts.push(`sig: exportedVars.sigFunction(${JSON.stringify(env.sig)})`);
    return new Function(`${data.output}\nreturn { ${parts.join(', ')} }`)();
  };
  return lib.Innertube.create(withPlayer);
})().catch((e) => {
  // (A lost connection while it was made: made again the next time, not failed for good.)
  ytWithPlayerPromise = undefined;
  throw e;
}));

// Ways to play a video, most preferred first. Each is independent of the others, so when YouTube
// closes one (as it did the plain byte-range route in 2026), playback moves to the next.
//  - hls: the visionOS client's own HLS manifest (all qualities, all audio tracks).
//  - ios: the iOS client: its HLS manifest, plus direct streams.
//  - tv:  the TV embedded player: direct streams, deciphered with YouTube's player script.
//  - pot: the TV embedded player with a proof-of-origin token, minted by the app (BotGuard in a hidden
//         web view, Mac and iPhone) for this session's visitor ID. Its streams play in full.
// 'pot' isn't in the automatic order yet: YouTube accepts tokens minted in Node (the engine test passes)
// but not yet ones minted in the app's web view, so it's only tried when asked for (`route: 'pot'`).
const ROUTES = ['hls', 'ios', 'tv'];

// The token route's Innertube: made with the token and the visitor ID it's bound to, and remade after
// six hours (tokens last twelve).
let potState;
async function potTube() {
  if (potState && Date.now() - potState.at < 6 * 3600 * 1000) return potState.tube;
  const base = await yt();
  const visitorData = base.session.context.client.visitorData;
  const challenge = (await base.getAttestationChallenge('ENGAGEMENT_TYPE_UNBOUND'))?.bg_challenge;
  const interpreterUrl = challenge?.interpreter_url?.private_do_not_access_or_else_trusted_resource_url_wrapped_value;
  if (!challenge?.program || !interpreterUrl) throw new Error('No BotGuard challenge');
  // Answered by the app (see YouTubeEngine.perform), which runs BotGuard and mints the token.
  const r = await nativeFetch('https://potoken.kotube.invalid/mint', {
    method: 'POST',
    body: JSON.stringify({ visitorData, program: challenge.program, globalName: challenge.global_name, interpreterUrl }),
  });
  if (r.status !== 200) throw new Error(`No proof-of-origin token (${r.status})`);
  const token = await r.text();
  await ytWithPlayer();  // sets up deciphering
  const tube = await library().Innertube.create({ ...withPlayer, po_token: token, visitor_data: visitorData });
  potState = { tube, at: Date.now() };
  return tube;
}

async function infoFor(id, route) {
  if (route === 'hls') {
    const info = await (await yt()).getBasicInfo(id, { client: 'VISIONOS' });
    // YouTube's own reason first (a private video says so), not just the missing stream.
    const status = info.playability_status;
    if (status?.status && status.status !== 'OK' && status.reason) throw new Error(status.reason);
    if (!info.streaming_data?.hls_manifest_url) throw new Error('no HLS manifest');
    return info;
  }
  if (route === 'ios') return (await yt()).getBasicInfo(id, { client: 'IOS' });
  const tube = route === 'pot' ? await potTube() : await ytWithPlayer();
  const info = await tube.getBasicInfo(id, { client: 'TV_SIMPLY' });
  const sd = info.streaming_data;
  if (sd) {
    // Always through the player: it also unscrambles the `n` parameter and adds the token (`pot`).
    for (const f of [...(sd.formats || []), ...(sd.adaptive_formats || [])]) {
      try { f.url = await f.decipher(tube.session.player); } catch { f.url = undefined; }
    }
  }
  return info;
}

// Answers that are the same on every route, so the rest aren't tried and the reason reaches the app:
// private, removed or unavailable, age-restricted, members only, not started yet. ("Not available",
// which videos made for children get on some routes, isn't one: other routes play them.)
const DEFINITIVE = /\bprivate\b|\bunavailable\b|been removed|no longer available|terminated|confirm your age|inappropriate for some users|members|join this channel|premier|will begin|scheduled/i;

// The TV route's details alone, for an app that will play the video in YouTube's own player whenever it comes
// to that route: no player script is fetched and read for streams nobody plays. (Asked like this, YouTube says
// the page must be reloaded and gives no streams, but names the video, its channel, its length and its views.)
async function detailsOnly(id) {
  const info = await (await yt()).getBasicInfo(id, { client: 'TV_SIMPLY' });
  return info.basic_info?.title ? info : null;
}

/// `avoid`: routes that already failed for this video (the app retries with the rest).
/// `embeds`: the app has YouTube's own player to fall back on (see `detailsOnly`).
async function video({ id, avoid = [], route: only, embeds = false }) {
  const routes = only ? [only] : ROUTES.filter((r) => !avoid.includes(r));
  let info, route, lastError;
  // Why each route passed over was, for the app's log ("hls: no HLS manifest").
  const skipped = [];
  for (const r of routes) {
    try {
      if (r === 'tv' && embeds && !only) {
        const told = await detailsOnly(id).catch(() => null);
        // (A reason that's final, such as members only, is still said. Anything else YouTube's own player may play.)
        const reason = told?.playability_status?.status !== 'OK' && told?.playability_status?.reason;
        if (reason && DEFINITIVE.test(reason)) throw new Error(reason);
        if (told) { info = told; route = r; break; }
      }
      const candidate = await infoFor(id, r);
      const status = candidate.playability_status;
      if (status?.status && status.status !== 'OK') {
        lastError = new Error(status.reason || `Video is not playable (${status.status})`);
        if (DEFINITIVE.test(lastError.message)) throw lastError;
        skipped.push(`${r}: ${lastError.message}`);
        continue;
      }
      const sd = candidate.streaming_data;
      if (!sd?.hls_manifest_url && ![...(sd?.formats || []), ...(sd?.adaptive_formats || [])].some((f) => f.url)) {
        lastError = new Error('No playable streams');
        skipped.push(`${r}: ${lastError.message}`);
        continue;
      }
      info = candidate; route = r;
      break;
    } catch (e) {
      lastError = e;
      if (DEFINITIVE.test(e?.message ?? '')) break;
      skipped.push(`${r}: ${e?.message ?? e}`);
    }
  }
  if (!info) throw lastError ?? new Error('This video can\'t be played right now.');
  const b = info.basic_info;
  const sd = info.streaming_data || {};
  return {
    id,
    route,
    skipped,
    title: b.title || '',
    author: b.author ?? null,
    channelId: b.channel_id ?? null,
    description: b.short_description ?? null,
    lengthSeconds: b.duration ?? null,
    viewCount: b.view_count ?? null,
    isLive: !!b.is_live,
    tags: tagsOf(info),
    hlsManifestUrl: sd.hls_manifest_url ?? null,
    storyboard: storyboardOf(info),
    captions: (info.captions?.caption_tracks ?? []).filter((t) => t.base_url).map((t) => ({
      url: t.base_url,
      language: t.language_code ?? 'und',
      name: text(t.name) ?? t.language_code ?? 'Captions',
      isAuto: t.kind === 'asr',
    })),
    formats: [...(sd.formats || []), ...(sd.adaptive_formats || [])].filter((f) => f.url).map(mapFormat),
  };
}

// Kept for later, but not for ever: each of these holds a whole page as YouTube sent it, and an app left open
// for weeks asks for thousands. The oldest goes when there are more than `most`.
function keepNewest(map, key, value, most) {
  map.delete(key);
  map.set(key, value);
  if (map.size > most) map.delete(map.keys().next().value);
}

// Continuations (more results, more comments, more channel videos) are kept here between calls.
const continuations = new Map();
let nextToken = 1;
function stash(feed) {
  if (!feed?.has_continuation) return null;
  const token = String(nextToken++);
  keepNewest(continuations, token, feed, 60);
  return token;
}
async function more(token) {
  const feed = continuations.get(token);
  if (!feed) throw new Error('This list has expired. Reload the page.');
  // Let go of only once it has answered: after a lost connection the same page can be asked for again.
  const page = await feed.getContinuation();
  continuations.delete(token);
  return page;
}

// The sprite sheets of small preview frames (for scrubbing): the board whose frames are about 160-360 px wide.
function storyboardOf(info) {
  const boards = info.storyboards?.boards || [];
  if (!boards.length) return null;
  const fit = boards.filter((b) => b.thumbnail_width >= 140 && b.thumbnail_width <= 360).sort((a, b) => a.thumbnail_width - b.thumbnail_width);
  const b = fit[0] || boards[boards.length - 1];
  // (A sheet with no columns or rows can't be cut into frames.)
  if (!(b.columns > 0 && b.rows > 0)) return null;
  return { url: b.template_url, width: b.thumbnail_width, height: b.thumbnail_height, count: b.thumbnail_count,
           columns: b.columns, rows: b.rows, interval: b.interval, sheets: b.storyboard_count };
}

// The watch page's own session, kept apart from the one everything else uses and replaced every few
// videos. YouTube shapes "up next" for a logged-out session by what that session has asked about, and
// the app asks about a great many videos for other reasons (what kind each watched video is, how long
// each saved one runs): on the shared session a sleep-music video's Up Next filled with the songs in
// someone's playlists. A session that has seen only the last few videos played gives what is related
// to them.
let relatedState;
async function relatedTube() {
  const fresh = relatedState && relatedState.uses < 4 && Date.now() - relatedState.at < 30 * 60 * 1000;
  if (fresh) { relatedState.uses += 1; return relatedState.tube; }
  try {
    const tube = await library().Innertube.create({ fetch: nativeFetch, retrieve_player: false });
    relatedState = { tube, at: Date.now(), uses: 1 };
    return tube;
  } catch {
    // No new session to be had just now: the shared one's list is better than none.
    return yt();
  }
}

// The watch page alone. `getInfo` asks for the video itself too, as the website does, and that is the question
// YouTube answers with "confirm you're not a bot" first: it was asked beside the app's own for every video opened,
// and again and again while YouTube was refusing. Nothing on the page needs it but the category (see `category`).
async function pageOnly(tube, id) {
  const lib = library();
  const endpoint = new lib.YTNodes.NavigationEndpoint({ watchNextEndpoint: { videoId: id, racyCheckOk: true, contentCheckOk: true } });
  return new lib.YT.VideoInfo([{ data: {} }, await endpoint.call(tube.actions)], tube.actions, '');
}

// The channel is a musician's own ("Topic" channels are YouTube's, for a musician's songs): its videos are music.
const isMusician = (author) => !!author?.is_verified_artist || / - Topic$/.test(author?.name ?? '');

async function watchExtras({ id }) {
  const info = await pageOnly(await relatedTube(), id);
  const owner = info.secondary_info?.owner;
  const { tags, ...kind } = kindOf(info);  // (The page has no tags: they come with the video's details.)
  return {
    // (As YouTube displays it, with long links cut short: the app has it as written with the video's details.)
    description: text(info.secondary_info?.description),
    published: text(info.primary_info?.published),
    relativeDate: text(info.primary_info?.relative_date),
    channelAvatar: thumb(owner?.author?.thumbnails),
    subscriberCount: text(owner?.subscriber_count),
    related: videos(info.watch_next_feed),
    chapters: chapters(info),
    song: songOf(info),
    replayed: mostReplayed(info),
    ...kind,
    category: isMusician(owner?.author) ? 'Music' : null,
  };
}

// What YouTube files a video under, and its uploader's tags: only the website's own question has them. Asked for a
// video whose kind isn't known yet, once.
async function category({ id }) {
  const info = await (await yt()).getBasicInfo(id);
  return { category: info.basic_info?.category ?? null, tags: tagsOf(info) };
}

// The song YouTube names in a music video's description ("Song · Artist · Album"). Only when it
// names exactly one: a mix or a compilation lists many.
function songOf(info) {
  const found = [];
  const walk = (node, depth) => {
    if (depth > 14 || node == null || typeof node !== 'object') return;
    if (node.type === 'VideoAttributeView') {
      found.push({ title: text(node.title) ?? null, artist: text(node.subtitle) ?? null,
                   album: text(node.secondary_subtitle?.content ?? node.secondary_subtitle) ?? null });
      return;
    }
    for (const key of Object.keys(node)) walk(node[key], depth + 1);
  };
  try { walk(info.page?.[1]?.engagement_panels, 0); } catch { /* a bonus */ }
  return found.length === 1 && found[0].title ? found[0] : null;
}

// The radio YouTube Music plays after a song (about fifty songs), and the song itself as YouTube
// Music names it: often in both scripts ("うっせぇわ - Usseewa").
async function musicRadio({ id }) {
  const panel = await (await yt()).music.getUpNext(id, true);
  const tracks = (panel?.contents ?? []).map((c) => c?.primary ?? c).filter((t) => t?.video_id);
  const artists = (t) => (t.artists ?? []).map((a) => a.name).filter(Boolean);
  const own = tracks.find((t) => t.video_id === id);
  return {
    song: own ? { title: text(own.title) ?? null, artist: artists(own)[0] ?? own.author ?? null, artists: artists(own), album: own.album?.name ?? null } : null,
    tracks: tracks.filter((t) => t.video_id !== id).map((t) => ({
      id: t.video_id,
      title: text(t.title) || '',
      author: artists(t).join(', ') || t.author || null,
      channelId: (t.artists ?? [])[0]?.channel_id ?? null,
      duration: text(t.duration?.text) ?? null,
      thumbnail: `https://i.ytimg.com/vi/${t.video_id}/hqdefault.jpg`,
      views: null,
      published: null,
    })),
  };
}

// What YouTube itself says a video is: the category its uploader filed it under ("Music", "Gaming",
// "Education": the watch page carries it, the playback clients don't), and whether it's an episode of
// a podcast (YouTube adds an "Explore the podcast" shelf, with the show's playlist, to its description).
function kindOf(info) {
  let isPodcast = false;
  const walk = (node, depth) => {
    if (isPodcast || depth > 12 || node == null || typeof node !== 'object') return;
    if (node.type === 'VideoDescriptionCourseSection') {
      const label = `${text(node.section_title) ?? ''} ${(node.media_lockups ?? []).map((l) => text(l.video_count_short_text) ?? '').join(' ')}`;
      if (/podcast|episode/i.test(label)) isPodcast = true;
      return;
    }
    for (const key of Object.keys(node)) walk(node[key], depth + 1);
  };
  try { walk(info.page?.[1]?.engagement_panels, 0); } catch { /* the shelf is a bonus */ }
  // YouTube's own words for it: the uploader's tags, and the line above the title (a place, hashtags, a game).
  const above = text(info.primary_info?.super_title_link) || null;
  return { category: info.basic_info?.category ?? null, isPodcast, tags: tagsOf(info), above };
}

function tagsOf(info) {
  const tags = (info.basic_info?.keywords ?? []).filter((k) => typeof k === 'string' && k.length <= 40).slice(0, 14);
  return tags.length ? tags : null;
}

// Just that, for a video watched before the app asked (see VideoKinds in the app).
// Also its length, which an import doesn't carry (Recap estimates imported time from it).
// `web`: the website's own question about the video may be asked, the only one with its category and its length.
// Refused, or not to be asked, what the page says of it is what there is.
async function videoKind({ id, web = true }) {
  const tube = await yt();
  const [info, page] = await Promise.all([web ? tube.getBasicInfo(id).catch(() => null) : null, pageOnly(tube, id)]);
  const owner = page.secondary_info?.owner?.author, basic = info?.basic_info;
  return { ...kindOf(page), isWholeAnswer: basic?.duration != null, category: basic?.category ?? (isMusician(owner) ? 'Music' : null), tags: info ? tagsOf(info) : null,
           isShort: info ? isShortVideo(info) : null, lengthSeconds: basic?.duration ?? null, title: basic?.title ?? text(page.primary_info?.title),
           author: owner?.name ?? basic?.author ?? null, channelId: owner?.id ?? basic?.channel_id ?? null,
           channelAvatar: thumb(owner?.thumbnails),
           description: (basic?.short_description || text(page.secondary_info?.description) || '').slice(0, 1200),
           chapters: chapters(page).slice(0, 16).map((c) => c.title), song: songOf(page), replayed: mostReplayed(page) };
}

// A Short: upright and three minutes or less (the app's ShortVideos has the same rule). Null when
// the answer carries no picture sizes to tell by.
function isShortVideo(info) {
  const formats = [...(info.streaming_data?.adaptive_formats ?? []), ...(info.streaming_data?.formats ?? [])].filter((f) => f.width > 0 && f.height > 0);
  const length = info.basic_info?.duration ?? 0;
  if (!formats.length || !(length > 0)) return null;
  return formats[0].height > formats[0].width && length <= 180;
}

// Where a video is played back most, as a share of its length (its busy opening aside); null when YouTube doesn't say.
function mostReplayed(info) {
  const heat = info.heat_map?.heat_markers ?? [];
  if (heat.length < 20) return null;
  let best = null;
  heat.forEach((m, i) => {
    const at = i / heat.length, score = m.heat_marker_intensity_score_normalized ?? 0;
    if (at >= 0.08 && (!best || score > best.score)) best = { at, score };
  });
  return best && best.score > 0.2 ? best.at : null;
}

// A video's caption tracks alone: one lightweight request (the website's own caption links come back empty).
async function captionTracks({ id }) {
  const info = await (await yt()).getBasicInfo(id, { client: 'IOS' });
  return { tracks: (info.captions?.caption_tracks ?? []).filter((t) => t.base_url).map((t) => ({
    url: t.base_url, language: t.language_code ?? 'und', name: text(t.name) ?? t.language_code ?? 'Captions', isAuto: t.kind === 'asr',
  })) };
}

// Chapters from the player bar (creator or auto-generated), else from "0:00 Intro" lines in the description.
function chapters(info) {
  const markers = info.player_overlays?.decorated_player_bar?.player_bar?.markers_map ?? [];
  const entry = markers.find((m) => m.marker_key === 'DESCRIPTION_CHAPTERS')
    ?? markers.find((m) => m.marker_key === 'AUTO_CHAPTERS')
    ?? markers.find((m) => m.value?.chapters?.length);
  const list = (entry?.value?.chapters ?? []).map((c) => ({
    title: text(c.title) ?? '',
    start: (c.time_range_start_millis ?? 0) / 1000,
    thumbnail: thumb(c.thumbnail),
  }));
  if (list.length > 1) return list;

  const description = text(info.secondary_info?.description) ?? '';
  const parsed = [];
  for (const line of description.split('\n')) {
    const m = line.match(/^\s*[\[(]?((?:\d{1,2}:)?\d{1,2}:\d{2})[\])]?\s*[-–—:|]?\s*(.+)$/);
    if (!m) continue;
    const start = m[1].split(':').reduce((acc, n) => acc * 60 + Number(n), 0);
    parsed.push({ title: m[2].trim(), start, thumbnail: null });
  }
  // A real chapter list starts at 0:00 and runs forward.
  const ordered = parsed.length > 1 && parsed[0].start === 0 && parsed.every((c, i) => i === 0 || c.start > parsed[i - 1].start);
  return ordered ? parsed : [];
}

function mapComment(c, thread) {
  return {
    id: c.comment_id,
    author: c.author?.name ?? '',
    authorId: c.author?.id ?? null,
    avatar: c.author?.avatar_thumbnail_url ?? thumb(c.author?.thumbnails),
    // (A comment that's only a picture has a stand-in for its words.)
    text: c.image_attachment && /^\s*N\/A\s*$/.test(text(c.content) ?? '') ? '' : (text(c.content) ?? ''),
    published: c.published_time ?? null,
    likes: c.like_count || null,
    replies: c.reply_count || null,
    isPinned: !!c.is_pinned,
    isOwner: !!c.author_is_channel_owner,
    repliesToken: thread?.has_replies ? stashReplies({ thread }) : null,
    image: commentImage(c.image_attachment),
  };
}

// A GIF (an animated WebP) or picture posted with a comment.
function commentImage(a) {
  const best = (a?.image || []).filter((i) => i?.url).sort((x, y) => (y.width || 0) - (x.width || 0))[0];
  if (!best) return null;
  return { url: best.url, width: a.width || best.width || null, height: a.height || best.height || null, animated: /ANIMATED/.test(a.image_format_hint || '') || /animated/.test(best.url) };
}

// Reply threads: a token either names a comment thread whose first page of replies hasn't been
// fetched yet, or the next page after one that has. First-page tokens stay valid so a collapsed
// thread can be opened again; next-page tokens are used once, like `more`.
const replySources = new Map();
let nextReplyToken = 1;
function stashReplies(source) {
  const token = `r${nextReplyToken++}`;
  keepNewest(replySources, token, source, 600);
  return token;
}

const threadComments = (threads) => (threads || []).map((t) => t.comment).filter((c) => c?.comment_id).map((c) => mapComment(c));

async function comments({ id, token }) {
  let feed;
  try {
    feed = token ? await more(token) : await (await yt()).getComments(id);
  } catch (error) {
    // A video whose comments are turned off has an empty comments page (YouTube's own page says
    // "Comments are turned off" there): that's an answer, not a failure to try again.
    if (!token && /did not have any content/i.test(error?.message ?? '')) return { comments: [], count: null, next: null, turnedOff: true };
    throw error;
  }
  return {
    comments: (feed.contents || []).filter((t) => t.comment?.comment_id).map((t) => mapComment(t.comment, t)),
    count: token ? null : (text(feed.header?.comments_count) || text(feed.header?.count)?.replace(/\s*comments?$/i, '') || null),
    next: stash(feed),
  };
}

async function replies({ token }) {
  const source = replySources.get(token);
  if (!source) throw new Error('These replies have expired. Reload the page.');
  if (source.thread) {
    const thread = await source.thread.getReplies();
    const hasMore = thread.replies && thread.has_continuation;
    return { comments: threadComments(thread.replies), next: hasMore ? stashReplies({ page: thread }) : null };
  }
  const page = await source.page.getContinuation();
  replySources.delete(token);
  return { comments: threadComments(page.replies), next: page.has_continuation ? stashReplies({ page }) : null };
}

// What a channel says of itself, whole. YouTube sends it twice: in full with the channel's own details, and cut
// short ("...") for link previews. The library's `ch.metadata` puts the short one over the full one.
function channelDescription(ch) {
  let own = null;
  try { own = ch.page?.metadata?.item?.()?.description; } catch {}
  const short = ch.metadata?.description;
  return [own, short].filter((d) => typeof d === 'string' && d).sort((a, b) => b.length - a.length)[0] ?? null;
}

// A channel's subscribers and videos. YouTube writes them out ("795K subscribers", "510 videos") or
// gives the numbers alone, in one text with a video's icon between them ("795K" icon "510").
function channelCounts(metadata, rows) {
  const found = { subscribers: rows.find((r) => /subscriber/i.test(r)) ?? null, videos: rows.find((r) => /video/i.test(r)) ?? null };
  if (found.subscribers || found.videos) return found;
  const count = (value, one, many) => (/^[\d.,]+\s?[KMB]?$/i.test(value) ? `${value} ${value === '1' ? one : many}` : null);
  for (const part of (metadata?.metadata_rows || []).flatMap((r) => r.metadata_parts || [])) {
    const whole = text(part.text) ?? '';
    const icon = (part.text?.runs || []).map((r) => r.attachment).find((a) => a && JSON.stringify(a.element ?? null).includes('_VIDEO'));
    if (!icon || !(icon.startIndex >= 0)) continue;
    return { subscribers: count(whole.slice(0, icon.startIndex).trim(), 'subscriber', 'subscribers'), videos: count(whole.slice(icon.startIndex).trim(), 'video', 'videos') };
  }
  return found;
}

async function channel({ id }) {
  const ch = await (await yt()).getChannel(id);
  const h = ch.header?.content ?? ch.header ?? {};
  const rows = (h.metadata?.metadata_rows || []).flatMap((r) => (r.metadata_parts || []).map((p) => text(p.text)).filter(Boolean));
  const counts = channelCounts(h.metadata, rows);
  const tab = await ch.getVideos();
  return {
    id: ch.metadata?.external_id ?? id,
    name: ch.metadata?.title ?? text(h.title) ?? '',
    handle: rows.find((r) => r.startsWith('@')) ?? null,
    subscriberCount: counts.subscribers,
    videoCount: counts.videos,
    description: channelDescription(ch),
    avatar: thumb(h.image?.avatar?.image) ?? thumb(ch.metadata?.avatar),
    banner: thumb(h.banner?.image),
    videos: videos(tab.videos),
    next: stash(tab),
  };
}

// The channel behind an @handle (as written in a description or a comment), or null.
async function channelForHandle({ handle }) {
  const name = String(handle || '').replace(/^@/, '');
  if (!/^[A-Za-z0-9_.-]{3,30}$/.test(name)) return { id: null };
  const endpoint = await (await yt()).resolveURL(`https://www.youtube.com/@${name}`);
  const id = endpoint?.payload?.browseId ?? null;
  return { id: typeof id === 'string' && id.startsWith('UC') ? id : null };
}

// One of a channel's tabs (videos or Shorts), sorted Latest, Popular or Oldest. The channel object is
// kept a few minutes, so switching sort or tab costs one request.
const channelCache = new Map();
async function channelTab({ id, tab, sort }) {
  let entry = channelCache.get(id);
  if (!entry || Date.now() - entry.at > 5 * 60 * 1000) {
    entry = { at: Date.now(), ch: await (await yt()).getChannel(id) };
    keepNewest(channelCache, id, entry, 8);
  }
  let list = tab === 'shorts' ? await entry.ch.getShorts() : await entry.ch.getVideos();
  if (sort && sort !== 'Latest' && (list.filters || []).includes(sort)) list = await list.applyFilter(sort);
  const items = tab === 'shorts' ? (list.videos || []).map((v) => (v.type === 'ShortsLockupView' ? mapShortsLockup(v) : mapVideo(v))).filter(Boolean)
                                 : videos(list.videos);
  return { videos: items, next: stash(list) };
}

// A YouTube playlist: its title, who made it, its description and its videos (up to `limit`: all of them, up to 2,000,
// to import it; the first page or two to show it).
async function playlist({ id, limit = 2000, withShorts }) {
  let page = await (await yt()).getPlaylist(id);
  const title = text(page.info?.title) || 'Playlist';
  const author = page.info?.author?.name ?? null;
  // What its maker wrote about it, when there's anything.
  const description = text(page.info?.description)?.trim() || null;
  const all = [];
  const seen = new Set();
  let empty = 0;
  for (;;) {
    const before = all.length;
    for (const v of videos(page.videos, withShorts)) if (!seen.has(v.id)) { seen.add(v.id); all.push(v); }
    // (A page with nothing new on it twice over would be asked about for ever.)
    empty = all.length === before ? empty + 1 : 0;
    if (!page.has_continuation || all.length >= limit || empty > 1) break;
    page = await page.getContinuation();
  }
  const count = text(page.info?.total_items);
  return { title, author, videos: all, ...(count ? { videoCount: count } : {}), ...(description ? { description } : {}) };
}

// Up to fifty videos in one question: their lengths, titles, channels and views. YouTube makes a passing playlist of
// any videos it's given, and says of each what it says of any playlist's. (Asked one by one, that was a question
// apiece, of the kind YouTube refuses first.) `gone`: the ones it wouldn't have in a list, private or removed.
async function several({ ids }) {
  const found = [], gone = [];
  let parts = [[...new Set(ids)].filter((id) => /^[\w-]{11}$/.test(id)).slice(0, 50)].filter((part) => part.length);
  // One it won't have leaves the others without a list: then each half is asked for, down to the one. (So many
  // times, and no more: what's left is asked for another day.)
  for (let tries = 0; parts.length && tries < 14; tries++) {
    const part = parts.shift();
    const list = await passingList(part);
    if (list) {
      const asked = new Set(part);
      found.push(...(await playlist({ id: list, limit: part.length + 1, withShorts: true })).videos.filter((v) => asked.has(v.id)));
    } else if (part.length === 1) {
      gone.push(part[0]);
    } else {
      const half = Math.ceil(part.length / 2);
      parts = [part.slice(0, half), part.slice(half), ...parts];
    }
  }
  return { videos: found, gone };
}

// The passing playlist's ID, from where YouTube sends a request for these videos (the page there isn't fetched).
async function passingList(ids) {
  // (One alone gets no list. With YouTube's first video beside it, which won't be going anywhere, it does.)
  const together = ids.length === 1 ? [...ids, 'jNQXAC9IVRw'] : ids;
  const response = await nativeFetch(`https://www.youtube.com/watch_videos?video_ids=${together.join(',')}`, {
    method: 'HEAD', headers: { 'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15', cookie: 'SOCS=CAI' },
  });
  const place = response.headers.get('location');
  // (Sent anywhere but to a video, a page to prove who you are say, it's a refusal, and tells nothing of these videos.)
  if (!place || !/^(https?:\/\/(www\.|m\.)?youtube\.com)?\/watch\?/.test(place)) throw new Error(`Request for several videos failed with status code ${place ? 429 : response.status}`);
  return /[?&]list=([\w-]+)/.exec(place)?.[1] ?? null;
}

async function channelVideos({ token }) {
  const feed = await more(token);
  const items = (feed.videos || feed.contents?.contents || []).map((v) => (v?.type === 'ShortsLockupView' ? mapShortsLockup(v) : mapVideo(v?.content ?? v))).filter(Boolean);
  return { videos: items, next: stash(feed) };
}

const info = async () => ({ youtubei: globalThis.__youtubei?.version ?? null });
// Debug: where in the raw watch response does a phrase occur?
async function findInInfo({ id, phrase, client }) {
  const info = client && client.length ? await (await yt()).getBasicInfo(id, { client }) : await (await yt()).getInfo(id);
  const hits = [];
  const walk = (node, path, depth) => {
    if (hits.length > 12 || depth > 40 || node == null) return;
    if (typeof node === 'string') { if (node.includes(phrase)) hits.push(path + ' = ' + node.slice(0, 120)); return; }
    if (typeof node !== 'object') return;
    for (const k of Object.keys(node)) walk(node[k], path + '.' + k, depth + 1);
  };
  walk(info.page, 'page', 0);
  walk({ secondary: info.secondary_info, primary: info.primary_info }, 'parsed', 0);
  return { hits };
}

const engine = { configure, channelForHandle, channelTab, playlist, several, findInInfo, info, search, suggestions, video, musicRadio, watchExtras, category, videoKind, captionTracks, comments, replies, channel, channelVideos };
globalThis.engine = engine;

globalThis.__engineCall = (callId, fn, jsonArgs) => {
  Promise.resolve()
    .then(() => {
      if (!engine[fn]) throw new Error(`Unknown engine function ${fn}`);
      return engine[fn](JSON.parse(jsonArgs || '{}'));
    })
    // (Made into text in a step of its own: were that to fail, it's an error like any other, not a call left waiting.)
    .then((result) => JSON.stringify(result))
    .then(
      (json) => globalThis.__hostDone(callId, json),
      (error) => globalThis.__hostError(callId, String(error?.message || error)),
    );
};
