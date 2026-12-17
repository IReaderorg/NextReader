// From app, run dart --packages=.dart_tool/package_config.json
// ../tool/sources/check_ports.dart. Pass --live to request public pages.
import 'dart:convert';
import 'dart:io';

import '../../app/lib/features/sources/data/html_catalog.dart';
import '../../app/lib/features/sources/data/source_codec.dart';
import '../../app/lib/features/sources/data/source_http.dart';
import '../../app/lib/features/sources/domain/source.dart';

const _blobs = {
  'sources/en/mydramanovel/main/src/ireader/mydramanovel/MyDamaNovel.kt':
      '1f7022d3e28f17111816a10fc0a18ebd518cb3e7',
  'sources/en/mydramanovel/build.gradle.kts':
      'd7a172e6f4482730e28a3288ca4c1539544fdc74',
  'sources/fr/noveldeglace/main/src/ireader/noveldeglace/NovelDeGlace.kt':
      '4471bdfa879b375ff42d42d9c45ace4b727f6734',
  'sources/fr/noveldeglace/build.gradle.kts':
      'dc28914d90da6c5a125a2ca25fa44d838718bcd0',
};
const _indexRevision = '13c305b18d6061dd185095f1d468b28d2ab76f1e';
const _samples = {'ireader.mydramanovel.en': 3, 'ireader.noveldeglace.fr': 1};

Future<String> _git(List<String> args) async {
  final parent = File.fromUri(Platform.script).parent.parent.parent.parent;
  final result = await Process.run('git', [
    '-C',
    '${parent.path}/IReader-extensions',
    ...args,
  ], stdoutEncoding: utf8);
  if (result.exitCode != 0)
    throw StateError(
      'Missing sibling IReader-extensions checkout or repository snapshot.',
    );
  return (result.stdout as String).trim();
}

Future<void> main(List<String> arguments) async {
  if (arguments.isNotEmpty &&
      (arguments.length != 1 || arguments.single != '--live')) {
    throw ArgumentError('Use --live for optional site checks.');
  }
  for (final item in _blobs.entries) {
    if (await _git(['rev-parse', 'HEAD:${item.key}']) != item.value) {
      throw StateError(
        'Review upstream changes to ${item.key} before trusting this port.',
      );
    }
  }
  final json = await _git(['show', '$_indexRevision:index.min.json']);
  final review = decodeSources(json);
  if (review.rejected != 0 ||
      review.sources.length != _samples.length ||
      review.extensions.length + review.sources.length != 165) {
    throw StateError(
      'Index coverage changed. Review supported and unavailable editions.',
    );
  }
  final catalog = HtmlCatalog(load: SourceHttp().get);
  for (final source in review.sources) {
    final item = source.edition!;
    final sample = _samples[item.packageName];
    if (sample == null)
      throw StateError('Unexpected package ${item.packageName}');
    stdout.writeln(
      '${item.packageName} ${item.version} ${item.id} ${source.base.host}',
    );
    if (arguments.isEmpty) continue;
    try {
      final books = await catalog.browse(source, '', 1);
      if (books.length <= sample)
        throw const SourceFailure('Too few series for the sample.');
      final detail = await catalog.details(source, books[sample]);
      if (detail.chapters.length <= sample)
        throw const SourceFailure('Too few chapters for the sample.');
      final text = await catalog.read(source, detail.chapters[sample]);
      stdout.writeln(
        '${books.length} titles, ${detail.chapters.length} chapters, ${text.length} characters.',
      );
    } on SourceFailure catch (error) {
      stderr.writeln('${source.name} failed. ${error.message}');
      exitCode = 1;
    }
  }
}
