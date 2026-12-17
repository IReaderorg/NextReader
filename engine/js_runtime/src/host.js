(resolveUrl => {
  const exports = Object.create(null);
  const module = {exports};
  const stringify = JSON.stringify;
  const parse = JSON.parse;
  const console = Object.freeze({log() {}, warn() {}, error() {}, debug() {}, info() {}});
  delete globalThis.Atomics;
  delete globalThis.SharedArrayBuffer;

  class URLSearchParams {
    constructor(init = '') {
      this.items = [];
      if (typeof init === 'string') {
        const decode = s => decodeURIComponent(s.replace(/\+/g, ' '));
        for (const pair of init.replace(/^\?/, '').split('&')) {
          if (!pair) continue;
          const [key, ...rest] = pair.split('=');
          this.append(decode(key), decode(rest.join('=')));
        }
      } else {
        const pairs = init[Symbol.iterator] ? init : Object.entries(init);
        for (const [key, value] of pairs) this.append(key, value);
      }
    }
    append(k, v) { this.items.push([String(k), String(v)]); }
    get(k) { return this.items.find(([key]) => key === String(k))?.[1] ?? null; }
    has(k) { return this.get(k) !== null; }
    delete(k) { this.items = this.items.filter(([key]) => key !== String(k)); }
    set(k, v) { this.delete(k); this.append(k, v); }
    toString() {
      const encode = s => encodeURIComponent(s).replace(/%20/g, '+').replace(
        /[!'()~]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase());
      const parts = [];
      for (const [key, value] of this.items) parts.push(encode(key) + '=' + encode(value));
      return parts.join('&');
    }
    [Symbol.iterator]() { return this.items[Symbol.iterator](); }
  }
  class URL {
    constructor(input, base) {
      const json = resolveUrl(String(input), base == null ? '' : String(base));
      if (!json) throw new TypeError('Invalid URL');
      Object.assign(this, parse(json));
      this.searchParams = new URLSearchParams(this.search);
    }
    toString() { return this.href; }
  }

  class Headers {
    constructor(input = {}) {
      this.values = Object.create(null);
      const entries = input instanceof Headers || Array.isArray(input)
        ? input : Object.entries(input);
      for (const [key, value] of entries) this.set(key, value);
    }
    get(key) { return this.values[String(key).toLowerCase()] ?? null; }
    has(key) { return this.get(key) !== null; }
    set(key, value) { this.values[String(key).toLowerCase()] = String(value); }
    append(key, value) {
      this.set(key, this.has(key) ? this.get(key) + ', ' + value : value);
    }
    [Symbol.iterator]() { return Object.entries(this.values)[Symbol.iterator](); }
  }

  // Only data crosses the VM boundary. The host enforces all limits and
  // permissions independently, even if the plugin mutates JS prototypes.
  const pending = [];
  function fetch(input, options = {}) {
    return new Promise(resolve => {
      const request = stringify({
        url: String(input), method: String(options.method ?? 'GET').toUpperCase(),
        headers: new Headers(options.headers ?? {}).values,
        body: options.body == null ? null : String(options.body),
      });
      pending.push({request, resolve});
    });
  }

  Object.assign(globalThis, {exports, module, console, Headers, fetch, URL, URLSearchParams});
  return {
    poll: () => pending[0]?.request ?? null,
    resume(url, status, headers, body) {
      pending.shift().resolve({
        url, status, ok: status >= 200 && status < 300,
        headers: new Headers(headers),
        text: async () => body, json: async () => parse(body),
      });
    },
    async invoke(id, method, args, cap) {
      // Some bundles assign module.exports = this after exports.default.
      const plugin = exports.default ?? module.exports?.default ?? module.exports;
      if (!plugin || plugin.id !== id) return '!';
      if (typeof plugin[method] !== 'function') return '?';
      if (method === 'popularNovels') args[1].filters = plugin.filters ?? {};
      const result = await plugin[method](...args);
      const json = stringify(result);
      if (json === undefined) return '';
      return json.length > cap ? '#' : json;
    },
  };
})
