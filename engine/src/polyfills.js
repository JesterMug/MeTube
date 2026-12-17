// Web APIs that youtubei.js expects but a bare JavaScriptCore context lacks (Apple TV has no
// WebKit, so the engine runs in plain JSC on every platform). Each polyfill is only installed
// when the API is missing, so the same bundle also runs unchanged under Node for `npm test`.
//
// Host hooks provided by Swift (JSCEngine.swift):
//   __hostLog(level, message)
//   __hostSetTimer(id, ms)        → host later calls __timerFire(id)
//   __hostRandomBytes(count)      → array of random byte values
import 'core-js/actual/url';
import 'core-js/actual/url-search-params';
import 'core-js/actual/structured-clone';

const g = globalThis;
g.window ??= g;
g.self ??= g;

// console
if (!g.console) {
  const log = (level) => (...args) => g.__hostLog?.(level, args.map((a) => (typeof a === 'string' ? a : safeString(a))).join(' '));
  g.console = { log: log('log'), info: log('info'), debug: log('debug'), warn: log('warn'), error: log('error'), trace() {} };
}
function safeString(v) {
  try { return v instanceof Error ? `${v.name}: ${v.message}` : JSON.stringify(v); } catch { return String(v); }
}

// timers
if (!g.setTimeout) {
  const timers = new Map();
  let nextId = 1;
  g.__timerFire = (id) => {
    const timer = timers.get(id);
    if (!timer) return;
    if (timer.repeat) g.__hostSetTimer(id, timer.ms); else timers.delete(id);
    timer.fn();
  };
  const schedule = (fn, ms, args, repeat) => {
    const id = nextId++;
    timers.set(id, { fn: () => fn(...args), ms: Math.max(0, +ms || 0), repeat });
    g.__hostSetTimer(id, Math.max(0, +ms || 0));
    return id;
  };
  g.setTimeout = (fn, ms, ...args) => schedule(fn, ms, args, false);
  g.setInterval = (fn, ms, ...args) => schedule(fn, ms, args, true);
  g.clearTimeout = g.clearInterval = (id) => { timers.delete(id); };
}
g.queueMicrotask ??= (fn) => { Promise.resolve().then(fn); };

// base64
if (!g.btoa) {
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  g.btoa = (input) => {
    const s = String(input);
    let out = '';
    for (let i = 0; i < s.length; i += 3) {
      const a = s.charCodeAt(i), b = s.charCodeAt(i + 1), c = s.charCodeAt(i + 2);
      if (a > 255 || b > 255 || c > 255) throw new Error('btoa: character out of range');
      const n = (a << 16) | ((b || 0) << 8) | (c || 0);
      out += chars[(n >> 18) & 63] + chars[(n >> 12) & 63] + (i + 1 < s.length ? chars[(n >> 6) & 63] : '=') + (i + 2 < s.length ? chars[n & 63] : '=');
    }
    return out;
  };
  const lookup = new Map([...chars].map((c, i) => [c, i]));
  g.atob = (input) => {
    const s = String(input).replace(/[\s=]/g, '').replace(/-/g, '+').replace(/_/g, '/');
    let out = '', buffer = 0, bits = 0;
    for (const c of s) {
      const v = lookup.get(c);
      if (v === undefined) throw new Error('atob: invalid character');
      buffer = (buffer << 6) | v;
      bits += 6;
      if (bits >= 8) { bits -= 8; out += String.fromCharCode((buffer >> bits) & 255); }
    }
    return out;
  };
}

// UTF-8 text encoding
if (!g.TextEncoder) {
  g.TextEncoder = class TextEncoder {
    get encoding() { return 'utf-8'; }
    encode(str = '') {
      const bin = unescape(encodeURIComponent(String(str)));
      const out = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
      return out;
    }
  };
}
if (!g.TextDecoder) {
  g.TextDecoder = class TextDecoder {
    constructor(label = 'utf-8') { this.encoding = String(label).toLowerCase(); }
    decode(input) {
      if (!input) return '';
      const bytes = input instanceof Uint8Array ? input : ArrayBuffer.isView(input)
        ? new Uint8Array(input.buffer, input.byteOffset, input.byteLength) : new Uint8Array(input);
      let bin = '';
      for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      if (this.encoding !== 'utf-8' && this.encoding !== 'utf8') return bin;
      try { return decodeURIComponent(escape(bin)); } catch { return bin; }
    }
  };
}

// crypto (randomness only; youtubei.js needs subtle.digest only for signed-in sessions, unused here)
if (!g.crypto) {
  const randomBytes = (n) => g.__hostRandomBytes?.(n) ?? Array.from({ length: n }, () => Math.floor(Math.random() * 256));
  g.crypto = {
    getRandomValues(array) {
      const bytes = randomBytes(array.byteLength);
      new Uint8Array(array.buffer, array.byteOffset, array.byteLength).set(bytes);
      return array;
    },
    randomUUID() {
      const b = g.crypto.getRandomValues(new Uint8Array(16));
      b[6] = (b[6] & 0x0f) | 0x40;
      b[8] = (b[8] & 0x3f) | 0x80;
      const h = [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
      return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
    },
    subtle: { digest() { return Promise.reject(new Error('crypto.subtle is not available')); } },
  };
}

// Fetch API classes (the network itself is done by the host; see nativeFetch in engine.js)
if (!g.Headers) {
  g.Headers = class Headers {
    #map = new Map();
    constructor(init) {
      if (!init) return;
      if (init instanceof Headers || typeof init.forEach === 'function' && !Array.isArray(init)) init.forEach((v, k) => this.append(k, v));
      else if (Array.isArray(init)) for (const [k, v] of init) this.append(k, v);
      else for (const k of Object.keys(init)) this.append(k, init[k]);
    }
    append(k, v) { k = String(k).toLowerCase(); const cur = this.#map.get(k); this.#map.set(k, cur != null ? `${cur}, ${v}` : String(v)); }
    set(k, v) { this.#map.set(String(k).toLowerCase(), String(v)); }
    get(k) { return this.#map.get(String(k).toLowerCase()) ?? null; }
    has(k) { return this.#map.has(String(k).toLowerCase()); }
    delete(k) { this.#map.delete(String(k).toLowerCase()); }
    forEach(cb, thisArg) { for (const [k, v] of this.#map) cb.call(thisArg, v, k, this); }
    *entries() { yield* this.#map.entries(); }
    *keys() { yield* this.#map.keys(); }
    *values() { yield* this.#map.values(); }
    [Symbol.iterator]() { return this.entries(); }
  };
}

const toBytes = (body) => {
  if (body == null) return new Uint8Array(0);
  if (typeof body === 'string') return new g.TextEncoder().encode(body);
  if (body instanceof ArrayBuffer) return new Uint8Array(body);
  if (ArrayBuffer.isView(body)) return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
  if (body instanceof g.URLSearchParams) return new g.TextEncoder().encode(body.toString());
  if (body instanceof g.Blob) return body._bytes;
  return new g.TextEncoder().encode(String(body));
};

if (!g.Blob) {
  g.Blob = class Blob {
    constructor(parts = [], options = {}) {
      const chunks = parts.map(toBytes);
      const out = new Uint8Array(chunks.reduce((n, c) => n + c.length, 0));
      let o = 0;
      for (const c of chunks) { out.set(c, o); o += c.length; }
      this._bytes = out;
      this.type = options.type || '';
    }
    get size() { return this._bytes.length; }
    async arrayBuffer() { return this._bytes.slice().buffer; }
    async text() { return new g.TextDecoder().decode(this._bytes); }
  };
}
g.File ??= class File extends g.Blob { constructor(parts, name, options) { super(parts, options); this.name = name; } };
g.FormData ??= class FormData { constructor() { throw new Error('FormData is not supported'); } };
g.ReadableStream ??= class ReadableStream { constructor() { throw new Error('ReadableStream is not supported'); } };
// Some youtubei.js releases extend EventTarget (e.g. session and player event emitters).
g.Event ??= class Event {
  constructor(type, init = {}) { this.type = type; this.bubbles = !!init.bubbles; this.cancelable = !!init.cancelable; this.defaultPrevented = false; }
  preventDefault() { if (this.cancelable) this.defaultPrevented = true; }
  stopPropagation() {}
  stopImmediatePropagation() {}
};
g.EventTarget ??= class EventTarget {
  #listeners = new Map();
  addEventListener(type, fn, options) {
    if (!fn) return;
    const list = this.#listeners.get(type) ?? [];
    if (!list.some((l) => l.fn === fn)) list.push({ fn, once: typeof options === 'object' && !!options?.once });
    this.#listeners.set(type, list);
  }
  removeEventListener(type, fn) {
    const list = this.#listeners.get(type);
    if (list) this.#listeners.set(type, list.filter((l) => l.fn !== fn));
  }
  dispatchEvent(event) {
    for (const l of [...(this.#listeners.get(event.type) ?? [])]) {
      if (l.once) this.removeEventListener(event.type, l.fn);
      typeof l.fn === 'function' ? l.fn.call(this, event) : l.fn.handleEvent?.(event);
    }
    return !event.defaultPrevented;
  }
};
g.CustomEvent ??= class CustomEvent extends g.Event { constructor(type, init = {}) { super(type, init); this.detail = init.detail; } };

if (!g.AbortController) {
  class AbortSignal {
    aborted = false;
    reason = undefined;
    onabort = null;
    #listeners = new Set();
    addEventListener(type, fn) { if (type === 'abort') this.#listeners.add(fn); }
    removeEventListener(type, fn) { this.#listeners.delete(fn); }
    throwIfAborted() { if (this.aborted) throw this.reason; }
    _abort(reason) {
      if (this.aborted) return;
      this.aborted = true;
      this.reason = reason ?? new Error('Aborted');
      this.onabort?.({ type: 'abort' });
      for (const fn of this.#listeners) fn({ type: 'abort' });
    }
  }
  g.AbortSignal = AbortSignal;
  g.AbortController = class AbortController {
    signal = new AbortSignal();
    abort(reason) { this.signal._abort(reason); }
  };
}

class Body {
  // Text stays text until its bytes are asked for (they seldom are).
  _bytes(){
    if (this._body == null && this._text != null) this._body = toBytes(this._text);
    return this._body ?? new Uint8Array(0);
  }
  get bodyUsed() { return false; }
  async arrayBuffer() { return this._bytes().slice().buffer; }
  async text() { return this._text ?? new g.TextDecoder().decode(this._bytes()); }
  async json() { return JSON.parse(await this.text()); }
  async blob() { return new g.Blob([this._bytes()]); }
}

if (!g.Request) {
  g.Request = class Request extends Body {
    constructor(input, init = {}) {
      super();
      const from = input instanceof Request ? input : null;
      this.url = from ? from.url : String(input);
      this.method = (init.method || from?.method || 'GET').toUpperCase();
      this.headers = new g.Headers(init.headers || from?.headers);
      this.redirect = init.redirect || from?.redirect || 'follow';
      this.signal = init.signal || from?.signal || null;
      this.credentials = init.credentials || from?.credentials || 'same-origin';
      const body = init.body !== undefined ? init.body : from?._body;
      this._body = body == null ? null : toBytes(body);
    }
    get body() { return this._body; }
    clone() { return new Request(this); }
  };
}

if (!g.Response) {
  g.Response = class Response extends Body {
    constructor(body = null, init = {}) {
      super();
      if (typeof body === 'string') this._text = body;
      this._body = body == null || this._text != null ? null : toBytes(body);
      this.status = init.status ?? 200;
      this.statusText = init.statusText ?? '';
      this.headers = new g.Headers(init.headers);
      this.url = '';
      this.type = 'basic';
      this.redirected = false;
    }
    get ok() { return this.status >= 200 && this.status < 300; }
    get body() { return this._text != null ? this._bytes() : this._body; }
    clone() { const r = new Response(this._text ?? this._body, this); r.url = this.url; return r; }
  };
}
