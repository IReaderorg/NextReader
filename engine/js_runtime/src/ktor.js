// Minimal browser surface consumed by Kotlin's Ktor JS transport.
// These helpers run inside the same limited VM. All requests still use host.fetch.
(() => {
  const request = globalThis.fetch;
  const bytesPerChunk = 32768;
  const maxBytes = 4 << 20;
  const fromBytes = String.fromCharCode;
  const quote = escape;
  const unquote = unescape;

  class TextEncoder {
    get encoding() { return 'utf-8'; }
    encode(value = '') {
      const text = String(value);
      if (text.length > maxBytes) throw RangeError('Text too large');
      const binary = unquote(encodeURIComponent(text));
      if (binary.length > maxBytes) throw RangeError('UTF-8 too large');
      const bytes = new Uint8Array(binary.length);
      for (let i = 0; i < bytes.length; i++) bytes[i] = binary.charCodeAt(i);
      return bytes;
    }
  }

  class TextDecoder {
    constructor(encoding = 'utf-8', options = {}) {
      if (!/^utf-?8$/i.test(encoding)) throw RangeError('Unsupported text encoding');
      this.encoding = 'utf-8';
      this.ignoreBOM = !!options.ignoreBOM;
      this.fatal = !!options.fatal;
    }
    decode(value = new Uint8Array(), options = {}) {
      if (options.stream) throw TypeError('Streaming text decode is unavailable');
      const bytes = ArrayBuffer.isView(value)
        ? new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
        : new Uint8Array(value);
      if (bytes.length > maxBytes) throw RangeError('UTF-8 too large');
      const parts = [];
      for (let i = 0; i < bytes.length; i += 2048) {
        parts.push(fromBytes(...bytes.subarray(i, i + 2048)));
      }
      const text = decodeURIComponent(quote(parts.join('')));
      return !this.ignoreBOM && text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
    }
  }

  class AbortController {
    constructor() { this.signal = {aborted: false}; }
    abort() { this.signal.aborted = true; }
  }
  Headers.prototype.forEach = function(callback, receiver) {
    for (const [key, value] of this) callback.call(receiver, value, key, this);
  };

  async function fetch(input, init = {}) {
    const check = () => {
      if (init.signal?.aborted) throw Error('Aborted');
    };
    check();
    let body = init.body;
    if (ArrayBuffer.isView(body) || body instanceof ArrayBuffer) {
      body = new TextDecoder().decode(body);
    }
    const response = await request(input, {method: init.method, headers: init.headers, body});
    check();
    response.statusText = response.status === 200 ? 'OK' : '';
    let locked = false;
    response.body = {
      getReader() {
        if (locked) throw TypeError('Response body is locked');
        locked = true;
        let offset = 0;
        let bytes;
        return {
          async read() {
            check();
            bytes ??= new TextEncoder().encode(await response.text());
            if (offset >= bytes.length) return {done: true};
            const value = bytes.subarray(offset, offset + bytesPerChunk);
            offset += value.length;
            return {done: false, value};
          },
          async cancel() { bytes = new Uint8Array(); },
        };
      },
    };
    return response;
  }

  Object.assign(globalThis, {fetch, TextEncoder, TextDecoder, AbortController});
})();
