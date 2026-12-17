import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/tracking.dart';
import 'decode.dart';

abstract interface class TrackingVault {
  Future<String?> read(String key);
  Future<void> replace(String key, String? value);
}

final class NativeTrackingVault implements TrackingVault {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      storageNamespace: 'nextreader_tracking',
      resetOnError: false,
    ),
  );
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> replace(String key, String? value) => value == null
      ? _storage.delete(key: key)
      : _storage.write(key: key, value: value);
}

/// The Windows implementation shares one encrypted map. Serialize all access
/// and replace the account and its book bindings together under one key.
final class TrackingStore implements TrackingRepository {
  TrackingStore(this._vault);
  final TrackingVault _vault;
  Future<void> _tail = Future.value();
  static const _maxLength = 1024 * 1024;
  static const _maxLinks = 2000;

  String _key(Tracker tracker) => 'nextreader.tracking.v1.${tracker.name}';

  Future<T> _access<T>(Future<T> Function() run) {
    final operation = _tail.then((_) async {
      try {
        return await run();
      } catch (_) {
        throw TrackIssue.storage;
      }
    });
    _tail = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  @override
  Future<TrackingState?> load(Tracker tracker) => _access(() async {
    final data = await _vault.read(_key(tracker));
    if (data == null) return null;
    if (data.length > _maxLength) throw TrackIssue.storage;
    if (data.length > 32768) return compute(_decode, (tracker, data));
    return _decode((tracker, data));
  });

  @override
  Future<void> save(Tracker tracker, TrackingState? state) => _access(() async {
    if (state == null) return _vault.replace(_key(tracker), null);
    if (state.links.length > _maxLinks) throw TrackIssue.storage;
    final data = state.links.length > 100
        ? await compute(_encode, (tracker, state))
        : _encode((tracker, state));
    if (data.length > _maxLength) throw TrackIssue.storage;
    await _vault.replace(_key(tracker), data);
  });

  static String _encode((Tracker, TrackingState) args) {
    final (tracker, state) = args;
    final user = state.account;
    return jsonEncode({
      'provider': tracker.name,
      'token': user.token,
      'id': user.id,
      'name': user.name,
      'origin': ?user.origin?.toString(),
      'books': [
        for (final entry in state.links.entries)
          {
            'book': entry.key,
            'id': entry.value.title.id,
            'title': entry.value.title.title,
            'total': entry.value.title.chapters,
            'auto': entry.value.automatic,
            if (entry.value.last case final last?)
              'reading': {
                'chapter': last.chapter,
                'status': last.status.name,
                'score': ?last.score,
              },
          },
      ],
    });
  }

  static TrackingState _decode((Tracker, String) args) {
    final (tracker, data) = args;
    final map = object(jsonDecode(data));
    final token = map['token'] as String;
    final raw = map['books'] as List<Object?>;
    if (map['provider'] != tracker.name ||
        !validToken(token) ||
        raw.length > _maxLinks ||
        (map['origin'] != null) != (tracker == Tracker.myNovelList)) {
      throw TrackIssue.storage;
    }
    final account = Account(
      token: token,
      id: identifier(map['id']),
      name: label(map['name']),
      origin: map['origin'] == null
          ? null
          : trustedServer(map['origin'] as String),
    );
    final links = <int, TrackingLink>{};
    for (final item in raw) {
      final row = object(item);
      final book = row['book'] as int;
      if (links.containsKey(book)) throw TrackIssue.storage;
      final title = TrackerTitle(
        identifier(row['id']),
        label(row['title']),
        chapters: count(row['total']),
      );
      final rec = row['reading'];
      Reading? last;
      if (rec != null) {
        final state = object(rec);
        last = Reading(
          chapter: count(state['chapter']),
          status: ReadingStatus.values.byName(state['status'] as String),
          score: score(state['score']),
        );
      }
      links[book] = TrackingLink(
        title,
        last,
        automatic: row['auto'] == true && last != null,
      );
    }
    return TrackingState(account, links);
  }
}
