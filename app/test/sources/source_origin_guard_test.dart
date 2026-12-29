import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/reader/presentation/source_illustrated_action.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/source_attachments.dart';
import 'package:omnira/features/sources/domain/source_illustrations.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/sources/presentation/source_attachments.dart';
import 'package:omnira/features/sources/presentation/source_recovery.dart';
import 'package:omnira/features/video/presentation/source_video_action.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Downloads extends Fake implements SourceLibrary {
  _Downloads(this.registry);

  @override
  final SourceRegistry registry;
}

class _OpenSecurity extends ChangeNotifier
    with Fake
    implements SecurityController {
  @override
  bool get sealed => false;

  @override
  int get coverSession => 0;
}

class _MediaRepository extends Fake
    implements
        SourceRepository,
        VideoSource,
        IllustratedSource,
        SourceAttachments {
  _MediaRepository(this.source);

  final Source source;
  int videoCalls = 0;
  int illustratedCalls = 0;
  int attachmentCalls = 0;

  @override
  Future<List<InstalledSource>> load() async => [
    InstalledSource(source, null, true),
  ];

  @override
  Future<List<PlaybackEpisode>> videos(Source source, Uri book) async {
    videoCalls++;
    return const [];
  }

  @override
  Future<List<IllustratedChapter>> illustratedChapters(
    Source source,
    Uri book,
  ) async {
    illustratedCalls++;
    return const [];
  }

  @override
  AttachmentRequest<SourceAttachmentCatalog> attachmentCatalog(
    Source source,
    Uri book, {
    required bool Function() active,
  }) {
    attachmentCalls++;
    return (
      result: Future.value((
        items: const <SourceAttachment>[],
        truncated: false,
      )),
      cancel: () async {},
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Source.sameOrigin guards relative, non-HTTP, and empty-host URIs', () {
    final source = Source(
      id: 'test.media',
      name: 'Media',
      base: Uri.https('media.example.test', '/'),
      language: 'en',
      version: 1,
      sha256: 'a' * 64,
    );
    expect(
      source.sameOrigin(Uri.parse('https://media.example.test/anime/1')),
      isTrue,
    );
    expect(
      source.sameOrigin(Uri.parse('https://other.example.test/anime/1')),
      isFalse,
    );
    expect(
      source.sameOrigin(Uri.parse('http://media.example.test/anime/1')),
      isFalse,
    );
    expect(source.sameOrigin(Uri.parse('/anime/holo-graffiti')), isFalse);
    expect(source.sameOrigin(Uri.parse('omnira://book/1')), isFalse);
    expect(source.sameOrigin(Uri.parse('https://')), isFalse);

    final schemelessBase = Source(
      id: 'test.relative',
      name: 'Relative',
      base: Uri.parse('/relative'),
      language: 'en',
      version: 1,
      sha256: 'a' * 64,
    );
    expect(
      schemelessBase.sameOrigin(Uri.parse('https://media.example.test/1')),
      isFalse,
    );
  });

  for (final (label, uri) in [
    ('relative path', Uri.parse('/anime/holo-graffiti')),
    ('custom scheme', Uri.parse('omnira://book/1')),
    ('empty host', Uri.parse('https://')),
  ]) {
    testWidgets(
      'media actions ignore $label book URLs without throwing Uri.origin StateError',
      (tester) async {
        final source = Source(
          id: 'test.media',
          name: 'Media',
          base: Uri.https('media.example.test', '/'),
          language: 'en',
          version: 1,
          sha256: 'a' * 64,
        );
        final repo = _MediaRepository(source);
        final security = _OpenSecurity();
        addTearDown(security.dispose);
        final reading = ReadingPreferences(null, restoreFont: false);
        addTearDown(reading.dispose);
        final match = (
          source: source,
          book: (title: 'Holo Graffiti', author: '', url: uri),
        );

        await tester.pumpWidget(
          SecurityScope(
            controller: security,
            child: ReadingScope(
              preferences: reading,
              child: DownloadScope(
                downloads: _Downloads(SourceRegistry(repo)),
                child: MaterialApp(
                  home: Scaffold(
                    body: Column(
                      children: [
                        SourceVideoAction.forSource(match: match),
                        SourceIllustratedAction.forSource(match: match),
                        SourceAttachmentAction.forSource(match: match),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(SourceRecovery), findsNothing);
        expect(repo.videoCalls, 0);
        expect(repo.illustratedCalls, 0);
        expect(repo.attachmentCalls, 0);
      },
    );
  }
}
