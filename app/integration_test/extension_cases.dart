import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/downloads/data/queue_preferences.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/data/js_catalog/js_catalog.dart';
import 'package:nextreader/features/sources/data/js_worker/js_worker.dart';
import 'package:nextreader/features/sources/data/script_files/native.dart';
import 'package:nextreader/features/sources/data/script_files/script_files.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/install_script.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/source_catalog.dart';
import 'package:nextreader/features/sources/domain/use_cases.dart';

class _Storage implements SourceRepository {
  List<InstalledSource> entries = [];
  @override
  Future<List<InstalledSource>> load() async => entries;
  @override
  Future<void> save(List<InstalledSource> next) async => entries = next;
}

class _NeverHtml implements Catalog {
  @override
  Future<List<RemoteBook>> browse(Source s, String query, int page) =>
      throw StateError('HTML routing');
  @override
  Future<BookDetails> details(Source s, RemoteBook book) =>
      throw StateError('HTML routing');
  @override
  Future<String> read(Source s, RemoteChapter c) =>
      throw StateError('HTML routing');
}

const _lnReader = '''
  exports.default = {
    id:'Demo_en',
    async searchNovels(term,page) {
      const reply = await fetch('https://catalog.example.org/lookup');
      return [{name:term, path:await reply.text()}];
    },
    async parseNovel(path) {
      return {name:'Waves',path,author:'A. Tide',summary:'Salt',chapters:[{name:'One',path:path+'/one'}]};
    },
    async parseChapter(path) { return '<p>Snow 雪.</p><script>bad()</script>'; }
  };
''';

const _ireader = '''
  globalThis.initOcean=()=>({registered:true,id:'3970612267773145070'});
  globalThis.SourceBridge={
    async search(id,term,page) {
      const reply=await fetch('https://catalog.example.org/lookup');
      return JSON.stringify({mangas:[{key:await reply.text(),title:term}],hasNextPage:false});
    },
    async getBookDetails(id,data) {
      return JSON.stringify({...JSON.parse(data), title:'Waves',author:'A. Tide',description:'Salt'});
    },
    async getChapters(id,data) {
      return JSON.stringify([{key:'ocean/one',name:'One',number:1}]);
    },
    async getContentText(id,data) {return JSON.stringify(['Snow 雪.']);}
  };
''';

void extensionTests() {
  for (final kotlin in [false, true]) {
    final label = kotlin ? 'IReader JS' : 'LNReader';
    testWidgets(
      'install, browse, save, revoke and reopen an offline $label book through the packaged host',
      (tester) async {
        final dir = await Directory.systemTemp.createTemp(
          'nextreader-extension-',
        );
        addTearDown(() => dir.delete(recursive: true));
        final registry = SourceRegistry(_Storage());
        final calls = <Uri>[];
        final worker = JsWorker(
          broker: (request, token) async {
            calls.add(request.url);
            return const JsReply(status: 200, body: 'opaque.雪');
          },
        );
        addTearDown(worker.close);
        expect(await worker.available(), isTrue);
        final bytes = utf8.encode(kotlin ? _ireader : _lnReader);
        final files = NativeScriptFiles(
          support: () async => dir,
          visit: (uri, time, read) => read((
            status: 200,
            location: null,
            type: 'text/javascript',
            encoding: null,
            length: bytes.length,
            body: Stream.value(bytes),
          )),
        );
        final installer = InstallScript(
          registry,
          files,
          digest: scriptDigest,
          available: worker.available,
        );
        final listing = decodeSources(
          kotlin
              ? '''{"pkg":"ireader.example.en","name":"Ocean","id":3970612267773145070,"lang":"en","code":1,"version":"1.0","description":"","nsfw":false,"file":"bundle.js","initFunction":"initOcean"}'''
              : '''{"id":"Demo_en","name":"Demo","lang":"en","version":"1.0","url":"https://publisher.example.org/module.js"}''',
        ).extensions.single;
        final review = await installer.review(
          listing,
          Uri.parse('https://publisher.example.org/plugins.json'),
        );
        final source = await installer.approve(review, [
          'https://catalog.example.org',
        ]);
        expect(calls, isEmpty);
        final scripts = JsCatalog(
          registry: registry,
          worker: worker,
          readScript: files.readScript,
        );
        addTearDown(scripts.dispose);
        final catalog = SourceCatalog(
          html: _NeverHtml(),
          scripts: scripts,
          registry: registry,
        );
        final found = await FindBooks(catalog)([source], 'Waves', 1);
        expect(found.errors, isEmpty);
        expect(calls.single.toString(), 'https://catalog.example.org/lookup');
        final details = await catalog.details(
          source,
          found.matches.single.book,
        );
        expect(details.book.title, 'Waves');
        expect(details.chapters.single.title, 'One');
        final db = '${dir.path}/library.sqlite3';
        final library = NativeLibrary(database: db);
        final service = SourceLibrary(
          library,
          registry,
          catalog,
          QueuePreferences(null),
        );
        addTearDown(service.dispose);
        final book = await service.save(source, details, []);
        await service.readNow(book.id, 0, () => true);
        await installer.uninstall(source.id);
        await expectLater(
          catalog.read(source, details.chapters.single),
          throwsA(isA<SourceFailure>()),
        );
        final saved = await NativeLibrary(database: db).read(book.id, 0);
        expect(saved.text, contains('Snow 雪.'));
        expect(saved.text, isNot(contains('bad()')));
        expect(calls, hasLength(1));
        debugPrint('NextReader $label install and offline read passed');
      },
    );
  }
}
