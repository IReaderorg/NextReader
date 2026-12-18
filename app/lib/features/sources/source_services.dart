import 'dart:convert';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';

import '../downloads/domain/source_covers.dart';
import 'data/html_catalog.dart';
import 'data/js_worker/js_worker.dart';
import 'data/js_catalog/js_catalog.dart';
import 'data/script_files/script_files.dart';
import 'data/script_files/site_hints.dart';
import 'domain/install_script.dart';
import 'domain/source_catalog.dart';
import 'data/source_codec.dart';
import 'data/source_http.dart';
import 'data/script_files/stub.dart'
    if (dart.library.io) 'data/script_files/download.dart'
    show downloadScriptCover;
import 'data/source_store.dart';
import 'domain/registry.dart';
import 'domain/source.dart';

Future<T> _worker<T>(T Function() task) =>
    const bool.fromEnvironment('dart.library.io')
    ? Isolate.run(task)
    : Future.sync(task);

/// Shared by both tabs so install, disable and removal propagate immediately.
final sourceRegistry = SourceRegistry(PreferenceStore());
final _http = SourceHttp(scriptCover: downloadScriptCover);
final _jsWorker = JsWorker();
final _scriptFiles = ScriptFiles();
final scriptInstaller = InstallScript(
  sourceRegistry,
  _scriptFiles,
  digest: scriptDigest,
  inspectSites: (bytes) => _worker(() => scriptSites(bytes)),
  available: _jsWorker.available,
);
final sourceCovers = SourceCovers(
  (source, uri) => _http.getImage(uri, source: source),
);
final Catalog catalog = SourceCatalog(
  registry: sourceRegistry,
  html: HtmlCatalog(
    load: _http.get,
    onCover: sourceCovers.remember,
    postChapters: _http.postChapters,
    postSearch: _http.postSearch,
    postArchive: _http.postArchive,
    postListing: _http.postListing,
    worker: _worker,
  ),
  scripts: JsCatalog(
    registry: sourceRegistry,
    worker: _jsWorker,
    onCover: sourceCovers.remember,
    readScript: _scriptFiles.readScript,
  ),
);

const repositoryPresets = {
  'IReader': 'https://raw.githubusercontent.com/IReaderorg/IReader-extensions/repov2/index.min.json',
  'IReader JS': 'https://raw.githubusercontent.com/IReaderorg/IReader-extensions/repov2/js/js-index.min.json',
  'LNReader': 'https://raw.githubusercontent.com/kazemcodes/lnreader-plugins-unminified/refs/heads/repo/plugins/plugins.min.json',
};

Future<String?> pickSource() async {
  final file = await FilePicker.pickFile(
    dialogTitle: 'Open source JSON',
    type: FileType.custom,
    allowedExtensions: const ['json'],
  );
  if (file == null) return null;
  return utf8.decode(
    await readBounded(file.readAsByteStream(), maxManifestBytes),
  );
}

typedef Preview = ({SourceBatch batch, Uri? origin});

Future<Preview> previewSource(String input) async {
  final raw = input.trim();
  final origin =
      raw.startsWith('[') ||
          raw.startsWith('{') ||
          raw.startsWith('ireader://source?data=')
      ? null
      : sourceUrl(raw);
  final json = origin == null
      ? raw
      : await _http.get(origin, limit: maxManifestBytes);
  final decoded = json.length < 8192
      ? decodeSources(json)
      : await _worker(() => decodeSources(json));
  return (batch: decoded, origin: origin);
}
