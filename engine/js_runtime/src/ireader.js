// Kotlin/JS bundles publish a selected initializer and JSON-string SourceBridge.
// Capture codecs before the untrusted module runs. Never evaluate an index field.
(initializer => {
  const parse = JSON.parse;
  const stringify = JSON.stringify;
  const isArray = Array.isArray;
  const own = Object.hasOwn;
  const invalid = {};
  const tooLarge = {};
  const unsupported = {};

  function book(info) {
    return {name: info?.title, path: info?.key, cover: info?.cover};
  }

  // The host expects inert HTML. getContentText returns plain text, not markup.
  function paragraphs(pages, cap) {
    if (!isArray(pages) || pages.length > 10000) throw invalid;
    let result = '';
    for (const page of pages) {
      if (typeof page !== 'string') throw invalid;
      if (!page.trim()) continue;
      const text = page.replace(/&/g, '&amp;').replace(/</g, '&lt;')
        .replace(/>/g, '&gt;').replace(/\r\n?|\n/g, '<br>');
      if (result.length + text.length + 7 > cap) throw tooLarge;
      result += '<p>' + text + '</p>';
    }
    return result;
  }

  return async (id, method, args, cap) => {
    const root = globalThis.IReaderSources ?? module.exports;
    const exports = root && own(root, initializer) ? root : globalThis;
    if (!own(exports, initializer) || typeof exports[initializer] !== 'function') return '!';
    // Generated initializers are synchronous. Validate before yielding to the
    // event loop, so a mismatched bundle cannot drain a queued request.
    const meta = exports[initializer]();
    if (!meta || meta.id !== id || meta.registered !== true) return '!';
    const bridge = root?.SourceBridge ?? globalThis.SourceBridge;
    if (!bridge) return '!';

    async function read(name, ...params) {
      if (typeof bridge[name] !== 'function') throw unsupported;
      const raw = await bridge[name](id, ...params);
      if (typeof raw !== 'string') throw invalid;
      if (raw.length > cap) throw tooLarge;
      try { return parse(raw); } catch { throw invalid; }
    }

    try {
      let result;
      if (method === 'searchNovels' || method === 'popularNovels') {
        const page = method === 'searchNovels'
          ? await read('search', ...args)
          : await read(args[1].showLatestNovels ? 'getLatest' : 'getPopular', args[0]);
        if (!isArray(page?.mangas) || page.mangas.length > 500) throw invalid;
        result = page.mangas.map(book);
      } else if (method === 'parseNovel') {
        const info = await read('getBookDetails', stringify({key: args[0], title: ''}));
        if (typeof info?.key !== 'string' || !info.key || typeof info.title !== 'string' ||
            !info.title.trim()) throw invalid;
        const chapters = await read('getChapters', stringify(info));
        if (!isArray(chapters) || chapters.length > 10000) throw invalid;
        result = {
          ...book(info), author: info.author, summary: info.description,
          chapters: chapters.map(chapter => ({
            path: chapter?.key, name: chapter?.name,
            chapterNumber: chapter?.number >= 0 ? chapter.number : null,
          })),
        };
      } else if (method === 'parseChapter') {
        const pages = await read('getContentText', stringify({key: args[0], name: ''}));
        result = paragraphs(pages, cap);
      } else {
        return '?';
      }
      const json = stringify(result);
      return json.length > cap ? '#' : json;
    } catch (error) {
      if (error === unsupported) return '?';
      if (error === invalid) return '';
      if (error === tooLarge) return '#';
      throw error;
    }
  };
})
