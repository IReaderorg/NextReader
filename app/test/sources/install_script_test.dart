import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/script_files/script_files.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/install_script.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'registry.dart' show MemoryStore;
import 'script_registry_test.dart' show listingJson;

class Cache implements ScriptFiles {
  int requests = 0, saves = 0;
  List<Set<String>> collections = [];
  Uint8List bytes = utf8.encode('exports.default={id:"Books_en"};');
  @override
  Future<Uint8List> fetch(Uri uri) async {
    requests++;
    return bytes;
  }

  @override
  Future<void> save(ScriptIdentity identity, Uint8List bytes) async {
    expect(identity.sha256, await scriptDigest(bytes));
    saves++;
  }

  @override
  Future<void> collect(Set<String> keep) async {
    collections.add(keep);
  }

  @override
  Future<String> readScript(Source source) async => utf8.decode(bytes);
}

void main() {
  test('review downloads without executing or granting, approval binds bytes and exact sites, stale reviews and private origins cannot install', () async {
    final files = Cache();
    final registry = SourceRegistry(MemoryStore());
    final installer = InstallScript(
      registry,
      files,
      digest: scriptDigest,
      available: () async => true,
    );
    final listing = decodeSources(listingJson).extensions.single;
    final review = await installer.review(listing, null);
    expect(files.requests, 1);
    expect(files.saves, 0);
    expect(registry.entries, isEmpty);
    await expectLater(
      installer.approve(review, ['https://127.0.0.1']),
      throwsA(isA<SourceFailure>()),
    );
    expect(files.saves, 0);
    final installed = await installer.approve(review, [
      'https://reading.example.org/',
    ]);
    expect(installed.script!.origins, ['https://reading.example.org']);
    expect(installed.script!.sha256, review.sha256);
    expect(registry.find(listing.id)!.enabled, isTrue);
    final update = await installer.review(listing, null);
    await registry.enable(listing.id, false);
    await expectLater(
      installer.approve(update, ['https://reading.example.org']),
      throwsA(isA<SourceFailure>()),
    );
    expect(registry.entries.single.enabled, isFalse);
    await installer.uninstall(listing.id);
    expect(registry.entries, isEmpty);
    expect(files.collections.last, isEmpty);
  });
}
