// From app, run dart --packages=.dart_tool/package_config.json
// ../tool/sources/check_ports.dart. Pass --live to request public pages.
import 'dart:convert';
import 'dart:io';

import '../../app/lib/features/sources/data/html_catalog.dart';
import '../../app/lib/features/sources/data/source_codec.dart';
import '../../app/lib/features/sources/data/source_http.dart';
import '../../app/lib/features/sources/domain/source.dart';

const _blobs = {
  'annotations/src/commonMain/kotlin/tachiyomix/annotations/MadaraSource.kt':
      '9eddc6bf6087cca3484512d612ccda2df05627f6',
  'compiler/src/main/kotlin/ThemeSourceProcessor.kt':
      '650fcbaa7ea661e05fa4ef011587f5bd3d23c71c',
  'sources/multisrc/madara/armtl/src/ireader/armtl/ArMtl.kt':
      '60180aafce565c7a1173f7d22b470401b8593c40',
  'sources/multisrc/madara/bonnovel/src/ireader/bonnovel/BonNovel.kt':
      '527b871fec6f73020045020c89f41daadc017f34',
  'sources/multisrc/madara/boxnovel/src/ireader/boxnovel/BoxNovel.kt':
      'dc42370e080721d4328f3af1e7a973d5b91dfe1e',
  'sources/multisrc/madara/build.gradle.kts':
      'b53086aa34c88ce0f1f13798948bd6480b0bb9ae',
  'sources/multisrc/madara/clicknovel/src/ireader/clicknovel/ClickNovel.kt':
      'c5e6d644d3ed27bd3affa88ae79843e11cb35dcf',
  'sources/multisrc/madara/cratenovel/src/ireader/cratenovel/CrateNovel.kt':
      'f8322b30df307c48c5b8e572b73fa2f704866cf5',
  'sources/multisrc/madara/fantasyworldonline/src/ireader/fantasyworldonline/FantasyWorldOnline.kt':
      'e96809b11197e101448c046bece71a4eb12af5a0',
  'sources/multisrc/madara/fenrirtranslations/src/ireader/fenrirtranslations/FenrirTranslations.kt':
      '7271c383c966654acf7d1c54a7fce8714bc8f915',
  'sources/multisrc/madara/firstkissnovel/src/ireader/firstkissnovel/FirstKissNovel.kt':
      'b846dbf71e79becb2bd3c19d2eafd6ed8cbb4ac8',
  'sources/multisrc/madara/foxaholic/src/ireader/foxaholic/Foxaholic.kt':
      'b926f7ace29cc73102d85b9e68fd6c83cc0a73e7',
  'sources/multisrc/madara/freefullnovel/src/ireader/freefullnovel/FreeFullNovel.kt':
      'd97cf9b2ad36dee3a8564533a35e172ad3d6cc8b',
  'sources/multisrc/madara/freenovel/src/ireader/freenovel/Freenovel.kt':
      'bf10a2d827ea084da4a51af89f513a3a0d8fe89d',
  'sources/multisrc/madara/lightnovelheaven/src/ireader/lightnovelheaven/LightNovelHeaven.kt':
      '7d58435c3b7af4947cb952f07bff1c7ca27ded84',
  'sources/multisrc/madara/lnmtlfr/src/ireader/lnmtlfr/Lnmtlfr.kt':
      '3e862304b7584b8e0b6a1a9a4b400321cc1221a4',
  'sources/multisrc/madara/lunarletters/src/ireader/lunarletters/LunarLetters.kt':
      '7ce2e9b2e2a18d384a537c089f9cbacd47c0fb6b',
  'sources/multisrc/madara/main/src/ireader/madara/Madara.kt':
      '0727bc78e1a521502c8b9d6af9d8995acd44fffb',
  'sources/multisrc/madara/main/src/ireader/madara/Path.kt':
      '92921276d430ee7871b0bb864ad3f1099be754d3',
  'sources/multisrc/madara/massnovel/src/ireader/massnovel/MassNovel.kt':
      '0a07914999c7abd11d2425f6825eccf047fac950',
  'sources/multisrc/madara/meionovel/src/ireader/meionovel/MeioNovel.kt':
      '4bbd08b5b93cde75a5aa01e21acd6c402cf404e1',
  'sources/multisrc/madara/mixednovelnet/src/ireader/mixednovelnet/MixedNovelNet.kt':
      'afa94bda3980c81bb6e5395bfd55a6505beadb49',
  'sources/multisrc/madara/morenovel/src/ireader/morenovel/MoreNovel.kt':
      '8f1e86959cadb3577d3441eaa70dfdee7b624fbc',
  'sources/multisrc/madara/mtlnovelclub/src/ireader/mtlnovelclub/MTLNovelClub.kt':
      'ba1685f5ad9903cb694fe86dc186a01d7bfe4a27',
  'sources/multisrc/madara/myboxnovel/src/ireader/myboxnovel/MyBoxNovel.kt':
      '10b401a73c5dff95840ccc543bd3a038cb795412',
  'sources/multisrc/madara/mysticalseries/src/ireader/mysticalseries/MysticalSeries.kt':
      '150cf6ed24a0d192c2bb5f6504f357214e2a2630',
  'sources/multisrc/madara/neosekaitranslations/src/ireader/neosekaitranslations/Neosekaitranslations.kt':
      'e04978ff20c78b1e31071fa6fbb69bb23a032726',
  'sources/multisrc/madara/newnovelorg/src/ireader/newnovelorg/NewNovelOrg.kt':
      '044f2388f4128a65638c4f0069f7cbfa09607674',
  'sources/multisrc/madara/novel4up/src/ireader/novel4up/Novel4Up.kt':
      '4944cc2a411b22bf81a57d0e2cb725c3375fcb81',
  'sources/multisrc/madara/novelmultiverse/src/ireader/novelmultiverse/NovelMultiverse.kt':
      '4ea40045eb94d6b4c9f570fb1ed3ec697b00a44b',
  'sources/multisrc/madara/noveltranslate/src/ireader/noveltranslate/NovelTranslate.kt':
      '420646d0f34f7dcdef1de037f8457229099470dd',
  'sources/multisrc/madara/onekissnovel/src/ireader/onekissnovel/OneKissNovel.kt':
      'bef42b95acaf5aa047c805ac2b162d514017f10a',
  'sources/multisrc/madara/randomnovel/src/ireader/randomnovel/RandomNovel.kt':
      '46cf9ec968624eef76e28e5f1c033e414fe7a569',
  'sources/multisrc/madara/readwebnovels/src/ireader/readwebnovels/ReadWebNovels.kt':
      '82baa616e8ec8861653a26922fed8052a2660766',
  'sources/multisrc/madara/sleepytranslations/src/ireader/sleepytranslations/SleepyTranslations.kt':
      '2dc0da7f5beca92d39b6a9774d80edb96ca8af14',
  'sources/multisrc/madara/sonicmtl/src/ireader/sonicmtl/SonicMTL.kt':
      '33f41627ae193dd9d6300eedd4d35dec7e168481',
  'sources/multisrc/madara/turkcelightnovels/src/ireader/turkcelightnovels/TurkceLightNovels.kt':
      'f8c18513ab1cea136d0e0ace9c462b6696725f75',
  'sources/multisrc/madara/usefulnovel/src/ireader/usefulnovel/UsefulNovel.kt':
      'ad382b662143aaaad0aeb4446b8d83c2ae63c3b7',
  'sources/multisrc/madara/webnovelover/src/ireader/webnovelover/WebNovelLover.kt':
      '221158ac731d99042fc09fcce9fb3b9c0d481348',
  'sources/multisrc/madara/zetrotranslation/src/ireader/zetrotranslation/ZetroTranslation.kt':
      '4a15cd9a74543adea7ebbb721b949bb4656a2343',
  'sources/multisrc/madara/zinnovel/src/ireader/zinnovel/Zinnovel.kt':
      '33551e12549a5f58b9502a632d6b9326ed26a052',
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
const _samples = {
  'ireader.mydramanovel.en': 3,
  'ireader.noveldeglace.fr': 1,
  'ireader.armtl.ar': 0,
  'ireader.bonnovel.en': 0,
  'ireader.boxnovel.en': 0,
  'ireader.clicknovel.en': 0,
  'ireader.cratenovel.en': 0,
  'ireader.fantasyworldonline.en': 0,
  'ireader.fenrirtranslations.en': 0,
  'ireader.firstkissnovel.en': 0,
  'ireader.foxaholic.multi': 0,
  'ireader.freefullnovel.en': 0,
  'ireader.freenovel.en': 0,
  'ireader.lightnovelheaven.en': 0,
  'ireader.lnmtlfr.fr': 0,
  'ireader.lunarletters.en': 0,
  'ireader.massnovel.fr': 0,
  'ireader.meionovel.in': 0,
  'ireader.mixednovelnet.en': 0,
  'ireader.morenovel.in': 0,
  'ireader.mtlnovelclub.en': 0,
  'ireader.myboxnovel.en': 0,
  'ireader.mysticalseries.en': 0,
  'ireader.neosekaitranslations.en': 0,
  'ireader.newnovelorg.en': 0,
  'ireader.novel4up.ar': 0,
  'ireader.novelmultiverse.en': 0,
  'ireader.noveltranslate.en': 0,
  'ireader.onekissnovel.en': 0,
  'ireader.randomnovel.en': 0,
  'ireader.readwebnovels.en': 0,
  'ireader.sleepytranslations.en': 0,
  'ireader.sonicmtl.en': 0,
  'ireader.turkcelightnovels.tu': 0,
  'ireader.usefulnovel.en': 0,
  'ireader.webnovelover.en': 0,
  'ireader.zetrotranslation.en': 0,
  'ireader.zinnovel.en': 0,
};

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
  final tree = await _git(['ls-tree', '-r', 'HEAD', '--', ..._blobs.keys]);
  final actual = <String, String>{};
  for (final row in const LineSplitter().convert(tree)) {
    final fields = row.split('\t');
    if (fields.length == 2) actual[fields[1]] = fields.first.split(' ').last;
  }
  for (final item in _blobs.entries) {
    if (actual[item.key] != item.value) {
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
  final transport = SourceHttp();
  final catalog = HtmlCatalog(
    load: transport.get,
    postChapters: transport.postChapters,
  );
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
