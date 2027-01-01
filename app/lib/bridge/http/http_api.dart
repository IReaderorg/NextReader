// JSON RPC client used by the Flutter web build. It mirrors the generated
// FFI API surface (`generated/api.dart`) so platform-neutral callers work on
// both native (FFI) and web (omnira-server HTTP).
// ignore_for_file: non_constant_identifier_names

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../features/reader/domain/reader_backdrop.dart'
    show ReaderBackdropStore;
import '../../shared/data/bounded_bytes.dart';
import 'backup_blob_io.dart'
    if (dart.library.js_interop) 'backup_blob_web.dart';
import 'wire_models.dart';

/// Error returned by the engine through the RPC envelope. `toString()` yields
/// the raw engine message so existing UI error handling shows it unchanged.
final class RpcFailure implements Exception {
  const RpcFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

String defaultServerBaseUrl() {
  const configured = String.fromEnvironment('OMNIRA_SERVER');
  if (configured.isNotEmpty) return configured.replaceAll(RegExp(r'/+$'), '');
  return Uri.base.origin;
}

final _sourceVisit = Object();

/// Keep cancellation with the individual asynchronous read. In particular,
/// concurrent global search calls cannot overwrite each other's selection.
Future<T> scopedSourceRead<T>(
  String visit,
  WasmSourceSelection selection,
  Future<T> Function() read, {
  Map<String, String>? labels,
}) => runZoned(read, zoneValues: {_sourceVisit: (visit, selection, labels)});

final class HttpApiClient {
  HttpApiClient({String? baseUrl, http.Client? client, this.onOperation})
    : baseUrl = baseUrl ?? defaultServerBaseUrl(),
      _client = client ?? http.Client();

  final String baseUrl;
  final http.Client _client;
  bool _documents = false;
  bool _shelfCovers = true;
  bool _recoveryChoices = false;
  bool _illustratedRecovery = false;
  static const _documentMethods = {
    'import_upload',
    'restore_backup_preview_upload',
    'restore_backup_checked_upload',
    'recover_legacy_preview_upload',
    'recover_portable_options_upload',
    'recover_portable_selected_upload',
    'recover_portable_illustrated_options_upload',
    'recover_portable_illustrated_selected_upload',
    'recover_legacy_checked_upload',
    'recover_legacy_selected_upload',
    'storage_clear_books_upload',
  };

  static Uint8List _frame(
    String method,
    Map<String, dynamic> params,
    List<int> bytes,
  ) {
    final fields = Map<String, dynamic>.of(params)..remove('data');
    final metadata = utf8.encode(
      jsonEncode({'method': method, 'params': fields}),
    );
    if (metadata.length > 16 * 1024) throw const RpcFailure('transfer.limit');
    if (bytes is! Uint8List && bytes.any((byte) => byte < 0 || byte > 255)) {
      throw const RpcFailure('transfer.invalid');
    }
    // Allocate the raw request once. The document never enters JSON.
    final start = 4 + metadata.length;
    final frame = Uint8List(start + bytes.length);
    ByteData.sublistView(frame).setUint32(0, metadata.length, Endian.big);
    frame.setRange(4, start, metadata);
    frame.setRange(start, frame.length, bytes);
    return frame;
  }

  String? get _paperOrigin {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        !const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
        uri.origin != baseUrl) {
      return null;
    }
    return uri.origin;
  }

  /// Optional developer observer. Only the server-issued ID crosses this
  /// boundary. No method parameters, transport errors or user data.
  final void Function(String)? onOperation;
  static final _operationId = RegExp(r'^[0-9a-f]{32}$');
  // Match the engine's 4 MiB PNG budget plus the JSON response envelope.
  static const _paperResponseLimit = ((_paperMaxBytes + 2) ~/ 3) * 4 + 1024;
  static const _byteType = 'application/vnd.omnira.bytes.v1';
  static const _mib = 1024 * 1024;
  static const _byteLimits = {
    'cover': 8 * _mib,
    'shelf_cover': 8 * _mib,
    'cover_thumbnail': 4 * _mib,
    'read_chapter_image': 4 * _mib,
    'read_trimmed_chapter_image': 4 * _mib,
    'wasm_illustrated_read_page': 4 * _mib,
    'wasm_illustrated_read_trimmed_page': 4 * _mib,
    'wasm_illustrated_image': 4 * _mib,
    'export_notebook': 2 * _mib,
    'export_book': 128 * _mib,
    'export_book_with_options': 128 * _mib,
    'export_selected_epub': 128 * _mib,
    'export_styled_epub': 128 * _mib,
    'backup_library': 128 * _mib,
    'backup_library_custom': 128 * _mib,
  };

  void _observe(Object? id) {
    if (id is! String || id.length != 32 || !_operationId.hasMatch(id)) return;
    try {
      onOperation?.call(id);
    } catch (_) {
      // A diagnostic observer must never change the request outcome.
    }
  }

  // Only a complete, uncompressed v1 response can bypass the JSON envelope.
  // Older hosts may return JSON without a media type or a declared length.
  Future<({Uint8List body, bool binary})> _readResult(
    http.StreamedResponse response,
    String method,
    int limit,
  ) async {
    final headers = {
      for (final entry in response.headers.entries)
        entry.key.toLowerCase(): entry.value,
    };
    final type = headers['content-type']?.trim().toLowerCase();
    final binary = type == _byteType;
    final mime = type?.split(';').first.trim();
    final encoding = headers['content-encoding']?.trim().toLowerCase();
    final maxBytes = binary ? limit : ((limit + 2) ~/ 3) * 4 + 1024;
    final header = headers['content-length']?.trim();
    final declared = header == null
        ? response.contentLength
        : int.tryParse(header, radix: 10);
    final invalidFormat = binary
        ? response.statusCode != 200 ||
              declared == null ||
              (declared == 0 && method != 'export_notebook') ||
              (encoding != null && encoding != 'identity')
        : mime != null && mime != 'application/json' && mime != 'text/plain';
    final invalid =
        invalidFormat ||
        headers.containsKey('content-range') ||
        response.statusCode == 206 ||
        (header != null &&
            (declared == null || !RegExp(r'^[0-9]+$').hasMatch(header))) ||
        (response.contentLength != null &&
            response.contentLength != declared) ||
        (declared != null && headers.containsKey('transfer-encoding'));
    if (invalid || (declared != null && declared > maxBytes)) {
      await response.stream.listen(null).cancel();
      if (invalid) throw const RpcFailure('transfer.invalid');
      throw const RpcFailure('transfer.limit');
    }
    final body = await readBoundedBytes(
      response.stream,
      maxBytes: declared ?? maxBytes,
      overflow: const RpcFailure('transfer.limit'),
    );
    if (declared != null && declared != body.length) {
      throw const RpcFailure('transfer.invalid');
    }
    if (binary) _observe(headers['omnira-operation']);
    return (body: body, binary: binary);
  }

  static void _checkEncoded(String method, Object? result, int limit) {
    if (result == null && (method == 'cover' || method == 'shelf_cover')) {
      return;
    }
    if (result is! String || (result.isEmpty && method != 'export_notebook')) {
      throw const RpcFailure('transfer.invalid');
    }
    // The final quartet may encode one or two bytes beyond the budget.
    // Count only non-padding characters, without creating a substring.
    final padding = result.endsWith('==')
        ? 2
        : result.endsWith('=')
        ? 1
        : 0;
    if ((result.length - padding) * 3 ~/ 4 > limit) {
      throw const RpcFailure('transfer.limit');
    }
  }

  Future<Object?> call(
    String method, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (Zone.current[_sourceVisit] case (
      final String visit,
      final WasmSourceSelection selection,
      final Map<String, String>? labels,
    )) {
      if (const {
        'wasm_source_catalog',
        'wasm_source_book_list',
        'wasm_source_filtered_books',
        'wasm_discovery_query',
        'wasm_source_search',
        'wasm_source_book_details',
        'wasm_source_chapters',
        'wasm_source_chapter_content',
      }.contains(method)) {
        params = {
          ...params,
          'sourceVisit': visit,
          'visitSelection': selection.toJson(),
          'visitLabels': ?labels,
        };
      }
    }
    final paper = method.startsWith('reader_paper_');
    final byteLimit = _byteLimits[method];
    if (paper && _paperOrigin == null) {
      throw const RpcFailure('paper.unavailable');
    }
    final illustrated = method.startsWith('recover_portable_illustrated_');
    if (illustrated && _documents && !_illustratedRecovery) {
      // Older framed hosts cannot distinguish unknown document operations
      // from corrupt input. Reject before staging a private archive.
      throw const RpcFailure('restore.illustratedUnsupported');
    }
    final data = params['data'];
    final document = data is List<int> && _documentMethods.contains(method)
        ? data
        : null;
    final raw = _documents && document != null && document.length > 256 * 1024
        ? document
        : null;
    bool advertised = false;
    bool supportsChoices = false;
    bool supportsIllustrated = false;
    void acceptSupport() {
      if (advertised) {
        _documents = true;
        _recoveryChoices = supportsChoices;
        _illustratedRecovery = supportsIllustrated;
      }
    }

    final int status;
    final Uint8List body;
    try {
      final request = http.Request('POST', Uri.parse('$baseUrl/rpc'))
        ..followRedirects =
            !paper &&
            document == null &&
            byteLimit == null &&
            !illustrated &&
            method != 'restore_backup_status';
      if (raw != null) {
        request
          ..headers['content-type'] = 'application/vnd.omnira.document.v1'
          ..bodyBytes = _frame(
            method,
            // Earlier framed transports reject unknown metadata keys. Keep
            // their original read-only preview. Never alter a write request.
            method == 'recover_legacy_preview_upload' && !_recoveryChoices
                ? (Map<String, dynamic>.of(params)..remove('withChoices'))
                : params,
            raw,
          );
      } else {
        final payload = document == null
            ? params
            : (Map<String, dynamic>.of(params)..['data'] = _b64(document));
        request
          ..headers['content-type'] = 'application/json'
          ..body = jsonEncode({
            'method': method,
            'params': payload,
            if (byteLimit != null) 'resultEncoding': 'bytes-v1',
          });
      }
      // The write may already have reached the server. Never replay it
      // using another encoding, including after a redirect or disconnect.
      final response = await _client.send(request);
      status = response.statusCode;
      if ((paper || document != null || byteLimit != null || illustrated) &&
          (response.isRedirect || status >= 300 && status < 400)) {
        await response.stream.listen(null).cancel();
        if (!paper) throw const RpcFailure('transfer.redirect');
        throw const RpcFailure('paper.unavailable');
      }
      if (byteLimit == null &&
          response.headers['content-type']?.trim().toLowerCase() == _byteType) {
        await response.stream.listen(null).cancel();
        throw const RpcFailure('transfer.invalid');
      }
      if (!_documents && raw == null && status >= 200 && status < 300) {
        advertised = response.headers.entries.any(
          (header) =>
              header.key.toLowerCase() == 'omnira-document' &&
              header.value.trim() == '1',
        );
        supportsIllustrated = response.headers.entries.any(
          (header) =>
              header.key.toLowerCase() == 'omnira-illustrated-recovery' &&
              header.value.trim() == '1',
        );
        supportsChoices = response.headers.entries.any(
          (header) =>
              header.key.toLowerCase() == 'omnira-recovery' &&
              header.value.trim() == '1',
        );
      }
      if (byteLimit != null) {
        final result = await _readResult(response, method, byteLimit);
        body = result.body;
        if (result.binary) {
          acceptSupport();
          return body;
        }
      } else {
        body = paper
            ? await readBoundedBytes(
                response.stream,
                maxBytes: _paperResponseLimit,
                overflow: const RpcFailure('paper.limit'),
              )
            : await response.stream.toBytes();
      }
    } on RpcFailure {
      rethrow;
    } catch (error) {
      if (paper) throw const RpcFailure('paper.unavailable');
      if (byteLimit != null) throw const RpcFailure('transfer.storage');
      if (document != null || illustrated) {
        // A transport exception can include request details.
        throw RpcFailure('Cannot reach the Omnira server at $baseUrl.');
      }
      throw RpcFailure('Cannot reach the Omnira server at $baseUrl: $error');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(body));
    } catch (_) {
      throw RpcFailure(
        'Omnira server returned an invalid response (HTTP $status).',
      );
    }
    if (decoded is Map) {
      _observe(decoded['operationId']);
      if (decoded['ok'] == true) {
        if (byteLimit != null) {
          if (status != 200 || !decoded.containsKey('result')) {
            throw const RpcFailure('transfer.invalid');
          }
          _checkEncoded(method, decoded['result'], byteLimit);
        }
        acceptSupport();
        return decoded['result'];
      }
      final message = decoded['error'];
      if (illustrated && message == "unknown RPC method '$method'") {
        throw const RpcFailure('restore.illustratedUnsupported');
      }
      if (message is String && message.isNotEmpty) throw RpcFailure(message);
    }
    throw RpcFailure('Omnira server request "$method" failed (HTTP $status).');
  }
}

HttpApiClient? _override;

HttpApiClient get httpApiClient => _override ??= HttpApiClient();

/// Points the RPC client at another server (used by tests).
void configureHttpApi(HttpApiClient client) {
  _override = client;
}

T _one<T>(Object? raw, T Function(Map<String, dynamic>) decode) =>
    decode(raw as Map<String, dynamic>);

List<T> _many<T>(Object? raw, T Function(Map<String, dynamic>) decode) => [
  for (final item in raw as List) decode(item as Map<String, dynamic>),
];

String _b64(List<int> bytes) => base64Encode(bytes);
Uint8List _unb64(Object? raw) {
  if (raw is Uint8List) return raw;
  if (raw is String) {
    try {
      return base64Decode(raw);
    } on FormatException {
      // FormatException may quote private response bytes.
    }
  }
  throw const RpcFailure('transfer.invalid');
}

Future<String> createLockVerifier({required String secret}) async =>
    await httpApiClient.call('create_lock_verifier', {'secret': secret})
        as String;

Future<bool> verifyLockSecret({
  required String secret,
  required String verifier,
}) async => await httpApiClient.call('verify_lock_secret', {
  'secret': secret,
  'verifier': verifier,
}) as bool;

Future<ReleaseCheck> checkAppUpdate({
  required String currentVersion,
  required bool approved,
}) async => _one(
  await httpApiClient.call('check_app_update', {
    'currentVersion': currentVersion,
    'approved': approved,
  }),
  ReleaseCheck.fromJson,
);

Future<OpdsSaved?> opdsSaved({required String db}) async {
  try {
    return _one<OpdsSaved>(
      await httpApiClient.call('opds_saved'),
      OpdsSaved.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'opds_saved'") rethrow;
    return null;
  }
}

Future<OpdsSaved> opdsChangeSaved({
  required String db,
  required String url,
  required bool remove,
  required String revision,
}) async {
  try {
    return _one<OpdsSaved>(
      await httpApiClient.call('opds_change_saved', {
        'url': url,
        'remove': remove,
        'revision': revision,
      }),
      OpdsSaved.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'opds_change_saved'") rethrow;
    throw const RpcFailure('opds.unsupported');
  }
}

Future<OpdsPage> browseOpds({required String url}) async => _one(
  await httpApiClient.call('browse_opds', {'url': url}),
  OpdsPage.fromJson,
);

Future<BookSummary> importOpds({
  required String db,
  required String url,
  required String format,
  required String title,
}) async => _one(
  await httpApiClient.call('import_opds', {
    'url': url,
    'format': format,
    'title': title,
  }),
  BookSummary.fromJson,
);

// The existing operations accept an optional scoped cancellation ID. An
// older server can finish the original transfer. Never retry an acquisition.
Future<OpdsPage?> browseOpdsRequest({
  required String db,
  required String url,
  required String operationId,
}) async {
  final value = await httpApiClient.call('browse_opds', {
    'url': url,
    'operationId': operationId,
  });
  return value == null ? null : _one(value, OpdsPage.fromJson);
}

Future<BookSummary?> importOpdsRequest({
  required String db,
  required String url,
  required String format,
  required String title,
  required String operationId,
}) async {
  final value = await httpApiClient.call('import_opds', {
    'url': url,
    'format': format,
    'title': title,
    'operationId': operationId,
  });
  return value == null ? null : _one(value, BookSummary.fromJson);
}

Future<void> cancelOpds({
  required String db,
  required String operationId,
}) async {
  await httpApiClient.call('cancel_opds', {'operationId': operationId});
}

Future<BookSummary> importFile({
  required String db,
  required String path,
}) async => _one(
  await httpApiClient.call('import_file', {'path': path}),
  BookSummary.fromJson,
);

Future<BookSummary> importUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) async => _one(
  await httpApiClient.call('import_upload', {'name': name, 'data': bytes}),
  BookSummary.fromJson,
);

Future<List<BookSummary>> listBooks({required String db}) async =>
    _many(await httpApiClient.call('list_books'), BookSummary.fromJson);

Future<ShelfSnapshot> shelfQuery({
  required String db,
  required ShelfQuery query,
}) async => _one(
  await httpApiClient.call('shelf_query', {'query': query.toJson()}),
  ShelfSnapshot.fromJson,
);

Future<ShelfSnapshot?> shelfByAuthor({
  required String db,
  required int bookId,
  required String author,
  required bool archived,
  required int limit,
}) async {
  try {
    return _one<ShelfSnapshot>(
      await httpApiClient.call('shelf_by_author', {
        'bookId': bookId,
        'author': author,
        'archived': archived,
        'limit': limit,
      }),
      ShelfSnapshot.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'shelf_by_author'") rethrow;
    return null;
  }
}

Future<ShelfWindow> shelfWindow({
  required String db,
  required ShelfQuery query,
  required int offset,
}) async => _one(
  await httpApiClient.call('shelf_window', {
    'query': query.toJson(),
    'offset': offset,
  }),
  ShelfWindow.fromJson,
);

Future<ImportedBookDetails?> importedBookDetails({
  required String db,
  required int bookId,
}) async {
  try {
    final result = await httpApiClient.call('imported_book_details', {
      'bookId': bookId,
    });
    return result == null
        ? null
        : _one<ImportedBookDetails>(result, ImportedBookDetails.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'imported_book_details'") rethrow;
    return null;
  }
}

Future<BookOrganization> bookOrganization({
  required String db,
  required int bookId,
}) async => _one(
  await httpApiClient.call('book_organization', {'bookId': bookId}),
  BookOrganization.fromJson,
);

Future<void> organizeBooks({
  required String db,
  required List<int> bookIds,
  bool? archived,
  bool? pinned,
}) async {
  await httpApiClient.call('organize_books', {
    'bookIds': bookIds,
    'archived': archived,
    'pinned': pinned,
  });
}

Future<List<BookSummary>> shelfPage({
  required String db,
  required List<int> ids,
}) async => _many(
  await httpApiClient.call('shelf_page', {'ids': ids}),
  BookSummary.fromJson,
);

Future<BookSummary?> shelfRandom({required String db}) async {
  final value = await httpApiClient.call('shelf_random');
  return value == null ? null : _one(value, BookSummary.fromJson);
}

Future<List<CategoryEntry>> shelfSelectionCategories({
  required String db,
  required List<int> ids,
}) async => _many(
  await httpApiClient.call('shelf_selection_categories', {'ids': ids}),
  CategoryEntry.fromJson,
);

Future<void> releaseIdleLibrary({required String db}) async {
  await httpApiClient.call('release_idle_library');
}

Future<ChapterPreload?> preloadReaderChapter({
  required String db,
  required int id,
  required int index,
}) async {
  final data = await httpApiClient.call('preload_reader_chapter', {
    'id': id,
    'index': index,
  });
  return data == null ? null : _one(data, ChapterPreload.fromJson);
}

Future<ChapterPreloadEntry?> openPreloadedChapter({
  required String db,
  required int id,
  required int index,
  required String identity,
}) async {
  final data = await httpApiClient.call('open_preloaded_chapter', {
    'id': id,
    'index': index,
    'identity': identity,
  });
  return data == null ? null : _one(data, ChapterPreloadEntry.fromJson);
}

Future<OpenedChapter> openReaderChapter({
  required String db,
  required int id,
  required int index,
}) async {
  final Object? snapshot;
  try {
    snapshot = await httpApiClient.call('open_reader_chapter', {
      'id': id,
      'index': index,
    });
  } on RpcFailure catch (error) {
    // Older servers can still return the original chapter. A second lookup
    // could attach a translation saved for an intervening replacement.
    if (error.message != "unknown RPC method 'open_reader_chapter'") rethrow;
    return OpenedChapter(
      reading: await readPreparedChapter(db: db, id: id, index: index),
      translation: null,
      translationUnavailable: true,
    );
  }
  return _one(snapshot, OpenedChapter.fromJson);
}

Future<PreparedChapter> readPreparedChapter({
  required String db,
  required int id,
  required int index,
}) async => _one(
  await httpApiClient.call('read_prepared_chapter', {'id': id, 'index': index}),
  PreparedChapter.fromJson,
);

Future<ImageBookLayoutState?> imageBookLayout({
  required String db,
  required int bookId,
  required bool incognito,
}) async {
  try {
    return _one<ImageBookLayoutState>(
      await httpApiClient.call('image_book_layout', {
        'bookId': bookId,
        'incognito': incognito,
      }),
      ImageBookLayoutState.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'image_book_layout'") rethrow;
    return null;
  }
}

Future<ImageBookLayoutState> saveImageBookLayout({
  required String db,
  required int bookId,
  required String revision,
  ImageBookLayout? layout,
  required bool incognito,
}) async => _one(
  await httpApiClient.call('save_image_book_layout', {
    'bookId': bookId,
    'revision': revision,
    'layout': layout?.toJson(),
    'incognito': incognito,
  }),
  ImageBookLayoutState.fromJson,
);

Future<Uint8List> readChapterImage({
  required String db,
  required int id,
  required int index,
  required int sequence,
  required String revision,
}) async => _unb64(
  await httpApiClient.call('read_chapter_image', {
    'id': id,
    'index': index,
    'sequence': sequence,
    'revision': revision,
  }),
);

Future<Uint8List> readTrimmedChapterImage({
  required String db,
  required int id,
  required int index,
  required int sequence,
  required String revision,
}) async => _unb64(
  await httpApiClient.call('read_trimmed_chapter_image', {
    'id': id,
    'index': index,
    'sequence': sequence,
    'revision': revision,
  }),
);

Future<String> prepareText({
  required String db,
  required int bookId,
  required String text,
  required bool glossary,
}) async => await httpApiClient.call('prepare_text', {
  'bookId': bookId,
  'text': text,
  'glossary': glossary,
}) as String;

Future<ReadingPreferences> _readingSettings(
  String method, [
  Map<String, dynamic> params = const {},
]) async =>
    _one(await httpApiClient.call(method, params), ReadingPreferences.fromJson);

Future<ReadingPreferences> readingPreferences({required String db}) =>
    _readingSettings('reading_preferences');

Future<int> readingRulesRevision({required String db}) async =>
    await httpApiClient.call('reading_rules_revision') as int;

Future<SimilarPlan> similarPlan({required SimilarQuery query}) async => _one(
  await httpApiClient.call('similar_plan', {'query': query.toJson()}),
  SimilarPlan.fromJson,
);

Future<Uint32List> similarRank({
  required SimilarQuery query,
  String? originalUrl,
  required List<SimilarCandidate> matches,
}) async => Uint32List.fromList(
  (await httpApiClient.call('similar_rank', {
    'query': query.toJson(),
    'originalUrl': originalUrl,
    'matches': [for (final match in matches) match.toJson()],
  }) as List).cast<int>(),
);

Future<Uint32List> similarTitles({
  required String db,
  required SimilarQuery query,
}) async => Uint32List.fromList(
  (await httpApiClient.call('similar_titles', {
    'query': query.toJson(),
  }) as List).cast<int>(),
);

Future<List<RuleBook>> readingRuleBooks({
  required String db,
  required RuleKind kind,
  required String query,
  required int offset,
}) async => _many(
  await httpApiClient.call('reading_rule_books', {
    'kind': kind.name,
    'query': query,
    'offset': offset,
  }),
  RuleBook.fromJson,
);

Future<List<RuleChange>> readingRuleChanges({
  required String before,
  required String after,
}) async {
  try {
    return _many(
      await httpApiClient.call('reading_rule_changes', {
        'before': before,
        'after': after,
      }),
      RuleChange.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'reading_rule_changes'") rethrow;
    throw const RpcFailure('rules.unsupported');
  }
}

Future<String> readingRulePreview({
  required TextRule entry,
  required String text,
}) async => await httpApiClient.call('reading_rule_preview', {
  'entry': entry.toJson(),
  'text': text,
}) as String;

Future<String> readingRuleSetPreview({
  required String db,
  required String text,
  int? bookId,
  required bool glossary,
  TextRule? draft,
  required int revision,
}) async => await httpApiClient.call('reading_rule_set_preview', {
  'text': text,
  'bookId': bookId,
  'glossary': glossary,
  'draft': draft?.toJson(),
  'revision': revision,
}) as String;

Future<List<TextRule>> readingCleanupPresets() async => _many(
  await httpApiClient.call('reading_cleanup_presets'),
  TextRule.fromJson,
);

Future<ReadingPreferences> readingRulePut({
  required String db,
  required TextRule entry,
  required int revision,
}) => _readingSettings('reading_rule_put', {
  'entry': entry.toJson(),
  'revision': revision,
});

Future<ReadingPreferences> readingRulesSetEnabled({
  required String db,
  required List<String> ids,
  required bool enabled,
  required int revision,
}) async {
  try {
    return await _readingSettings('reading_rules_set_enabled', {
      'ids': ids,
      'enabled': enabled,
      'revision': revision,
    });
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'reading_rules_set_enabled'") {
      rethrow;
    }
    throw const RpcFailure('rules.unsupported');
  }
}

Future<ReadingPreferences> readingRuleRemove({
  required String db,
  required String id,
  required int revision,
}) => _readingSettings('reading_rule_remove', {'id': id, 'revision': revision});

Future<ReadingPreferences> readingRuleMove({
  required String db,
  required String id,
  required int direction,
  required int revision,
}) => _readingSettings('reading_rule_move', {
  'id': id,
  'direction': direction,
  'revision': revision,
});

Future<ReadingPreferences> readingServerSet({
  required String db,
  required ReadingServer? server,
  required int revision,
}) => _readingSettings('reading_server_set', {
  'server': server?.toJson(),
  'revision': revision,
});

Future<ReadingPreferences> readingReset({
  required String db,
  required int revision,
}) => _readingSettings('reading_reset', {'revision': revision});

Future<Chapter> readChapter({
  required String db,
  required int id,
  required int index,
}) async => _one(
  await httpApiClient.call('read_chapter', {'id': id, 'index': index}),
  Chapter.fromJson,
);

Future<ReaderPosition> readerPosition({
  required String db,
  required int id,
}) async => _one(
  await httpApiClient.call('reader_position', {'id': id}),
  ReaderPosition.fromJson,
);

Future<PositionUpdate> setPositionChecked({
  required String db,
  required int id,
  required int index,
  required double progress,
  required String expectedRevision,
}) async => _one(
  await httpApiClient.call('set_position_checked', {
    'id': id,
    'index': index,
    'progress': progress,
    'expectedRevision': expectedRevision,
  }),
  PositionUpdate.fromJson,
);

Future<void> setPosition({
  required String db,
  required int id,
  required int index,
  required double progress,
}) async {
  await httpApiClient.call('set_position', {
    'id': id,
    'index': index,
    'progress': progress,
  });
}

Future<BookSummary> saveBook({
  required String db,
  required String title,
  required String author,
  required List<Chapter> chapters,
}) async => _one(
  await httpApiClient.call('save_book', {
    'title': title,
    'author': author,
    'chapters': [for (final chapter in chapters) chapter.toJson()],
  }),
  BookSummary.fromJson,
);

Future<List<ChapterInfo>> contents({
  required String db,
  required int id,
}) async => _many(
  await httpApiClient.call('contents', {'id': id}),
  ChapterInfo.fromJson,
);

Future<ReaderBookmark?> reviewReaderBookmark({
  required String db,
  required int bookId,
  required int index,
}) async {
  try {
    return _one<ReaderBookmark>(
      await httpApiClient.call('review_reader_bookmark', {
        'bookId': bookId,
        'index': index,
      }),
      ReaderBookmark.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'review_reader_bookmark'") rethrow;
    return null;
  }
}

Future<ReaderBookmark> changeReaderBookmark({
  required String db,
  required int bookId,
  required int index,
  required bool value,
  required String revision,
}) async => _one(
  await httpApiClient.call('change_reader_bookmark', {
    'bookId': bookId,
    'index': index,
    'value': value,
    'revision': revision,
  }),
  ReaderBookmark.fromJson,
);

Future<ChapterInfo?> chapterHeadingAt({
  required String db,
  required int id,
  required int index,
}) async {
  try {
    final row = await httpApiClient.call('chapter_heading_at', {
      'id': id,
      'index': index,
    });
    return row == null ? null : _one<ChapterInfo>(row, ChapterInfo.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'chapter_heading_at'") rethrow;
    final rows = await contents(db: db, id: id);
    return index >= 0 && index < rows.length ? rows[index] : null;
  }
}

Future<ChapterEntry?> adjacentChapter({
  required String db,
  required int bookId,
  required int anchor,
  required bool forward,
  required bool unreadOnly,
  required bool offlineOnly,
  required bool skipRepeat,
}) async {
  try {
    final row = await httpApiClient.call('adjacent_chapter', {
      'bookId': bookId,
      'anchor': anchor,
      'forward': forward,
      'unreadOnly': unreadOnly,
      'offlineOnly': offlineOnly,
      'skipRepeat': skipRepeat,
    });
    return row == null ? null : _one<ChapterEntry>(row, ChapterEntry.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'adjacent_chapter'") rethrow;
    throw const RpcFailure('chapterStep.upgrade');
  }
}

Future<ChapterPage> chapterPage({
  required String db,
  required ChapterQuery query,
}) async {
  try {
    final result = await httpApiClient.call('chapter_page', {
      'query': query.toJson(),
    });
    return _one<ChapterPage>(result, ChapterPage.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'chapter_page'") rethrow;
    throw const RpcFailure('notebook.upgrade');
  }
}

Future<ChapterText> chapterText({
  required String db,
  required int bookId,
  required int index,
  required int offset,
  required int limit,
}) async => _one(
  await httpApiClient.call('chapter_text', {
    'bookId': bookId,
    'index': index,
    'offset': offset,
    'limit': limit,
  }),
  ChapterText.fromJson,
);

Future<ChapterHealthPage> chapterHealth({
  required String db,
  required int id,
  required int start,
}) async => _one(
  await httpApiClient.call('chapter_health', {'id': id, 'start': start}),
  ChapterHealthPage.fromJson,
);

Future<void> setFavorite({
  required String db,
  required int id,
  required bool value,
}) async {
  await httpApiClient.call('set_favorite', {'id': id, 'value': value});
}

Future<void> bookmark({
  required String db,
  required int id,
  required int index,
  required bool value,
}) async {
  await httpApiClient.call('bookmark', {
    'id': id,
    'index': index,
    'value': value,
  });
}

Future<Uint8List> coverThumbnail({required List<int> bytes}) async =>
    _unb64(await httpApiClient.call('cover_thumbnail', {'bytes': _b64(bytes)}));

Future<Uint8List?> cover({required String db, required int id}) async {
  final result = await httpApiClient.call('cover', {'id': id});
  return result == null ? null : _unb64(result);
}

Future<Uint8List?> shelfCover({
  required String db,
  required int id,
  required int maxWidth,
}) async {
  final client = httpApiClient;
  if (client._shelfCovers) {
    try {
      final result = await httpApiClient.call('shelf_cover', {
        'id': id,
        'maxWidth': maxWidth,
      });
      return result == null ? null : _unb64(result);
    } on RpcFailure catch (error) {
      if (error.message != "unknown RPC method 'shelf_cover'" ||
          !identical(client, httpApiClient)) {
        rethrow;
      }
      client._shelfCovers = false;
    }
  }
  return cover(db: db, id: id);
}

Future<String> reviewBookRemoval({required String db, required int id}) async =>
    await httpApiClient.call('review_book_removal', {'id': id}) as String;

Future<void> removeReviewedBook({
  required String db,
  required int id,
  required String review,
}) async {
  await httpApiClient.call('remove_reviewed_book', {
    'id': id,
    'review': review,
  });
}

Future<void> removeBook({required String db, required int id}) async {
  await httpApiClient.call('remove_book', {'id': id});
}

Future<Uint8List> exportBook({required String db, required int id}) async =>
    _unb64(await httpApiClient.call('export_book', {'id': id}));

Future<Uint8List> exportBookWithOptions({
  required String db,
  required int id,
  required EpubOptions options,
}) async => _unb64(
  await httpApiClient.call('export_book_with_options', {
    'id': id,
    'options': options.toJson(),
  }),
);

Future<EpubExportReview> previewSelectedEpub({
  required String db,
  required int id,
  required EpubSelection selection,
}) async => _one(
  await httpApiClient.call('preview_selected_epub', {
    'id': id,
    'selection': selection.toJson(),
  }),
  EpubExportReview.fromJson,
);

Future<Uint8List> exportSelectedEpub({
  required String db,
  required int id,
  required EpubSelection selection,
  required String revision,
  required EpubOptions options,
}) async => _unb64(
  await httpApiClient.call('export_selected_epub', {
    'id': id,
    'selection': selection.toJson(),
    'revision': revision,
    'options': options.toJson(),
  }),
);

Future<Uint8List> exportStyledEpub({
  required String db,
  required int id,
  required EpubOptions options,
  required EpubTypography typography,
  required bool wholeBook,
  EpubSelection? selection,
  String? revision,
}) async => _unb64(
  await httpApiClient.call('export_styled_epub', {
    'id': id,
    'options': options.toJson(),
    'typography': typography.toJson(),
    'wholeBook': wholeBook,
    'selection': selection?.toJson(),
    'revision': revision,
  }),
);

Future<int> createCategory({
  required String db,
  required String name,
  int? bookId,
}) async => (await httpApiClient.call('create_category', {
  'name': name,
  'bookId': bookId,
})) as int;

Future<Uint32List> categoriesForBook({
  required String db,
  required int id,
}) async => Uint32List.fromList([
  for (final value
      in await httpApiClient.call('categories_for_book', {'id': id}) as List)
    (value as num).toInt(),
]);

Future<List<Category>> categories({required String db}) async =>
    _many(await httpApiClient.call('categories'), Category.fromJson);

Future<Uint32List> categoryBooks({
  required String db,
  required int category,
}) async => Uint32List.fromList([
  for (final value in await httpApiClient.call('category_books', {
    'category': category,
  }) as List)
    (value as num).toInt(),
]);

Future<void> setMembership({
  required String db,
  required int category,
  required int id,
  required bool value,
}) async {
  await httpApiClient.call('set_membership', {
    'category': category,
    'id': id,
    'value': value,
  });
}

Future<void> deleteCategory({required String db, required int category}) async {
  await httpApiClient.call('delete_category', {'category': category});
}

Future<RestoreReport> restoreBackup({
  required String db,
  required String path,
  required bool apply,
}) async => _one(
  await httpApiClient.call('restore_backup', {'path': path, 'apply': apply}),
  RestoreReport.fromJson,
);

Future<RestoreReport> restoreBackupUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required bool apply,
}) async => _one(
  await httpApiClient.call('restore_backup_upload', {
    'name': name,
    'data': _b64(bytes),
    'apply': apply,
  }),
  RestoreReport.fromJson,
);

Future<int> restoreBackupStatus({
  required String db,
  required String operationId,
  required bool cancel,
}) async => (await httpApiClient.call('restore_backup_status', {
  'operationId': operationId,
  'cancel': cancel,
})) as int;

/// On web the path is an object URL owned by the picker. The server only
/// receives a fixed format hint and the bytes of the selected document.
Future<RestorePreview> restoreBackupJob({
  required String db,
  required String path,
  required String operationId,
  String? previewId,
}) async {
  final method = previewId == null
      ? 'restore_backup_preview_upload'
      : 'restore_backup_checked_upload';
  final header = HttpApiClient._frame(method, {
    'name': 'snapshot.backup',
    'operationId': operationId,
    'previewId': ?previewId,
  }, Uint8List(0));
  try {
    final bytes = await uploadBackupBlob(httpApiClient.baseUrl, path, header);
    final envelope = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (envelope['ok'] != true) {
      throw RpcFailure(envelope['error'] as String? ?? 'transfer.invalid');
    }
    final result = envelope['result'] as Map<String, dynamic>;
    return previewId == null
        ? RestorePreview.fromJson(result)
        : RestorePreview(
            report: RestoreReport.fromJson(result),
            previewId: previewId,
          );
  } on RpcFailure {
    rethrow;
  } catch (_) {
    throw const RpcFailure('transfer.storage');
  }
}

Future<RestorePreview> restoreBackupPreview({
  required String db,
  required String path,
}) async => _one(
  await httpApiClient.call('restore_backup_preview', {'path': path}),
  RestorePreview.fromJson,
);

Future<RestoreReport> restoreBackupChecked({
  required String db,
  required String path,
  required String previewId,
}) async => _one(
  await httpApiClient.call('restore_backup_checked', {
    'path': path,
    'previewId': previewId,
  }),
  RestoreReport.fromJson,
);

Future<RestorePreview> restoreBackupPreviewUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) async => _one(
  await httpApiClient.call('restore_backup_preview_upload', {
    'name': name,
    'data': bytes,
  }),
  RestorePreview.fromJson,
);

Future<RestoreReport> restoreBackupCheckedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
}) async => _one(
  await httpApiClient.call('restore_backup_checked_upload', {
    'name': name,
    'data': bytes,
    'previewId': previewId,
  }),
  RestoreReport.fromJson,
);

// The preview is read-only. The older response has counts but no choices.
// A selected write always uses a distinct method, even if the server changes.
Future<LegacyRecoveryOptions> recoverPortableOptions({
  required String db,
  required String path,
}) async => _one(
  await httpApiClient.call('recover_portable_options', {'path': path}),
  LegacyRecoveryOptions.fromJson,
);

Future<LegacyRecoveryOptions> recoverPortableOptionsUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) async => _one(
  await httpApiClient.call('recover_portable_options_upload', {
    'name': name,
    'data': bytes,
  }),
  LegacyRecoveryOptions.fromJson,
);

Future<LegacyRecoveryReview> recoverPortableSelected({
  required String db,
  required String path,
  required String previewId,
  required Uint32List slots,
}) async => _one(
  await httpApiClient.call('recover_portable_selected', {
    'path': path,
    'previewId': previewId,
    'slots': _recoveryBitmap(slots),
  }),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryReview> recoverPortableSelectedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
  required Uint32List slots,
}) async => _one(
  await httpApiClient.call('recover_portable_selected_upload', {
    'name': name,
    'data': bytes,
    'previewId': previewId,
    'slots': _recoveryBitmap(slots),
  }),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryOptions> recoverPortableIllustratedOptions({
  required String db,
  required String path,
}) async => _one(
  await httpApiClient.call('recover_portable_illustrated_options', {
    'path': path,
  }),
  LegacyRecoveryOptions.fromJson,
);

Future<LegacyRecoveryOptions> recoverPortableIllustratedOptionsUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) async => _one(
  await httpApiClient.call('recover_portable_illustrated_options_upload', {
    'name': name,
    'data': bytes,
  }),
  LegacyRecoveryOptions.fromJson,
);

Future<LegacyRecoveryReview> recoverPortableIllustratedSelected({
  required String db,
  required String path,
  required String previewId,
  required Uint32List slots,
}) async => _one(
  await httpApiClient.call('recover_portable_illustrated_selected', {
    'path': path,
    'previewId': previewId,
    'slots': _recoveryBitmap(slots),
  }),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryReview> recoverPortableIllustratedSelectedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
  required Uint32List slots,
}) async => _one(
  await httpApiClient.call('recover_portable_illustrated_selected_upload', {
    'name': name,
    'data': bytes,
    'previewId': previewId,
    'slots': _recoveryBitmap(slots),
  }),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryOptions> recoverLegacyOptions({
  required String db,
  required String path,
}) async => _one(
  await httpApiClient.call('recover_legacy_preview', {
    'path': path,
    'withChoices': true,
  }),
  LegacyRecoveryOptions.fromJson,
);

Future<LegacyRecoveryOptions> recoverLegacyOptionsUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) async => _one(
  await httpApiClient.call('recover_legacy_preview_upload', {
    'name': name,
    'data': bytes,
    'withChoices': true,
  }),
  LegacyRecoveryOptions.fromJson,
);

// One bit per archive slot keeps a full 10,000-book selection inside the
// existing framed document metadata limit. Slots are zero-based, LSB first.
String _recoveryBitmap(Uint32List slots) {
  if (slots.isEmpty || slots.length > 10000) {
    throw const RpcFailure('restore.invalid');
  }
  final bits = Uint8List(1250);
  for (final slot in slots) {
    final byte = slot >> 3;
    final mask = 1 << (slot & 7);
    if (byte >= bits.length || (bits[byte] & mask) != 0) {
      throw const RpcFailure('restore.invalid');
    }
    bits[byte] |= mask;
  }
  return base64Encode(bits);
}

Future<LegacyRecoveryReview> recoverLegacySelected({
  required String db,
  required String path,
  required String previewId,
  required Uint32List slots,
}) async => _one(
  await httpApiClient.call('recover_legacy_selected', {
    'path': path,
    'previewId': previewId,
    'slots': _recoveryBitmap(slots),
  }),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryReview> recoverLegacySelectedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
  required Uint32List slots,
}) async => _one(
  await httpApiClient.call('recover_legacy_selected_upload', {
    'name': name,
    'data': bytes,
    'previewId': previewId,
    'slots': _recoveryBitmap(slots),
  }),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryReview> recoverLegacyPreview({
  required String db,
  required String path,
}) async => _one(
  await httpApiClient.call('recover_legacy_preview', {'path': path}),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryReview> recoverLegacyChecked({
  required String db,
  required String path,
  required String previewId,
}) async => _one(
  await httpApiClient.call('recover_legacy_checked', {
    'path': path,
    'previewId': previewId,
  }),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryReview> recoverLegacyPreviewUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) async => _one(
  await httpApiClient.call('recover_legacy_preview_upload', {
    'name': name,
    'data': bytes,
  }),
  LegacyRecoveryReview.fromJson,
);

Future<LegacyRecoveryReview> recoverLegacyCheckedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
}) async => _one(
  await httpApiClient.call('recover_legacy_checked_upload', {
    'name': name,
    'data': bytes,
    'previewId': previewId,
  }),
  LegacyRecoveryReview.fromJson,
);

Future<Uint8List> backupLibrary({required String db}) async =>
    _unb64(await httpApiClient.call('backup_library'));

Future<Uint8List> backupLibraryCustom({
  required String db,
  required bool covers,
  required bool annotations,
  required bool translations,
  required bool reviews,
  required bool quotes,
  required bool readingRules,
  required bool statistics,
  required bool categories,
  required bool downloads,
  required bool cloud,
}) async => _unb64(
  await httpApiClient.call('backup_library_custom', {
    'covers': covers,
    'annotations': annotations,
    'translations': translations,
    'reviews': reviews,
    'quotes': quotes,
    'readingRules': readingRules,
    'statistics': statistics,
    'categories': categories,
    'downloads': downloads,
    'cloud': cloud,
  }),
);

Future<String?> backupLibraryToFolder({
  required String db,
  required String directory,
  required String name,
  required bool stageForAndroid,
}) async {
  // Only the server knows the location of its backups directory. A web
  // client has no staging file or filesystem path to pass on to the UI.
  await httpApiClient.call('backup_library_to_folder', {'name': name});
  return null;
}

Future<List<Activity>> libraryActivity({
  required String db,
  required bool history,
  required int offset,
  required int limit,
}) async => _many(
  await httpApiClient.call('library_activity', {
    'history': history,
    'offset': offset,
    'limit': limit,
  }),
  Activity.fromJson,
);

Future<ActivityWindow> libraryActivityWindow({
  required String db,
  required ActivityQuery query,
}) async {
  try {
    return _one<ActivityWindow>(
      await httpApiClient.call('library_activity_window', {
        'query': query.toJson(),
      }),
      ActivityWindow.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'library_activity_window'") {
      rethrow;
    }
    final events = await libraryActivityQuery(db: db, query: query);
    final ids = {for (final event in events) event.bookId};
    return ActivityWindow(
      events: events,
      books: ids.isEmpty
          ? const []
          : await shelfPage(db: db, ids: ids.toList()),
      hasNextPage: events.length == query.limit,
      updates: const [],
    );
  }
}

Future<List<Activity>> libraryActivityQuery({
  required String db,
  required ActivityQuery query,
}) async => _many(
  await httpApiClient.call('library_activity_query', {'query': query.toJson()}),
  Activity.fromJson,
);

Future<ActivityClearPreview> previewActivityClear({
  required String db,
  required bool history,
}) async {
  try {
    final value = await httpApiClient.call('preview_activity_clear', {
      'history': history,
    });
    return _one<ActivityClearPreview>(value, ActivityClearPreview.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'preview_activity_clear'") rethrow;
    // Never downgrade an approval to an unguarded operation.
    throw const RpcFailure('activity.upgrade');
  }
}

Future<void> clearActivityReviewed({
  required String db,
  required ActivityClearPreview preview,
}) async {
  await httpApiClient.call('clear_activity_reviewed', {
    'preview': preview.toJson(),
  });
}

Future<void> clearHistory({required String db, int? id}) async {
  await httpApiClient.call('clear_history', {'id': id});
}

Future<void> changeReviewedUpdates({
  required String db,
  required List<ReviewedUpdate> entries,
  bool? read,
  bool? bookmarked,
}) async {
  await httpApiClient.call('change_reviewed_updates', {
    'entries': entries.map((entry) => entry.toJson()).toList(),
    'read': read,
    'bookmarked': bookmarked,
  });
}

Future<void> dismissReviewedUpdates({
  required String db,
  required List<ReviewedUpdate> entries,
}) async {
  try {
    await httpApiClient.call('dismiss_reviewed_updates', {
      'entries': entries.map((entry) => entry.toJson()).toList(),
    });
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'dismiss_reviewed_updates'") {
      rethrow;
    }
    throw const RpcFailure('updates.upgrade');
  }
}

Future<void> removeHistorySelected({
  required String db,
  required List<HistorySelection> entries,
  required bool byBook,
}) async {
  await httpApiClient.call('remove_history_selected', {
    'entries': entries.map((entry) => entry.toJson()).toList(),
    'byBook': byBook,
  });
}

Future<void> removeHistoryEntry({
  required String db,
  required int id,
  required int index,
}) async {
  await httpApiClient.call('remove_history_entry', {'id': id, 'index': index});
}

Future<void> clearUpdates({required String db}) async {
  await httpApiClient.call('clear_updates');
}

Future<void> markAsRead({
  required String db,
  required int id,
  required int index,
  required bool value,
}) async {
  await httpApiClient.call('mark_as_read', {
    'id': id,
    'index': index,
    'value': value,
  });
}

Future<BookSummary?> addSourceBook({
  required String db,
  required LinkedDetails details,
}) async {
  final result = await httpApiClient.call('add_source_book', {
    'details': details.toJson(),
  });
  return result == null ? null : _one(result, BookSummary.fromJson);
}

Future<BookSummary> linkSourceBook({
  required String db,
  required LinkedDetails details,
}) async => _one(
  await httpApiClient.call('link_source_book', {'details': details.toJson()}),
  BookSummary.fromJson,
);

Future<LinkedDetails?> linkedBook({required String db, required int id}) async {
  final result = await httpApiClient.call('linked_book', {'id': id});
  return result == null ? null : _one(result, LinkedDetails.fromJson);
}

Future<Uint32List> linkedIds({required String db}) async =>
    Uint32List.fromList([
      for (final value in await httpApiClient.call('linked_ids') as List)
        (value as num).toInt(),
    ]);

Future<StoragePage> storageList({
  required String db,
  String? cursor,
  required int limit,
}) async => _one(
  await httpApiClient.call('storage_list', {'cursor': cursor, 'limit': limit}),
  StoragePage.fromJson,
);

Future<LibraryClearReview> storageClearBooks({
  required String db,
  required String path,
  String? previewId,
}) async => _one(
  await httpApiClient.call('storage_clear_books', {
    'path': path,
    'previewId': previewId,
  }),
  LibraryClearReview.fromJson,
);

Future<LibraryClearReview> storageClearBooksUpload({
  required String db,
  required String name,
  required List<int> bytes,
  String? previewId,
}) async => _one(
  await httpApiClient.call('storage_clear_books_upload', {
    'name': name,
    'data': bytes,
    'previewId': previewId,
  }),
  LibraryClearReview.fromJson,
);

Future<StoragePreview> storageAllPreview({required String db}) async => _one(
  await httpApiClient.call('storage_all_preview', {}),
  StoragePreview.fromJson,
);

Future<int> storageClearAll({
  required String db,
  required String previewId,
}) async =>
    await httpApiClient.call('storage_clear_all', {'previewId': previewId})
        as int;

Future<StoragePreview> storagePreview({
  required String db,
  int? bookId,
  required bool onlyReadChapters,
}) async => _one(
  await httpApiClient.call('storage_preview', {
    'bookId': bookId,
    'onlyReadChapters': onlyReadChapters,
  }),
  StoragePreview.fromJson,
);

Future<int> coverCacheSize({required String db, required bool clear}) async =>
    await httpApiClient.call('cover_cache_size', {'clear': clear}) as int;

Future<void> storageReindex({
  required String db,
  required bool categories,
  required bool approved,
}) async {
  await httpApiClient.call('storage_reindex', {
    'categories': categories,
    'approved': approved,
  });
}

Future<int> storageCleanup({
  required String db,
  int? bookId,
  required bool onlyReadChapters,
  required String previewId,
}) async => (await httpApiClient.call('storage_cleanup', {
  'bookId': bookId,
  'onlyReadChapters': onlyReadChapters,
  'previewId': previewId,
})) as int;

Future<DownloadQueue> _downloadQueue(
  String method, [
  Map<String, dynamic> params = const {},
]) async =>
    _one(await httpApiClient.call(method, params), DownloadQueue.fromJson);

Future<int?> coverAccent({required String db, required int id}) async =>
    await httpApiClient.call('cover_accent', {'id': id}) as int?;

Future<int> downloadsDelay({required String db}) async =>
    await httpApiClient.call('downloads_delay') as int;

Future<void> downloadsSetDelay({
  required String db,
  required int expected,
  required int milliseconds,
}) async {
  await httpApiClient.call('downloads_set_delay', {
    'expected': expected,
    'milliseconds': milliseconds,
  });
}

Future<DownloadQueue> downloadsLoad({required String db}) =>
    _downloadQueue('downloads_load');

Future<Uint32List> downloadsPendingChapters({
  required String db,
  required int bookId,
}) async {
  try {
    final values = await httpApiClient.call('downloads_pending_chapters', {
      'bookId': bookId,
    }) as List;
    return Uint32List.fromList(values.cast<int>());
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'downloads_pending_chapters'") {
      rethrow;
    }
    // Older servers only expose counts. Keep their previous estimates and
    // let the existing admission transaction handle duplicate chapters.
    return Uint32List(0);
  }
}

Future<DownloadQueue?> downloadsPoll({
  required String db,
  required int revision,
}) async {
  final result = await httpApiClient.call('downloads_poll', {
    'revision': revision,
  });
  return result == null ? null : _one(result, DownloadQueue.fromJson);
}

Future<DownloadQueue> queueReviewedUpdates({
  required String db,
  required List<ReviewedUpdate> entries,
}) => _downloadQueue('queue_reviewed_updates', {
  'entries': entries.map((entry) => entry.toJson()).toList(),
});

Future<String> reviewDownloadEviction({
  required String db,
  required int bookId,
  required List<int> chapters,
  required String readRevision,
}) async => await httpApiClient.call('review_download_eviction', {
  'bookId': bookId,
  'chapters': chapters,
  'readRevision': readRevision,
}) as String;

Future<DownloadQueue> evictReviewedDownloads({
  required String db,
  required int bookId,
  required List<int> chapters,
  required String review,
}) => _downloadQueue('evict_reviewed_downloads', {
  'bookId': bookId,
  'chapters': chapters,
  'review': review,
});

Future<DownloadQueue> downloadsAdd({
  required String db,
  required int bookId,
  required List<int> chapters,
}) => _downloadQueue('downloads_add', {'bookId': bookId, 'chapters': chapters});

Future<DownloadQueue> downloadsRepair({
  required String db,
  required int bookId,
  required List<int> chapters,
  required List<String> tokens,
}) => _downloadQueue('downloads_repair', {
  'bookId': bookId,
  'chapters': chapters,
  'tokens': tokens,
});

Future<DownloadSelection> downloadsAddBooks({
  required String db,
  required List<int> bookIds,
  required bool unreadOnly,
}) async => _one(
  await httpApiClient.call('downloads_add_books', {
    'bookIds': bookIds,
    'unreadOnly': unreadOnly,
  }),
  DownloadSelection.fromJson,
);

Future<DownloadQueue> downloadsExclude({
  required String db,
  required int bookId,
  required List<int> chapters,
}) => _downloadQueue('downloads_exclude', {
  'bookId': bookId,
  'chapters': chapters,
});

Future<List<String>?> downloadsReviewControls({
  required String db,
  required int revision,
  required Uint32List bookIds,
}) async {
  try {
    final values = await httpApiClient.call('downloads_review_controls', {
      'revision': revision,
      'bookIds': bookIds,
    }) as List;
    return List<String>.unmodifiable(values.cast<String>());
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'downloads_review_controls'") {
      rethrow;
    }
    return null;
  }
}

Future<DownloadQueue> downloadsControlReviewed({
  required String db,
  required DownloadAction operation,
  required int bookId,
  required String review,
}) => _downloadQueue('downloads_control_reviewed', {
  'operation': operation.name,
  'bookId': bookId,
  'review': review,
});

Future<DownloadQueue> downloadsClearReviewed({
  required String db,
  required int revision,
}) => _downloadQueue('downloads_clear_reviewed', {'revision': revision});

Future<DownloadQueue> downloadsControl({
  required String db,
  required DownloadAction operation,
  int? bookId,
}) => _downloadQueue('downloads_control', {
  'bookId': bookId,
  'operation': operation.name,
});

Future<DownloadQueue> downloadsWork({
  required String db,
  required String dir,
}) => _downloadQueue('downloads_work');

Future<DownloadQueue> downloadsVerify({
  required String db,
  required DownloadChallenge expected,
}) => _downloadQueue('downloads_verify', {'expected': expected.toJson()});

String? get readerPaperOrigin => httpApiClient._paperOrigin;

const _paperMaxBytes = ReaderBackdropStore.maxBytes;

String _paperUpload(Uint8List bytes) {
  if (bytes.length > _paperMaxBytes) throw const RpcFailure('paper.limit');
  return _b64(bytes);
}

Uint8List _paperImage(Object? result) {
  if (result is! String || result.isEmpty) {
    throw const RpcFailure('paper.invalid');
  }
  if (result.length > ((_paperMaxBytes + 2) ~/ 3) * 4) {
    throw const RpcFailure('paper.limit');
  }
  final bytes = _unb64(result);
  if (bytes.length > _paperMaxBytes) throw const RpcFailure('paper.limit');
  return bytes;
}

Future<Uint8List> readerPaperPrepare({required Uint8List bytes}) async =>
    _paperImage(
      await httpApiClient.call('reader_paper_prepare', {
        'bytes': _paperUpload(bytes),
      }),
    );

Future<String?> readerPaperSelection({required String db}) async =>
    await httpApiClient.call('reader_paper_selection') as String?;

Future<Uint8List> readerPaperRead({
  required String db,
  required String expected,
}) async => _paperImage(
  await httpApiClient.call('reader_paper_read', {'expected': expected}),
);

Future<String> readerPaperReplace({
  required String db,
  String? expected,
  required Uint8List bytes,
}) async => await httpApiClient.call('reader_paper_replace', {
  'expected': expected,
  'bytes': _paperUpload(bytes),
}) as String;

Future<void> readerPaperRemove({
  required String db,
  required String expected,
}) async {
  await httpApiClient.call('reader_paper_remove', {'expected': expected});
}

Future<ReaderFontPage> readerFontCatalog({
  required String db,
  required ReaderFontQuery query,
}) async => _one(
  await httpApiClient.call('reader_font_catalog', {'query': query.toJson()}),
  ReaderFontPage.fromJson,
);

Future<Uint8List> readerFontPreview({
  required String db,
  required String family,
  required String variant,
  required String script,
}) async => _unb64(
  await httpApiClient.call('reader_font_preview', {
    'family': family,
    'variant': variant,
    'script': script,
  }),
);

Future<Uint8List?> readerFontPreviewRequest({
  required String db,
  required String family,
  required String variant,
  required String script,
  required String operationId,
}) async {
  try {
    final result = await httpApiClient.call('reader_font_preview_request', {
      'family': family,
      'variant': variant,
      'script': script,
      'operationId': operationId,
    });
    return result == null ? null : _unb64(result);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'reader_font_preview_request'") {
      rethrow;
    }
    return readerFontPreview(
      db: db,
      family: family,
      variant: variant,
      script: script,
    );
  }
}

Future<void> readerFontPreviewCancel({
  required String db,
  required String operationId,
}) async {
  try {
    await httpApiClient.call('reader_font_preview_cancel', {
      'operationId': operationId,
    });
  } on RpcFailure catch (error) {
    // Older servers only support discarding an obsolete result in the client.
    if (error.message != "unknown RPC method 'reader_font_preview_cancel'") {
      rethrow;
    }
  }
}

Future<ReaderFontInfo?> readerFontDownloadRequest({
  required String db,
  required String family,
  required String variant,
  required String operationId,
}) async {
  try {
    final data = await httpApiClient.call('reader_font_download_request', {
      'family': family,
      'variant': variant,
      'operationId': operationId,
    });
    return data == null
        ? null
        : _one<ReaderFontInfo>(data, ReaderFontInfo.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'reader_font_download_request'") {
      rethrow;
    }
    return readerFontDownload(db: db, family: family, variant: variant);
  }
}

Future<void> readerFontDownloadCancel({
  required String db,
  required String operationId,
}) async {
  await httpApiClient.call('reader_font_download_cancel', {
    'operationId': operationId,
  });
}

Future<ReaderFontInfo> readerFontDownload({
  required String db,
  required String family,
  required String variant,
}) async => _one(
  await httpApiClient.call('reader_font_download', {
    'family': family,
    'variant': variant,
  }),
  ReaderFontInfo.fromJson,
);

Future<void> readerFontFavorite({
  required String db,
  required String family,
  required bool value,
}) async {
  await httpApiClient.call('reader_font_favorite', {
    'family': family,
    'value': value,
  });
}

Future<void> readerFontDeselect({
  required String db,
  required String digest,
}) async {
  await httpApiClient.call('reader_font_deselect', {'digest': digest});
}

Future<void> readerFontForget({
  required String db,
  required String digest,
}) async {
  await httpApiClient.call('reader_font_forget', {'digest': digest});
}

Future<void> readerFontKeep({
  required String db,
  required String digest,
}) async {
  await httpApiClient.call('reader_font_keep', {'digest': digest});
}

Future<ReaderFontInfo> readerFontSave({
  required String db,
  required Uint8List data,
  String? digest,
}) async => _one(
  await httpApiClient.call('reader_font_save', {
    'data': _b64(data),
    'digest': digest,
  }),
  ReaderFontInfo.fromJson,
);

Future<Uint8List?> readerFontRead({
  required String db,
  required String digest,
  String? name,
  int? size,
}) async {
  final result = await httpApiClient.call('reader_font_read', {
    'digest': digest,
    'name': name,
    'size': size,
  });
  return result == null ? null : _unb64(result);
}

Future<void> readerFontCollect({
  required String db,
  required List<String> keep,
}) async {
  await httpApiClient.call('reader_font_collect', {'keep': keep});
}

Future<void> validateWave({
  required Uint8List header,
  required int size,
}) async {
  await httpApiClient.call('validate_wave', {
    'header': _b64(header),
    'size': size,
  });
}

Future<void> storeDownload({
  required String db,
  required int id,
  required String url,
  required String text,
}) async {
  await httpApiClient.call('store_download', {
    'id': id,
    'url': url,
    'text': text,
  });
}

Future<void> evictDownload({
  required String db,
  required int id,
  required String url,
}) async {
  await httpApiClient.call('evict_download', {'id': id, 'url': url});
}

Future<ReaderAnnotation> createAnnotation({
  required String db,
  required AnnotationDraft draft,
}) async => _one(
  await httpApiClient.call('create_annotation', {'draft': draft.toJson()}),
  ReaderAnnotation.fromJson,
);

Future<ReaderAnnotation> editAnnotation({
  required String db,
  required int id,
  required int revision,
  required String note,
  required int color,
}) async => _one(
  await httpApiClient.call('edit_annotation', {
    'id': id,
    'revision': revision,
    'note': note,
    'color': color,
  }),
  ReaderAnnotation.fromJson,
);

Future<void> deleteAnnotation({
  required String db,
  required int id,
  required int revision,
}) async {
  await httpApiClient.call('delete_annotation', {
    'id': id,
    'revision': revision,
  });
}

Future<Uint8List> exportNotebook({
  required String db,
  required int bookId,
  required String query,
  int? index,
  int? color,
  required bool notesOnly,
  required bool bookmarks,
  required bool markdown,
}) async {
  try {
    return _unb64(
      await httpApiClient.call('export_notebook', {
        'bookId': bookId,
        'query': query,
        'index': index,
        'color': color,
        'notesOnly': notesOnly,
        'bookmarks': bookmarks,
        'markdown': markdown,
      }),
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'export_notebook'") rethrow;
    throw const RpcFailure('notebook.unsupported');
  }
}

Future<List<ReaderAnnotation>> findAnnotations({
  required String db,
  required int bookId,
  int? index,
  required String query,
  int? color,
  required bool notesOnly,
  required int offset,
  required int limit,
}) async {
  try {
    final result = await httpApiClient.call('find_annotations', {
      'bookId': bookId,
      'index': index,
      'query': query,
      'color': color,
      'notesOnly': notesOnly,
      'offset': offset,
      'limit': limit,
    });
    return _many(result, ReaderAnnotation.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'find_annotations'") rethrow;
    throw const RpcFailure('notebook.upgrade');
  }
}

Future<List<ReaderHighlight>> chapterHighlights({
  required String db,
  required int bookId,
  required int index,
  required int offset,
  required int limit,
}) async {
  try {
    final result = await httpApiClient.call('chapter_highlights', {
      'bookId': bookId,
      'index': index,
      'offset': offset,
      'limit': limit,
    });
    return _many(result, ReaderHighlight.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'chapter_highlights'") rethrow;
    final page = await listAnnotations(
      db: db,
      bookId: bookId,
      index: index,
      offset: offset,
      limit: limit,
    );
    return [
      for (final item in page)
        ReaderHighlight(
          id: item.id,
          startUtf16: item.startUtf16,
          endUtf16: item.endUtf16,
          color: item.color,
          updatedAt: item.updatedAt,
          quote:
              item.status == null &&
                  item.bookId == bookId &&
                  item.index == index
              ? item.quote
              : null,
        ),
    ];
  }
}

Future<List<ReaderAnnotation>> listAnnotations({
  required String db,
  required int bookId,
  int? index,
  required int offset,
  required int limit,
}) async => _many(
  await httpApiClient.call('list_annotations', {
    'bookId': bookId,
    'index': index,
    'offset': offset,
    'limit': limit,
  }),
  ReaderAnnotation.fromJson,
);

Future<List<AnnotationEntry>> annotationSearchPage({
  required String db,
  required int bookId,
  int? index,
  required String query,
  int? color,
  required bool notesOnly,
  required bool includeText,
  required int offset,
  required int limit,
}) async {
  try {
    final result = await httpApiClient.call('annotation_search_page', {
      'bookId': bookId,
      'index': index,
      'query': query,
      'color': color,
      'notesOnly': notesOnly,
      'includeText': includeText,
      'offset': offset,
      'limit': limit,
    });
    return _many(result, AnnotationEntry.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'annotation_search_page'") rethrow;
    throw const RpcFailure('notebook.upgrade');
  }
}

Future<List<AnnotationEntry>> annotationPage({
  required String db,
  int? bookId,
  int? index,
  required bool includeText,
  required int offset,
  required int limit,
}) async => _many(
  await httpApiClient.call('annotation_page', {
    'bookId': bookId,
    'index': index,
    'includeText': includeText,
    'offset': offset,
    'limit': limit,
  }),
  AnnotationEntry.fromJson,
);

Future<TranslationView?> translationReadView({
  required String db,
  required int bookId,
  required int chapterIndex,
}) async {
  try {
    final result = await httpApiClient.call('translation_read_view', {
      'bookId': bookId,
      'chapterIndex': chapterIndex,
    });
    return result == null
        ? null
        : _one<TranslationView>(result, TranslationView.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'translation_read_view'") rethrow;
    throw const RpcFailure('translation.upgrade');
  }
}

Future<SearchPage> translationFindText({
  required String db,
  required int bookId,
  required int chapterIndex,
  required String revision,
  required String query,
  required int fromUtf16,
  required int limit,
}) async {
  try {
    return _one<SearchPage>(
      await httpApiClient.call('translation_find_text', {
        'bookId': bookId,
        'chapterIndex': chapterIndex,
        'revision': revision,
        'query': query,
        'fromUtf16': fromUtf16,
        'limit': limit,
      }),
      SearchPage.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'translation_find_text'") rethrow;
    throw const RpcFailure('translation.upgrade');
  }
}

Future<SearchPage> searchBook({
  required String db,
  required int bookId,
  int? index,
  required String query,
  required int fromIndex,
  required int fromUtf16,
  required int limit,
}) async => _one(
  await httpApiClient.call('search_book', {
    'bookId': bookId,
    'index': index,
    'query': query,
    'fromIndex': fromIndex,
    'fromUtf16': fromUtf16,
    'limit': limit,
  }),
  SearchPage.fromJson,
);

Future<List<ChapterMatch>?> chapterCatalogMatches({
  required String db,
  required ChapterMatchQuery query,
}) async {
  try {
    final result = await httpApiClient.call('chapter_catalog_matches', {
      'query': query.toJson(),
    });
    return result == null ? null : _many(result, ChapterMatch.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'chapter_catalog_matches'") {
      rethrow;
    }
    return null;
  }
}

Future<ChapterCatalogWindow?> openChapterCatalog({
  required String db,
  required int bookId,
}) async {
  try {
    return _one<ChapterCatalogWindow>(
      await httpApiClient.call('open_chapter_catalog', {'bookId': bookId}),
      ChapterCatalogWindow.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'open_chapter_catalog'") rethrow;
    return null;
  }
}

Future<List<ChapterInfo>> chapterCatalogPage({
  required String db,
  required int bookId,
  required int start,
  required String stamp,
}) async => _many(
  await httpApiClient.call('chapter_catalog_page', {
    'bookId': bookId,
    'start': start,
    'stamp': stamp,
  }),
  ChapterInfo.fromJson,
);

Future<List<ChapterInfo>?> chapterCatalogBatch({
  required String db,
  required int bookId,
  required int start,
  required List<String> stamps,
}) async {
  try {
    return _many(
      await httpApiClient.call('chapter_catalog_batch', {
        'bookId': bookId,
        'start': start,
        'stamps': stamps,
      }),
      ChapterInfo.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'chapter_catalog_batch'") rethrow;
    return null;
  }
}

Future<ChapterCatalog?> chapterCatalog({
  required String db,
  required int bookId,
}) async {
  try {
    return _one<ChapterCatalog>(
      await httpApiClient.call('chapter_catalog', {'bookId': bookId}),
      ChapterCatalog.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'chapter_catalog'") rethrow;
    return null;
  }
}

Future<ChapterFlagChange> changeChapterFlags({
  required String db,
  required int bookId,
  required List<int> indices,
  required bool bookmark,
  required bool value,
  required String revision,
}) async => _one(
  await httpApiClient.call('change_chapter_flags', {
    'bookId': bookId,
    'indices': indices,
    'bookmark': bookmark,
    'value': value,
    'revision': revision,
  }),
  ChapterFlagChange.fromJson,
);

Future<int> batchChapters({
  required String db,
  required int bookId,
  required List<int> indices,
  bool? read,
  bool? bookmarked,
}) async => (await httpApiClient.call('batch_chapters', {
  'bookId': bookId,
  'indices': indices,
  'read': read,
  'bookmarked': bookmarked,
})) as int;

Future<int> evictChapters({
  required String db,
  required int bookId,
  required List<String> urls,
}) async => (await httpApiClient.call('evict_chapters', {
  'bookId': bookId,
  'urls': urls,
})) as int;

Future<MigrationCandidates> migrationCandidates({
  required String db,
  String? sourceId,
  required int after,
  required String query,
}) async => _one(
  await httpApiClient.call('migration_candidates', {
    'sourceId': sourceId,
    'after': after,
    'query': query,
  }),
  MigrationCandidates.fromJson,
);

Future<MigrationOrigin?> migrationOrigin({
  required String db,
  required int bookId,
}) async {
  final result = await httpApiClient.call('migration_origin', {
    'bookId': bookId,
  });
  return result == null ? null : _one(result, MigrationOrigin.fromJson);
}

Future<CatalogLink?> linkedCatalog({
  required String db,
  required String sourceId,
  required String bookUrl,
  String? chapterUrl,
}) async {
  final result = await httpApiClient.call('linked_catalog', {
    'sourceId': sourceId,
    'bookUrl': bookUrl,
    'chapterUrl': chapterUrl,
  });
  return result == null ? null : _one(result, CatalogLink.fromJson);
}

Future<BookLinks> bookLinks({required String db, required int bookId}) async {
  try {
    return _one<BookLinks>(
      await httpApiClient.call('book_links', {'bookId': bookId}),
      BookLinks.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'book_links'") rethrow;
    final state = await linkedState(db: db, bookId: bookId);
    final origin = await migrationOrigin(db: db, bookId: bookId);
    final saved = state?.details;
    return BookLinks(
      origin: origin,
      active: state == null || saved == null
          ? null
          : ActiveBookLink(
              sourceId: saved.sourceId,
              bookUrl: saved.bookUrl,
              title: saved.title,
              author: saved.author,
              synopsis: saved.synopsis,
              genres: saved.genres,
              publicationStatus: saved.publicationStatus,
              revision: state.revision,
              ordinals: state.ordinals,
            ),
    );
  }
}

Future<LinkedChapterWindow?> linkedChapterWindow({
  required String db,
  required int bookId,
  required List<int> ordinals,
}) async {
  try {
    final result = await httpApiClient.call('linked_chapter_window', {
      'bookId': bookId,
      'ordinals': ordinals,
    });
    return result == null
        ? null
        : _one<LinkedChapterWindow>(result, LinkedChapterWindow.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'linked_chapter_window'") rethrow;
    // Older servers only expose the complete, revision-bound mapping.
    final previous = await linkedState(db: db, bookId: bookId);
    if (previous == null) return null;
    final wanted = ordinals.toSet();
    final selected = {
      for (final (i, ordinal) in previous.ordinals.indexed)
        if (wanted.contains(ordinal)) ordinal: previous.details.chapters[i],
    };
    return LinkedChapterWindow(
      sourceId: previous.details.sourceId,
      revision: previous.revision,
      ordinals: Uint32List.fromList([
        for (final ordinal in ordinals)
          if (selected.containsKey(ordinal)) ordinal,
      ]),
      chapters: [for (final ordinal in ordinals) ?selected[ordinal]],
    );
  }
}

Future<LinkedState?> linkedState({
  required String db,
  required int bookId,
}) async {
  final result = await httpApiClient.call('linked_state', {'bookId': bookId});
  return result == null ? null : _one(result, LinkedState.fromJson);
}

Future<ProviderRecoveryPlan> previewProviderRecovery({
  required String db,
  required ProviderRecoveryDraft draft,
}) async => _one(
  await httpApiClient.call('preview_provider_recovery', {
    'draft': draft.toJson(),
  }),
  ProviderRecoveryPlan.fromJson,
);

Future<BookSummary> applyProviderRecovery({
  required String db,
  required ProviderRecoveryDraft draft,
  required String token,
}) async => _one(
  await httpApiClient.call('apply_provider_recovery', {
    'draft': draft.toJson(),
    'token': token,
  }),
  BookSummary.fromJson,
);

Future<ProviderState> providerLinks({
  required String db,
  required int bookId,
}) async => _one(
  await httpApiClient.call('provider_links', {'bookId': bookId}),
  ProviderState.fromJson,
);

Future<List<ProviderTarget>> providerTargets({
  required String db,
  required int bookId,
  required String workKey,
  required int revision,
}) async => _many(
  await httpApiClient.call('provider_targets', {
    'bookId': bookId,
    'workKey': workKey,
    'revision': revision,
  }),
  ProviderTarget.fromJson,
);

Future<ProviderReview> previewProviderLinks({
  required String db,
  required ProviderDraft draft,
}) async => _one(
  await httpApiClient.call('preview_provider_links', {'draft': draft.toJson()}),
  ProviderReview.fromJson,
);

Future<ProviderState> applyProviderLinks({
  required String db,
  required ProviderDraft draft,
  required String token,
}) async => _one(
  await httpApiClient.call('apply_provider_links', {
    'draft': draft.toJson(),
    'token': token,
  }),
  ProviderState.fromJson,
);

Future<List<ProviderMatch>> resolveExternalId({
  required String db,
  required String scheme,
  required String value,
}) async => _many(
  await httpApiClient.call('resolve_external_id', {
    'scheme': scheme,
    'value': value,
  }),
  ProviderMatch.fromJson,
);

Future<MigrationPlan> previewMigration({
  required String db,
  required MigrationDraft draft,
}) async => _one(
  await httpApiClient.call('preview_migration', {'draft': draft.toJson()}),
  MigrationPlan.fromJson,
);

Future<BookSummary> applyMigration({
  required String db,
  required MigrationDraft draft,
  required String token,
}) async => _one(
  await httpApiClient.call('apply_migration', {
    'draft': draft.toJson(),
    'token': token,
  }),
  BookSummary.fromJson,
);

Future<BookSummary> undoMigration({
  required String db,
  required int bookId,
  required int revision,
}) async => _one(
  await httpApiClient.call('undo_migration', {
    'bookId': bookId,
    'revision': revision,
  }),
  BookSummary.fromJson,
);

Future<void> storeLinkedDownload({
  required String db,
  required int bookId,
  required int revision,
  required int index,
  required String url,
  required String text,
}) async {
  await httpApiClient.call('store_linked_download', {
    'bookId': bookId,
    'revision': revision,
    'index': index,
    'url': url,
    'text': text,
  });
}

Future<List<RefreshTarget>> refreshTargets({
  required String db,
  required List<int> bookIds,
}) async => _many(
  await httpApiClient.call('refresh_targets', {'bookIds': bookIds}),
  RefreshTarget.fromJson,
);

Future<RefreshResult> refreshAndDownload({
  required String db,
  required int bookId,
  required int revision,
  required LinkedDetails details,
}) async => _one(
  await httpApiClient.call('refresh_and_download', {
    'bookId': bookId,
    'revision': revision,
    'details': details.toJson(),
  }),
  RefreshResult.fromJson,
);

Future<RefreshResult> refreshLinkedBookCounted({
  required String db,
  required int bookId,
  required int revision,
  required LinkedDetails details,
}) async => _one(
  await httpApiClient.call('refresh_linked_book_counted', {
    'bookId': bookId,
    'revision': revision,
    'details': details.toJson(),
  }),
  RefreshResult.fromJson,
);

Future<BookSummary> refreshLinkedBook({
  required String db,
  required int bookId,
  required int revision,
  required LinkedDetails details,
}) async => _one(
  await httpApiClient.call('refresh_linked_book', {
    'bookId': bookId,
    'revision': revision,
    'details': details.toJson(),
  }),
  BookSummary.fromJson,
);

Future<int> evictLinkedChapters({
  required String db,
  required int bookId,
  required int revision,
  required List<String> urls,
}) async => (await httpApiClient.call('evict_linked_chapters', {
  'bookId': bookId,
  'revision': revision,
  'urls': urls,
})) as int;

Future<BookSummary> saveLinkedCover({
  required String db,
  required int bookId,
  required int revision,
  required String url,
  required List<int> bytes,
}) async => _one(
  await httpApiClient.call('save_linked_cover', {
    'bookId': bookId,
    'revision': revision,
    'url': url,
    'bytes': _b64(bytes),
  }),
  BookSummary.fromJson,
);

Future<bool> recordReading({
  required String db,
  required ReadingSession session,
}) async =>
    await httpApiClient.call('record_reading', {'session': session.toJson()})
        as bool;

Future<ReadingStatistics> readingStatistics({
  required String db,
  required int today,
}) async => _one(
  await httpApiClient.call('reading_statistics', {'today': today}),
  ReadingStatistics.fromJson,
);

Future<List<ReadingHour>?> readingHours({
  required String db,
  required int day,
}) async {
  try {
    return _many(
      await httpApiClient.call('reading_hours', {'day': day}),
      ReadingHour.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'reading_hours'") rethrow;
    return null;
  }
}

Future<ReadingResetPlan?> reviewReadingReset({required String db}) async {
  try {
    return _one<ReadingResetPlan>(
      await httpApiClient.call('review_reading_reset'),
      ReadingResetPlan.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'review_reading_reset'") rethrow;
    return null;
  }
}

Future<bool> applyReadingReset({
  required String db,
  required String revision,
}) async =>
    await httpApiClient.call('apply_reading_reset', {'revision': revision})
        as bool;

Future<void> setReadingGoals({
  required String db,
  required ReadingGoals goals,
}) async {
  await httpApiClient.call('set_reading_goals', {'goals': goals.toJson()});
}

Future<bool> replaceReadingGoals({
  required String db,
  required ReadingGoals expected,
  required ReadingGoals goals,
}) async => await httpApiClient.call('replace_reading_goals', {
  'expected': expected.toJson(),
  'goals': goals.toJson(),
}) as bool;

Future<void> clearReadingStatistics({required String db}) async {
  await httpApiClient.call('clear_reading_statistics');
}

Future<String?> markShelfRead({
  required String db,
  required List<int> bookIds,
  required bool read,
}) async => await httpApiClient.call('mark_shelf_read', {
  'bookIds': bookIds,
  'read': read,
}) as String?;

Future<bool> restoreShelfRead({
  required String db,
  required String token,
}) async =>
    await httpApiClient.call('restore_shelf_read', {'token': token}) as bool;

Future<FilingReview> reviewShelfFiling({
  required String db,
  required List<int> bookIds,
  required FilingPurpose purpose,
}) async => _one(
  await httpApiClient.call('review_shelf_filing', {
    'bookIds': bookIds,
    'purpose': purpose.name,
  }),
  FilingReview.fromJson,
);

Future<void> changeShelfCategoriesChecked({
  required String db,
  required List<int> bookIds,
  required List<int> added,
  required List<int> removed,
  required String revision,
}) async {
  await httpApiClient.call('change_shelf_categories_checked', {
    'bookIds': bookIds,
    'added': added,
    'removed': removed,
    'revision': revision,
  });
}

Future<void> unfileShelfChecked({
  required String db,
  required List<int> bookIds,
  required String revision,
}) async {
  await httpApiClient.call('unfile_shelf_checked', {
    'bookIds': bookIds,
    'revision': revision,
  });
}

Future<void> changeShelfCategories({
  required String db,
  required List<int> bookIds,
  required List<int> added,
  required List<int> removed,
}) async {
  await httpApiClient.call('change_shelf_categories', {
    'bookIds': bookIds,
    'added': added,
    'removed': removed,
  });
}

Future<void> unfileShelf({
  required String db,
  required List<int> bookIds,
}) async {
  await httpApiClient.call('unfile_shelf', {'bookIds': bookIds});
}

Future<PluginLibrary> pluginList({required String dir}) async =>
    _one(await httpApiClient.call('plugin_list'), PluginLibrary.fromJson);

Future<List<PluginOffer>> pluginCatalog({
  required String url,
  required bool consent,
}) async => _many(
  await httpApiClient.call('plugin_catalog', {'url': url, 'consent': consent}),
  PluginOffer.fromJson,
);

Future<PluginItem> pluginInspect({required List<int> bytes}) async => _one(
  await httpApiClient.call('plugin_inspect', {'bytes': _b64(bytes)}),
  PluginItem.fromJson,
);

Future<PluginLibrary> pluginImport({
  required String dir,
  required List<int> bytes,
  required String sha256,
  required int revision,
  required bool consent,
}) async => _one(
  await httpApiClient.call('plugin_import', {
    'bytes': _b64(bytes),
    'sha256': sha256,
    'revision': revision,
    'consent': consent,
  }),
  PluginLibrary.fromJson,
);

Future<PluginInstallReview> pluginPreviewInstall({
  required String dir,
  required String url,
  required String id,
  required String sha256,
  required int revision,
  required bool consent,
}) async => _one(
  await httpApiClient.call('plugin_preview_install', {
    'url': url,
    'id': id,
    'sha256': sha256,
    'revision': revision,
    'consent': consent,
  }),
  PluginInstallReview.fromJson,
);

Future<PluginLibrary> pluginInstallReviewed({
  required String dir,
  required String url,
  required String id,
  required String sha256,
  required int revision,
  required String token,
  required bool consent,
}) async => _one(
  await httpApiClient.call('plugin_install_reviewed', {
    'url': url,
    'id': id,
    'sha256': sha256,
    'revision': revision,
    'token': token,
    'consent': consent,
  }),
  PluginLibrary.fromJson,
);

Future<PluginToolInfo> pluginToolInfo({
  required String dir,
  required String id,
  required int revision,
}) async => _one(
  await httpApiClient.call('plugin_tool_info', {
    'id': id,
    'revision': revision,
  }),
  PluginToolInfo.fromJson,
);

Future<PluginToolResult> pluginRunTool({
  required String dir,
  required String id,
  required int revision,
  required String sha256,
  required String text,
  required List<int> bytes,
  String? approvedOrigin,
  required bool consent,
}) async => _one(
  await httpApiClient.call('plugin_run_tool', {
    'id': id,
    'sha256': sha256,
    'revision': revision,
    'text': text,
    'bytes': _b64(bytes),
    'approvedOrigin': approvedOrigin,
    'consent': consent,
  }),
  PluginToolResult.fromJson,
);

Future<PluginLibrary> pluginInstall({
  required String dir,
  required String url,
  required String id,
  required String sha256,
  required int revision,
  required bool consent,
}) async => _one(
  await httpApiClient.call('plugin_install', {
    'url': url,
    'id': id,
    'sha256': sha256,
    'revision': revision,
    'consent': consent,
  }),
  PluginLibrary.fromJson,
);

Future<PluginLibrary> pluginUpgrade({
  required String dir,
  required String url,
  required List<String> digests,
  required int revision,
  required bool consent,
}) async => _one(
  await httpApiClient.call('plugin_upgrade', {
    'url': url,
    'digests': digests,
    'revision': revision,
    'consent': consent,
  }),
  PluginLibrary.fromJson,
);

Future<PluginLibrary> pluginChange({
  required String dir,
  required String id,
  required String action,
  required int revision,
  required bool consent,
}) async => _one(
  await httpApiClient.call('plugin_change', {
    'id': id,
    'action': action,
    'revision': revision,
    'consent': consent,
  }),
  PluginLibrary.fromJson,
);

Future<List<String>> wasmListRepositories({required String dir}) async => [
  for (final value
      in await httpApiClient.call('wasm_list_repositories') as List)
    value as String,
];

Future<void> wasmAddRepository({
  required String dir,
  required String url,
}) async {
  await httpApiClient.call('wasm_add_repository', {'url': url});
}

Future<void> wasmRemoveRepository({
  required String dir,
  required String url,
}) async {
  await httpApiClient.call('wasm_remove_repository', {'url': url});
}

Future<WasmRepoIndex> wasmFetchRepositoryIndex({required String url}) async =>
    _one(
      await httpApiClient.call('wasm_fetch_repository_index', {'url': url}),
      WasmRepoIndex.fromJson,
    );

Future<WasmRepoIndex> wasmFetchRepositoryIndexForPreview({
  required String dir,
  required String url,
}) async => _one(
  await httpApiClient.call('wasm_fetch_repository_index_for_preview', {
    'url': url,
  }),
  WasmRepoIndex.fromJson,
);

Future<WasmRepoIndex> wasmFetchRepositoryIndexCached({
  required String dir,
  required String url,
}) async => _one(
  await httpApiClient.call('wasm_fetch_repository_index_cached', {'url': url}),
  WasmRepoIndex.fromJson,
);

Future<Uint8List?> wasmRepositoryIcon({
  required String dir,
  required String repositoryUrl,
  required String sourceId,
  required String moduleSha256,
  required String iconUrl,
}) async {
  final raw = await httpApiClient.call('wasm_repository_icon', {
    'repositoryUrl': repositoryUrl,
    'sourceId': sourceId,
    'moduleSha256': moduleSha256,
    'iconUrl': iconUrl,
  });
  return raw == null ? null : _unb64(raw);
}

Future<Uint8List?> wasmSourceIcon({
  required String dir,
  required String sourceId,
  required String moduleSha256,
}) async {
  final raw = await httpApiClient.call('wasm_source_icon', {
    'sourceId': sourceId,
    'moduleSha256': moduleSha256,
  });
  return raw == null ? null : _unb64(raw);
}

Future<WasmBookPageSnapshot> wasmBookPageOpen({
  required String db,
  required String dir,
  required int bookId,
  required int revision,
  required String sourceId,
  required String bookUrl,
  required bool plain,
}) async => _one(
  await httpApiClient.call('wasm_book_page_open', {
    'bookId': bookId,
    'revision': revision,
    'sourceId': sourceId,
    'bookUrl': bookUrl,
    'plain': plain,
  }),
  WasmBookPageSnapshot.fromJson,
);

Future<WasmBookPageReview> wasmBookPagePrepare({
  required String db,
  required String dir,
  required String sessionId,
  required String pageId,
  required String action,
}) async => _one(
  await httpApiClient.call('wasm_book_page_prepare', {
    'sessionId': sessionId,
    'pageId': pageId,
    'action': action,
  }),
  WasmBookPageReview.fromJson,
);

Future<void> wasmBookPageApply({
  required String db,
  required String dir,
  required String sessionId,
  required String pageId,
  required String action,
  required String receipt,
}) async {
  await httpApiClient.call('wasm_book_page_apply', {
    'sessionId': sessionId,
    'pageId': pageId,
    'action': action,
    'receipt': receipt,
  });
}

Future<void> wasmBookPageDiscard({
  required String db,
  required String dir,
  required String sessionId,
  required String receipt,
}) async {
  await httpApiClient.call('wasm_book_page_discard', {
    'sessionId': sessionId,
    'receipt': receipt,
  });
}

Future<void> wasmBookPageClose({
  required String db,
  required String dir,
  required String sessionId,
}) async {
  await httpApiClient.call('wasm_book_page_close', {'sessionId': sessionId});
}

Future<WasmLegacyMatch?> wasmLegacyMatch({
  required String db,
  required String dir,
  required int bookId,
}) async {
  final value = await httpApiClient.call('wasm_legacy_match', {
    'bookId': bookId,
  });
  return value == null ? null : _one(value, WasmLegacyMatch.fromJson);
}

Future<List<WasmSourceProfile>> wasmListSourceProfiles({
  required String dir,
}) async => _many(
  await httpApiClient.call('wasm_list_source_profiles'),
  WasmSourceProfile.fromJson,
);

Future<List<WasmInstalledSource>> wasmListSources({
  required String dir,
}) async => _many(
  await httpApiClient.call('wasm_list_sources'),
  WasmInstalledSource.fromJson,
);

Future<List<WasmRequestAccess>> wasmSourceAccess({
  required String dir,
  required WasmSourceSelection selection,
}) async => _many(
  await httpApiClient.call('wasm_source_access', {
    'selection': selection.toJson(),
  }),
  WasmRequestAccess.fromJson,
);

Future<List<WasmRequestAccess>> wasmSourceSetAccess({
  required String dir,
  required WasmSourceSelection selection,
  required WasmRequestApproval approval,
}) async {
  if (approval.bearer.isNotEmpty || approval.refreshBearer.isNotEmpty) {
    throw const RpcFailure('source.permission');
  }
  return _many(
    await httpApiClient.call('wasm_source_set_access', {
      'selection': selection.toJson(),
      'approval': approval.toJson(),
    }),
    WasmRequestAccess.fromJson,
  );
}

Future<void> wasmRevokeAccess({required String dir}) async {
  await httpApiClient.call('wasm_revoke_access');
}

Future<List<WasmSourceRecovery>> wasmSourceRecoverySet({
  required String dir,
  required WasmSourceSelection selection,
}) async => _many(
  await httpApiClient.call('wasm_source_recovery_set', {
    'selection': selection.toJson(),
  }),
  WasmSourceRecovery.fromJson,
);

Future<void> wasmSourceRollbackSet({
  required String dir,
  required WasmSourceSelection selection,
  required List<WasmSourceRecovery> reviewed,
  required bool consent,
}) async {
  await httpApiClient.call('wasm_source_rollback_set', {
    'selection': selection.toJson(),
    'reviewed': [for (final item in reviewed) item.toJson()],
    'consent': consent,
  });
}

Future<WasmInstalledSource?> wasmSourceRollbackCandidate({
  required String dir,
  required WasmSourceSelection selection,
}) async {
  final row = await httpApiClient.call('wasm_source_rollback_candidate', {
    'selection': selection.toJson(),
  });
  return row == null ? null : _one(row, WasmInstalledSource.fromJson);
}

Future<WasmInstalledSource> wasmSourceRollback({
  required String dir,
  required WasmSourceSelection selection,
  required WasmInstalledSource reviewed,
  required bool consent,
}) async => _one(
  await httpApiClient.call('wasm_source_rollback', {
    'selection': selection.toJson(),
    'reviewed': reviewed.toJson(),
    'consent': consent,
  }),
  WasmInstalledSource.fromJson,
);

Future<List<WasmSourceInspect>> wasmInspectVariants({
  required List<int> wasmBytes,
}) async {
  final value = await httpApiClient.call('wasm_inspect_variants', {
    'wasmBytes': _b64(wasmBytes),
  });
  return _many(value, WasmSourceInspect.fromJson);
}

Future<WasmInstalledSource> wasmInstallVariant({
  required String dir,
  required List<int> wasmBytes,
  required String sourceId,
  required String sha256,
  required List<String> approvedOrigins,
  required List<String> coverOrigins,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_install_variant', {
    'wasmBytes': _b64(wasmBytes),
    'sourceId': sourceId,
    'sha256': sha256,
    'approvedOrigins': approvedOrigins,
    'coverOrigins': coverOrigins,
    'consent': consent,
  });
  return _one(value, WasmInstalledSource.fromJson);
}

Future<VideoQualityPage> wasmSourceVideoOptions({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String choiceId,
  required int page,
}) async {
  final value = await httpApiClient.call('wasm_source_video_options', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'choiceId': choiceId,
    'page': page,
  });
  return _one(value, VideoQualityPage.fromJson);
}

Future<WasmSavedMediaReview?> wasmSavedMediaReview({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
}) async {
  final value = await httpApiClient.call('wasm_saved_media_review', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
  });
  return value == null ? null : _one(value, WasmSavedMediaReview.fromJson);
}

Future<WasmSavedMedia> wasmSavedMediaAdd({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required WasmSavedMediaReview reviewed,
  required bool consent,
}) async => _one(
  await httpApiClient.call('wasm_saved_media_add', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'reviewed': reviewed.toJson(),
    'consent': consent,
  }),
  WasmSavedMedia.fromJson,
);

Future<WasmSavedMediaPage> wasmSavedMediaPage({
  required String db,
  required String query,
  int? before,
}) async => _one(
  await httpApiClient.call('wasm_saved_media_page', {
    'query': query,
    'before': ?before,
  }),
  WasmSavedMediaPage.fromJson,
);

Future<WasmLibraryMediaPage> wasmLibraryMedia({
  required String db,
  required String mode,
  required String search,
  int? before,
  required int limit,
}) async => _one(
  await httpApiClient.call('wasm_library_media', {
    'mode': mode,
    'search': search,
    'before': ?before,
    'limit': limit,
  }),
  WasmLibraryMediaPage.fromJson,
);

Future<WasmMediaVisits> wasmMediaVisits({
  required String db,
  required String search,
  String? before,
  required int limit,
  required bool latest,
}) async => _one(
  await httpApiClient.call('wasm_media_visits', {
    'search': search,
    'before': ?before,
    'limit': limit,
    'latest': latest,
  }),
  WasmMediaVisits.fromJson,
);

Future<WasmMediaVisitTarget> wasmMediaVisitTarget({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String token,
  required List<String> episodeKeys,
}) async => _one(
  await httpApiClient.call('wasm_media_visit_target', {
    'selection': selection.toJson(),
    'token': token,
    'episodeKeys': episodeKeys,
  }),
  WasmMediaVisitTarget.fromJson,
);

Future<void> wasmMediaVisitRemove({
  required String db,
  required String token,
  required bool consent,
}) async {
  await httpApiClient.call('wasm_media_visit_remove', {
    'token': token,
    'consent': consent,
  });
}

Future<IllustratedProgress?> wasmIllustratedVisit({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required WasmIllustratedVisit request,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_visit', {
    'selection': selection.toJson(),
    'request': request.toJson(),
  });
  return value == null ? null : _one(value, IllustratedProgress.fromJson);
}

Future<void> wasmSavedMediaCacheArtwork({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required int savedId,
  required String imageUrl,
}) async {
  await httpApiClient.call('wasm_saved_media_cache_artwork', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'savedId': savedId,
    'imageUrl': imageUrl,
  });
}

Future<void> wasmSavedMediaRemove({
  required String db,
  required WasmSavedMedia item,
  required bool consent,
}) async {
  await httpApiClient.call('wasm_saved_media_remove', {
    'item': item.toJson(),
    'consent': consent,
  });
}

Future<IllustratedOwner?> wasmIllustratedOwner({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  int? bookId,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_owner', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'bookId': ?bookId,
  });
  return value == null ? null : _one(value, IllustratedOwner.fromJson);
}

Future<int> wasmSavedMediaPosition({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required IllustratedEdit edit,
}) async => await httpApiClient.call('wasm_saved_media_position', {
  'selection': selection.toJson(),
  'bookUrl': bookUrl,
  'edit': edit.toJson(),
}) as int;

Future<ProviderIdentity?> wasmSourceIdentity({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
}) async {
  final value = await httpApiClient.call('wasm_source_identity', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
  });
  return value == null ? null : _one(value, ProviderIdentity.fromJson);
}

Future<IllustratedChapterOpen> wasmIllustratedOpenChapter({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required IllustratedChapterRequest request,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_open_chapter', {
    'selection': selection.toJson(),
    'request': request.toJson(),
  });
  return _one(value, IllustratedChapterOpen.fromJson);
}

Future<IllustratedIndex> wasmIllustratedIndex({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_index', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
  });
  return _one(value, IllustratedIndex.fromJson);
}

Future<IllustratedIndex> wasmIllustratedResolveIndex({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String token,
  required List<String> approvedOrigins,
  required String operationId,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_resolve_index', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'token': token,
    'approvedOrigins': approvedOrigins,
    'operationId': operationId,
    'consent': consent,
  });
  return _one(value, IllustratedIndex.fromJson);
}

Future<IllustratedPlan> wasmIllustratedResolvePlan({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String token,
  required String chapterKey,
  required List<String> approvedOrigins,
  required String operationId,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_resolve_plan', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'token': token,
    'chapterKey': chapterKey,
    'approvedOrigins': approvedOrigins,
    'operationId': operationId,
    'consent': consent,
  });
  return _one(value, IllustratedPlan.fromJson);
}

Future<void> wasmIllustratedCancelLookup({
  required String dir,
  required WasmSourceSelection selection,
  required String operationId,
}) async {
  await httpApiClient.call('wasm_illustrated_cancel_lookup', {
    'selection': selection.toJson(),
    'operationId': operationId,
  });
}

Future<void> wasmIllustratedCloseIndex({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String token,
}) async {
  await httpApiClient.call('wasm_illustrated_close_index', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'token': token,
  });
}

Future<List<IllustratedChapter>> wasmIllustratedCatalog({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_catalog', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
  });
  return _many(value, IllustratedChapter.fromJson);
}

Future<IllustratedPlan> wasmIllustratedPlan({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String chapterKey,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_plan', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'chapterKey': chapterKey,
  });
  return _one(value, IllustratedPlan.fromJson);
}

Future<Uint8List> wasmIllustratedReadTrimmedPage({
  required String dir,
  required WasmSourceSelection selection,
  required IllustratedRead request,
}) async => _unb64(
  await httpApiClient.call('wasm_illustrated_read_trimmed_page', {
    'selection': selection.toJson(),
    'request': request.toJson(),
  }),
);

Future<Uint8List> wasmIllustratedReadPage({
  required String dir,
  required WasmSourceSelection selection,
  required IllustratedRead request,
}) async => _unb64(
  await httpApiClient.call('wasm_illustrated_read_page', {
    'selection': selection.toJson(),
    'request': request.toJson(),
  }),
);

Future<Uint8List> wasmIllustratedImage({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String chapterKey,
  required String pageId,
  required List<String> approvedOrigins,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_image', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'chapterKey': chapterKey,
    'pageId': pageId,
    'approvedOrigins': approvedOrigins,
    'consent': consent,
  });
  return _unb64(value);
}

Future<void> wasmIllustratedClose({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String chapterKey,
  required String pageId,
}) async {
  await httpApiClient.call('wasm_illustrated_close', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'chapterKey': chapterKey,
    'pageId': pageId,
  });
}

Future<List<VideoCue>> videoEmbeddedSubtitles({
  required List<String> chunks,
}) async {
  final value = await httpApiClient.call('video_embedded_subtitles', {
    'chunks': chunks,
  });
  return _many(value, VideoCue.fromJson);
}

Future<SourcePreferences?> wasmSourcePreferences({
  required String dir,
  required WasmSourceSelection selection,
}) async {
  final value = await httpApiClient.call('wasm_source_preferences', {
    'selection': selection.toJson(),
  });
  return value == null ? null : _one(value, SourcePreferences.fromJson);
}

Future<SourcePreferences> wasmSourceEditPreference({
  required String dir,
  required WasmSourceSelection selection,
  required String revision,
  required String key,
  required List<String> values,
}) async {
  final value = await httpApiClient.call('wasm_source_edit_preference', {
    'selection': selection.toJson(),
    'revision': revision,
    'key': key,
    'values': values,
  });
  return _one(value, SourcePreferences.fromJson);
}

Future<List<SourceHealth>> wasmSourceHealth({
  required String dir,
  required WasmSourceSelection selection,
}) async {
  final value = await httpApiClient.call('wasm_source_health', {
    'selection': selection.toJson(),
  });
  return _many(value, SourceHealth.fromJson);
}

Future<BookUpdatePolicy> bookUpdatePolicy({
  required String db,
  required int bookId,
}) async {
  final value = await httpApiClient.call('book_update_policy', {
    'bookId': bookId,
  });
  return _one(value, BookUpdatePolicy.fromJson);
}

Future<BookUpdatePolicy> setBookUpdatePolicy({
  required String db,
  required BookUpdatePolicy policy,
}) async {
  final value = await httpApiClient.call('set_book_update_policy', {
    'policy': policy.toJson(),
  });
  return _one(value, BookUpdatePolicy.fromJson);
}

Future<List<RefreshTarget>> bulkRefreshTargets({
  required String db,
  required List<int> bookIds,
}) async {
  final value = await httpApiClient.call('bulk_refresh_targets', {
    'bookIds': bookIds,
  });
  return _many(value, RefreshTarget.fromJson);
}

Future<List<OfflineMedia>> offlineMediaList({required String dir}) async {
  final value = await httpApiClient.call('offline_media_list', {});
  return _many(value, OfflineMedia.fromJson);
}

Future<List<OfflineMediaStatus>> offlineMediaLibrary({
  required String db,
  required String dir,
  required bool incognito,
}) async {
  try {
    final value = await httpApiClient.call('offline_media_library', {
      'incognito': incognito,
    });
    return _many(value, OfflineMediaStatus.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'offline_media_library'") rethrow;
    return [
      for (final item in await offlineMediaList(dir: dir))
        OfflineMediaStatus(media: item, resumeMs: 0, durationMs: 0),
    ];
  }
}

Future<OfflineMedia> offlineMediaStart({
  required String dir,
  required String ticket,
  required String title,
  required bool approved,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('offline_media_start', {
    'ticket': ticket,
    'title': title,
    'approved': approved,
    'incognito': incognito,
  });
  return _one(value, OfflineMedia.fromJson);
}

// Episode context is optional on the existing start operation. A previous
// server can ignore this display metadata without retrying the download.
Future<OfflineMedia> offlineMediaStartEpisode({
  required String dir,
  required String ticket,
  required String title,
  required bool approved,
  required bool incognito,
  required OfflineEpisode episode,
}) async => _one(
  await httpApiClient.call('offline_media_start', {
    'ticket': ticket,
    'title': title,
    'approved': approved,
    'incognito': incognito,
    'episode': episode.toJson(),
  }),
  OfflineMedia.fromJson,
);

Future<OfflineMedia> offlineMediaResume({
  required String dir,
  required String id,
  required String ticket,
  required bool approved,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('offline_media_resume', {
    'id': id,
    'ticket': ticket,
    'approved': approved,
    'incognito': incognito,
  });
  return _one(value, OfflineMedia.fromJson);
}

Future<OfflineMedia> offlineMediaSaveSubtitle({
  required String dir,
  required String id,
  required String ticket,
  required int index,
  required String language,
  required bool approved,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('offline_media_save_subtitle', {
    'id': id,
    'ticket': ticket,
    'index': index,
    'language': language,
    'approved': approved,
    'incognito': incognito,
  });
  return _one(value, OfflineMedia.fromJson);
}

Future<OfflineCaptionList?> offlineMediaCaptions({
  required String dir,
  required String id,
  String? ticket,
  required bool incognito,
}) async {
  try {
    final value = await httpApiClient.call('offline_media_captions', {
      'id': id,
      'ticket': ticket,
      'incognito': incognito,
    });
    return _one<OfflineCaptionList>(value, OfflineCaptionList.fromJson);
  } on RpcFailure catch (error) {
    // Only the original one-track action is safe on an older server.
    if (error.message == "unknown RPC method 'offline_media_captions'") {
      return null;
    }
    rethrow;
  }
}

Future<OfflineCaptionList> offlineMediaSaveCaption({
  required String dir,
  required String id,
  required String ticket,
  required int index,
  required String language,
  required String revision,
  int? replace,
  required bool approved,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('offline_media_save_caption', {
    'id': id,
    'ticket': ticket,
    'index': index,
    'language': language,
    'revision': revision,
    'replace': replace,
    'approved': approved,
    'incognito': incognito,
  });
  return _one(value, OfflineCaptionList.fromJson);
}

Future<OfflineCaptionList> offlineMediaRemoveCaption({
  required String dir,
  required String id,
  required int index,
  required String revision,
  required bool approved,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('offline_media_remove_caption', {
    'id': id,
    'index': index,
    'revision': revision,
    'approved': approved,
    'incognito': incognito,
  });
  return _one(value, OfflineCaptionList.fromJson);
}

Future<String?> offlinePersonalRevision({
  required String dir,
  required String ticket,
  required bool incognito,
}) async {
  try {
    final value = await httpApiClient.call('offline_personal_revision', {
      'ticket': ticket,
      'incognito': incognito,
    });
    return value as String?;
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'offline_personal_revision'") {
      rethrow;
    }
    throw const RpcFailure('video.unsupported');
  }
}

Future<PersonalCaptions> offlinePersonalLoad({
  required String dir,
  required String ticket,
  required String revision,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('offline_personal_load', {
    'ticket': ticket,
    'revision': revision,
    'incognito': incognito,
  });
  return _one(value, PersonalCaptions.fromJson);
}

Future<String?> offlinePersonalSave({
  required String dir,
  required String ticket,
  String? revision,
  PersonalCaptions? captions,
  required bool approved,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('offline_personal_save', {
    'ticket': ticket,
    'revision': revision,
    'captions': captions?.toJson(),
    'approved': approved,
    'incognito': incognito,
  });
  return value as String?;
}

Future<AttachmentCatalog> videoCaptionTracks({
  required String ticket,
  required String operationId,
}) async => _one(
  await httpApiClient.call('video_caption_tracks', {
    'ticket': ticket,
    'operationId': operationId,
  }),
  AttachmentCatalog.fromJson,
);

Future<AttachmentCatalog> videoDiscoverCaptions({
  required String ticket,
  required String operationId,
  required String providerId,
  required List<String> approvedOrigins,
  required bool consent,
}) async => _one(
  await httpApiClient.call('video_discover_captions', {
    'ticket': ticket,
    'operationId': operationId,
    'providerId': providerId,
    'approvedOrigins': approvedOrigins,
    'consent': consent,
  }),
  AttachmentCatalog.fromJson,
);

Future<List<VideoCue>> videoReadCaption({
  required String ticket,
  required String operationId,
  required String trackId,
  required List<String> approvedOrigins,
  required bool consent,
}) async => _many(
  await httpApiClient.call('video_read_caption', {
    'ticket': ticket,
    'operationId': operationId,
    'trackId': trackId,
    'approvedOrigins': approvedOrigins,
    'consent': consent,
  }),
  VideoCue.fromJson,
);

Future<void> videoCancelCaption({
  required String ticket,
  required String operationId,
}) async {
  await httpApiClient.call('video_cancel_caption', {
    'ticket': ticket,
    'operationId': operationId,
  });
}

Future<VideoPosition?> videoPosition({
  required String db,
  required String dir,
  required String ticket,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('video_position', {
    'ticket': ticket,
    'incognito': incognito,
  });
  return value == null ? null : _one(value, VideoPosition.fromJson);
}

Future<int> videoSavePosition({
  required String db,
  required String dir,
  required String ticket,
  required VideoPosition position,
  required bool ended,
  required bool incognito,
}) async {
  final value = await httpApiClient.call('video_save_position', {
    'ticket': ticket,
    'position': position.toJson(),
    'ended': ended,
    'incognito': incognito,
  });
  return value as int;
}

Future<void> videoClearPositions({
  required String db,
  required bool approved,
}) async {
  await httpApiClient.call('video_clear_positions', {'approved': approved});
}

Future<OfflineMedia?> offlineMediaMatching({
  required String dir,
  required String ticket,
}) async {
  final value = await httpApiClient.call('offline_media_matching', {
    'ticket': ticket,
  });
  return value == null ? null : _one(value, OfflineMedia.fromJson);
}

Future<void> offlineMediaPause({
  required String dir,
  required String id,
}) async {
  await httpApiClient.call('offline_media_pause', {'id': id});
}

Future<void> offlineMediaRemove({
  required String dir,
  required String id,
}) async {
  await httpApiClient.call('offline_media_remove', {'id': id});
}

Future<void> offlineMediaSuspend({required String dir}) async {
  await httpApiClient.call('offline_media_suspend', {});
}

Future<String> offlineMediaPlay({
  required String dir,
  required String id,
}) async {
  final value = await httpApiClient.call('offline_media_play', {'id': id});
  return value as String;
}

Future<DiscoverySchema> wasmDiscoverySchema({
  required String dir,
  required WasmSourceSelection selection,
}) async {
  final value = await httpApiClient.call('wasm_discovery_schema', {
    'selection': selection.toJson(),
  });
  return _one(value, DiscoverySchema.fromJson);
}

Future<DiscoveryPage> wasmDiscoveryQuery({
  required String dir,
  required WasmSourceSelection selection,
  required DiscoveryRequest request,
  required String operationId,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_discovery_query', {
    'selection': selection.toJson(),
    'request': request.toJson(),
    'operationId': operationId,
    'consent': consent,
  });
  return _one(value, DiscoveryPage.fromJson);
}

Future<void> wasmDiscoveryCancel({
  required String dir,
  required WasmSourceSelection selection,
  required String operationId,
}) async {
  await httpApiClient.call('wasm_discovery_cancel', {
    'selection': selection.toJson(),
    'operationId': operationId,
  });
}

Future<RepositoryPolicy> wasmRepositoryPolicy({
  required String dir,
  required String url,
}) async {
  final value = await httpApiClient.call('wasm_repository_policy', {
    'url': url,
  });
  return _one(value, RepositoryPolicy.fromJson);
}

Future<RepositoryPolicy> wasmRepositoryConfigure({
  required String dir,
  required String url,
  required RepositoryPolicy policy,
  required bool approved,
}) async {
  final value = await httpApiClient.call('wasm_repository_configure', {
    'url': url,
    'policy': policy.toJson(),
    'approved': approved,
  });
  return _one(value, RepositoryPolicy.fromJson);
}

Future<RepositoryReview> wasmRepositoryReview({
  required String dir,
  required String url,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_repository_review', {
    'url': url,
    'consent': consent,
  });
  return _one(value, RepositoryReview.fromJson);
}

Future<RepositoryReview> wasmRepositoryReviewCached({
  required String dir,
  required String url,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_repository_review_cached', {
    'url': url,
    'consent': consent,
  });
  return _one(value, RepositoryReview.fromJson);
}

Future<WasmInstalledSource> wasmRepositoryInstallSet({
  required String dir,
  required String url,
  required String release,
  required List<String> members,
  required bool approved,
}) async => _one(
  await httpApiClient.call('wasm_repository_install_set', {
    'url': url,
    'release': release,
    'members': members,
    'approved': approved,
  }),
  WasmInstalledSource.fromJson,
);

Future<WasmInstalledSource> wasmRepositoryInstall({
  required String dir,
  required String url,
  required String release,
  required bool approved,
}) async {
  final value = await httpApiClient.call('wasm_repository_install', {
    'url': url,
    'release': release,
    'approved': approved,
  });
  return _one(value, WasmInstalledSource.fromJson);
}

Future<Uint8List> wasmRepositoryScreenshot({
  required String dir,
  required String url,
  required String release,
  required int index,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_repository_screenshot', {
    'url': url,
    'release': release,
    'index': index,
    'consent': consent,
  });
  return _unb64(value);
}

Future<List<PluginOffer>> pluginCatalogForProfile({
  required String dir,
  required String url,
  required bool consent,
}) async {
  final value = await httpApiClient.call('plugin_catalog_for_profile', {
    'url': url,
    'consent': consent,
  });
  return _many(value, PluginOffer.fromJson);
}

Future<IllustratedProgress?> wasmIllustratedProgress({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  int? bookId,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_progress', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'bookId': bookId,
  });
  return value == null ? null : _one(value, IllustratedProgress.fromJson);
}

Future<int> wasmIllustratedSave({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required IllustratedEdit edit,
}) async {
  final value = await httpApiClient.call('wasm_illustrated_save', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'edit': edit.toJson(),
  });
  return value as int;
}

Future<Uint8List> videoStoryboardFrame({
  required String ticket,
  required int positionMs,
}) async {
  final value = await httpApiClient.call('video_storyboard_frame', {
    'ticket': ticket,
    'positionMs': positionMs,
  });
  return _unb64(value);
}

Future<AttachmentCatalog> wasmAttachmentCatalog({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String operationId,
}) async {
  final value = await httpApiClient.call('wasm_attachment_catalog', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'operationId': operationId,
  });
  return _one(value, AttachmentCatalog.fromJson);
}

Future<Uint8List> wasmAttachmentFetch({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String id,
  required List<String> approvedOrigins,
  required String operationId,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_attachment_fetch', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'id': id,
    'approvedOrigins': approvedOrigins,
    'operationId': operationId,
    'consent': consent,
  });
  return _unb64(value);
}

Future<String> wasmAttachmentPrepareImport({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String id,
  required List<String> approvedOrigins,
  required String operationId,
  required bool consent,
}) async => (await httpApiClient.call('wasm_attachment_prepare_import', {
  'selection': selection.toJson(),
  'bookUrl': bookUrl,
  'id': id,
  'approvedOrigins': approvedOrigins,
  'operationId': operationId,
  'consent': consent,
})) as String;

Future<int> wasmAttachmentFinishImport({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String id,
  required List<String> approvedOrigins,
  required String operationId,
  required String receipt,
  required bool consent,
}) async => (await httpApiClient.call('wasm_attachment_finish_import', {
  'selection': selection.toJson(),
  'bookUrl': bookUrl,
  'id': id,
  'approvedOrigins': approvedOrigins,
  'operationId': operationId,
  'receipt': receipt,
  'consent': consent,
})) as int;

Future<void> wasmAttachmentCancel({
  required String dir,
  required WasmSourceSelection selection,
  required String operationId,
}) async {
  await httpApiClient.call('wasm_attachment_cancel', {
    'selection': selection.toJson(),
    'operationId': operationId,
  });
}

Future<VideoCatalog?> wasmVideoCatalog({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
}) async {
  try {
    final value = await httpApiClient.call('wasm_video_catalog', {
      'selection': selection.toJson(),
      'bookUrl': bookUrl,
    });
    return value == null
        ? null
        : _one<VideoCatalog>(value, VideoCatalog.fromJson);
  } on RpcFailure catch (error) {
    if (error.message == "unknown RPC method 'wasm_video_catalog'") return null;
    rethrow;
  }
}

Future<List<VideoEpisode>> wasmVideoResolveCatalog({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String token,
  required String operationId,
  required bool consent,
}) async => _many(
  await httpApiClient.call('wasm_video_resolve_catalog', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'token': token,
    'operationId': operationId,
    'consent': consent,
  }),
  VideoEpisode.fromJson,
);

Future<VideoResolutionReview?> wasmVideoResolutionPlan({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String choiceId,
}) async {
  final value = await httpApiClient.call('wasm_video_resolution_plan', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'choiceId': choiceId,
  });
  return value == null ? null : _one(value, VideoResolutionReview.fromJson);
}

Future<VideoQualityPage> wasmVideoResolve({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String choiceId,
  required int page,
  required String token,
  required String operationId,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_video_resolve', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'choiceId': choiceId,
    'page': page,
    'token': token,
    'operationId': operationId,
    'consent': consent,
  });
  return _one(value, VideoQualityPage.fromJson);
}

Future<void> wasmVideoResolveCancel({
  required String dir,
  required WasmSourceSelection selection,
  required String operationId,
}) async {
  await httpApiClient.call('wasm_video_resolve_cancel', {
    'selection': selection.toJson(),
    'operationId': operationId,
  });
}

Future<SourceAccountPrompt> wasmSourceBeginSignIn({
  required String dir,
  required WasmSourceSelection selection,
  required String origin,
  required String review,
  required bool allowRenewal,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_source_begin_sign_in', {
    'selection': selection.toJson(),
    'origin': origin,
    'review': review,
    'allowRenewal': allowRenewal,
    'consent': consent,
  });
  return _one(value, SourceAccountPrompt.fromJson);
}

Future<SourceAccountResult> wasmSourceFinishSignIn({
  required String dir,
  required WasmSourceSelection selection,
  required String origin,
  required String review,
  required String attempt,
  required bool consent,
}) async {
  final value = await httpApiClient.call('wasm_source_finish_sign_in', {
    'selection': selection.toJson(),
    'origin': origin,
    'review': review,
    'attempt': attempt,
    'consent': consent,
  });
  return _one(value, SourceAccountResult.fromJson);
}

Future<void> wasmSourceCancelSignIn({
  required String dir,
  required WasmSourceSelection selection,
  required String attempt,
}) async {
  await httpApiClient.call('wasm_source_cancel_sign_in', {
    'selection': selection.toJson(),
    'attempt': attempt,
  });
}

Future<void> wasmSourceRenewSignIn({
  required String dir,
  required WasmSourceSelection selection,
  required String origin,
  required String review,
  required bool consent,
}) async {
  await httpApiClient.call('wasm_source_renew_sign_in', {
    'selection': selection.toJson(),
    'origin': origin,
    'review': review,
    'consent': consent,
  });
}

Future<void> wasmSourceForgetSignIn({
  required String dir,
  required WasmSourceSelection selection,
  required String origin,
  required String review,
  required bool consent,
}) async {
  await httpApiClient.call('wasm_source_forget_sign_in', {
    'selection': selection.toJson(),
    'origin': origin,
    'review': review,
    'consent': consent,
  });
}

Future<void> wasmPauseAccess({required String dir}) async {
  await httpApiClient.call('wasm_pause_access', {});
}

Future<ProviderOnlinePlan> providerOnlinePreview({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required ProviderRecoveryDraft draft,
  required String operationId,
  required bool consent,
}) async {
  final value = await httpApiClient.call('provider_online_preview', {
    'selection': selection.toJson(),
    'draft': draft.toJson(),
    'operationId': operationId,
    'consent': consent,
  });
  return _one(value, ProviderOnlinePlan.fromJson);
}

Future<BookSummary> providerOnlineApply({
  required String db,
  required String dir,
  required WasmSourceSelection selection,
  required ProviderRecoveryDraft draft,
  required String operationId,
  required ProviderOnlineApproval approval,
}) async {
  final value = await httpApiClient.call('provider_online_apply', {
    'selection': selection.toJson(),
    'draft': draft.toJson(),
    'operationId': operationId,
    'approval': approval.toJson(),
  });
  return _one(value, BookSummary.fromJson);
}

Future<void> providerOnlineCancel({
  required String dir,
  required WasmSourceSelection selection,
  required String operationId,
}) async {
  await httpApiClient.call('provider_online_cancel', {
    'selection': selection.toJson(),
    'operationId': operationId,
  });
}

Future<WasmSourceInspect> wasmInspectBytes({
  required List<int> wasmBytes,
}) async => _one(
  await httpApiClient.call('wasm_inspect_bytes', {
    'wasmBytes': _b64(wasmBytes),
  }),
  WasmSourceInspect.fromJson,
);

Future<WasmInstalledSource> wasmInstallFromUrlForSource({
  required String dir,
  required WasmRepoEntry entry,
  String? repositoryUrl,
}) async => _one(
  await httpApiClient.call('wasm_install_from_url_for_source', {
    'entry': entry.toJson(),
    'repositoryUrl': repositoryUrl,
  }),
  WasmInstalledSource.fromJson,
);

Future<WasmInstalledSource> wasmInstallFromBytes({
  required String dir,
  required List<int> wasmBytes,
  required List<String> approvedOrigins,
  required List<String> coverOrigins,
}) async => _one(
  await httpApiClient.call('wasm_install_from_bytes', {
    'wasmBytes': _b64(wasmBytes),
    'approvedOrigins': approvedOrigins,
    'coverOrigins': coverOrigins,
  }),
  WasmInstalledSource.fromJson,
);

Future<void> wasmSetSourceEnabled({
  required String dir,
  required String sourceId,
  required bool enabled,
}) async {
  await httpApiClient.call('wasm_set_source_enabled', {
    'sourceId': sourceId,
    'enabled': enabled,
  });
}

Future<void> wasmUninstallSource({
  required String dir,
  required String sourceId,
}) async {
  await httpApiClient.call('wasm_uninstall_source', {'sourceId': sourceId});
}

Future<List<WasmListing>> wasmSourceListings({
  required String dir,
  required String sourceId,
}) async => _many(
  await httpApiClient.call('wasm_source_listings', {'sourceId': sourceId}),
  WasmListing.fromJson,
);

Future<List<VideoEpisode>> wasmSourceVideos({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
}) async => _many(
  await httpApiClient.call('wasm_source_videos', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
  }),
  VideoEpisode.fromJson,
);

Future<VideoQuality> wasmSourceVideoPreview({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String choiceId,
}) async => _one(
  await httpApiClient.call('wasm_source_video_preview', {
    'selection': selection.toJson(),
    'bookUrl': bookUrl,
    'choiceId': choiceId,
  }),
  VideoQuality.fromJson,
);

Future<VideoTimeline> videoTimeline({required String ticket}) async => _one(
  await httpApiClient.call('video_timeline', {'ticket': ticket}),
  VideoTimeline.fromJson,
);

Future<String> wasmSourcePlayVideo({
  required String dir,
  required WasmSourceSelection selection,
  required String bookUrl,
  required String choiceId,
  required String approvedHost,
  required bool consent,
}) async => await httpApiClient.call('wasm_source_play_video', {
  'selection': selection.toJson(),
  'bookUrl': bookUrl,
  'choiceId': choiceId,
  'approvedHost': approvedHost,
  'consent': consent,
}) as String;

Future<List<VideoCue>> videoLocalSubtitles({required List<int> bytes}) async =>
    _many(
      await httpApiClient.call('video_local_subtitles', {'bytes': _b64(bytes)}),
      VideoCue.fromJson,
    );

Future<List<VideoCue>> videoSourceSubtitles({
  required String ticket,
  required int index,
}) async => _many(
  await httpApiClient.call('video_source_subtitles', {
    'ticket': ticket,
    'index': index,
  }),
  VideoCue.fromJson,
);

Future<String?> videoRedirectOrigin({
  required String dir,
  required String ticket,
}) async =>
    await httpApiClient.call('video_redirect_origin', {'ticket': ticket})
        as String?;

Future<void> videoRedirectDecision({
  required String dir,
  required String ticket,
  required String origin,
  required bool approved,
}) async {
  await httpApiClient.call('video_redirect_decision', {
    'ticket': ticket,
    'origin': origin,
    'approved': approved,
  });
}

Future<void> closeVideo({required String ticket}) async {
  await httpApiClient.call('close_video', {'ticket': ticket});
}

Future<List<WasmFilterField>> wasmSourceFilterFields({
  required String dir,
  required WasmSourceSelection selection,
}) async => _many(
  await httpApiClient.call('wasm_source_filter_fields', {
    'selection': selection.toJson(),
  }),
  WasmFilterField.fromJson,
);

Future<List<WasmSourceFilter>> wasmSourceFilters({
  required String dir,
  required WasmSourceSelection selection,
}) async => _many(
  await httpApiClient.call('wasm_source_filters', {
    'selection': selection.toJson(),
  }),
  WasmSourceFilter.fromJson,
);

Future<WasmBookPage> wasmSourceFilteredBooks({
  required String dir,
  required WasmSourceSelection selection,
  String? listingId,
  String? query,
  required int page,
  required List<WasmFilterValue> filters,
}) async => _one(
  await httpApiClient.call('wasm_source_filtered_books', {
    'selection': selection.toJson(),
    'listingId': listingId,
    'query': query,
    'page': page,
    'filters': [for (final filter in filters) filter.toJson()],
  }),
  WasmBookPage.fromJson,
);

Future<WasmBookPage> wasmSourceBookList({
  required String dir,
  required String sourceId,
  required String listingId,
  required int page,
}) async => _one(
  await httpApiClient.call('wasm_source_book_list', {
    'sourceId': sourceId,
    'listingId': listingId,
    'page': page,
  }),
  WasmBookPage.fromJson,
);

Future<WasmBookPage> wasmSourceSearch({
  required String dir,
  required String sourceId,
  required String query,
  required int page,
}) async => _one(
  await httpApiClient.call('wasm_source_search', {
    'sourceId': sourceId,
    'query': query,
    'page': page,
  }),
  WasmBookPage.fromJson,
);

Future<WasmSourceCatalog> wasmSourceCatalog({
  required String dir,
  required String sourceId,
  required String expectedSha256,
  required String bookKey,
}) async => _one(
  await httpApiClient.call('wasm_source_catalog', {
    'sourceId': sourceId,
    'expectedSha256': expectedSha256,
    'bookKey': bookKey,
  }),
  WasmSourceCatalog.fromJson,
);

Future<WasmBookDetails> wasmSourceBookDetails({
  required String dir,
  required String sourceId,
  required String bookKey,
}) async => _one(
  await httpApiClient.call('wasm_source_book_details', {
    'sourceId': sourceId,
    'bookKey': bookKey,
  }),
  WasmBookDetails.fromJson,
);

Future<WasmChapterPage> wasmSourceChapters({
  required String dir,
  required String sourceId,
  required String bookKey,
  int? page,
}) async => _one(
  await httpApiClient.call('wasm_source_chapters', {
    'sourceId': sourceId,
    'bookKey': bookKey,
    'page': page,
  }),
  WasmChapterPage.fromJson,
);

Future<List<WasmChapterPageContent>> wasmSourceChapterContent({
  required String dir,
  required String sourceId,
  required String chapterKey,
}) async => _many(
  await httpApiClient.call('wasm_source_chapter_content', {
    'sourceId': sourceId,
    'chapterKey': chapterKey,
  }),
  WasmChapterPageContent.fromJson,
);

Future<Uint8List> wasmSourceFetchCover({
  required String dir,
  required String sourceId,
  required String url,
}) async => _unb64(
  await httpApiClient.call('wasm_source_fetch_cover', {
    'sourceId': sourceId,
    'url': url,
  }),
);

Future<List<WasmSettingEntry>> wasmSourceGetSettings({
  required String dir,
  required String sourceId,
}) async => _many(
  await httpApiClient.call('wasm_source_get_settings', {'sourceId': sourceId}),
  WasmSettingEntry.fromJson,
);

Future<void> wasmSourceSetSetting({
  required String dir,
  required String sourceId,
  required String key,
  required String value,
}) async {
  await httpApiClient.call('wasm_source_set_setting', {
    'sourceId': sourceId,
    'key': key,
    'value': value,
  });
}

Future<void> wasmSourceClearSession({
  required String dir,
  required String sourceId,
  required String expectedSha256,
}) async {
  await httpApiClient.call('wasm_source_clear_session', {
    'sourceId': sourceId,
    'expectedSha256': expectedSha256,
  });
}

Future<void> wasmSourceMergeCookies({
  required String dir,
  required String sourceId,
  required List<WasmCookie> cookies,
}) async {
  await httpApiClient.call('wasm_source_merge_cookies', {
    'sourceId': sourceId,
    'cookies': [for (final cookie in cookies) cookie.toJson()],
  });
}

/// User agent used by the Rust HTTP client for source requests. Native WebView
/// challenge screens should use the same value so clearance cookies stay valid.
Future<String> wasmSourceUserAgent() async =>
    await httpApiClient.call('wasm_source_user_agent') as String;

Future<WasmUserAgentConfig> wasmSourceUserAgentConfig({
  required String dir,
  String? sourceId,
}) async => WasmUserAgentConfig.fromJson(
  await httpApiClient.call('wasm_source_user_agent_config', {
    'sourceId': ?sourceId,
  }) as Map<String, Object?>,
);

Future<WasmUserAgentConfig> wasmSourceSetUserAgent({
  required String dir,
  String? sourceId,
  String? userAgent,
}) async => WasmUserAgentConfig.fromJson(
  await httpApiClient.call('wasm_source_set_user_agent', {
    'sourceId': ?sourceId,
    'userAgent': ?userAgent,
  }) as Map<String, Object?>,
);

Future<WasmCachedBook?> wasmSourceCachedBook({
  required String dir,
  required String sourceId,
  required String expectedSha256,
  required String bookUrl,
}) async {
  final raw = await httpApiClient.call('wasm_source_cached_book', {
    'sourceId': sourceId,
    'expectedSha256': expectedSha256,
    'bookUrl': bookUrl,
  });
  return raw == null
      ? null
      : WasmCachedBook.fromJson(raw as Map<String, Object?>);
}

Future<void> wasmSourceStoreCachedBook({
  required String dir,
  required String sourceId,
  required String expectedSha256,
  required WasmCachedBook book,
}) async {
  await httpApiClient.call('wasm_source_store_cached_book', {
    'sourceId': sourceId,
    'expectedSha256': expectedSha256,
    'book': book.toJson(),
  });
}

Future<void> wasmSourceInvalidateCachedBook({
  required String dir,
  required String sourceId,
  required String bookUrl,
}) async {
  await httpApiClient.call('wasm_source_invalidate_cached_book', {
    'sourceId': sourceId,
    'bookUrl': bookUrl,
  });
}

Future<WasmBookCacheStats> wasmSourceBookCacheStats({
  required String dir,
  required bool clear,
}) async => WasmBookCacheStats.fromJson(
  await httpApiClient.call('wasm_source_book_cache_stats', {'clear': clear})
      as Map<String, Object?>,
);

Future<WasmCoverCacheStats> wasmSourceCoverCacheStats({
  required String dir,
  required bool clear,
}) async => WasmCoverCacheStats.fromJson(
  await httpApiClient.call('wasm_source_cover_cache_stats', {'clear': clear})
      as Map<String, Object?>,
);

Future<String> wasmSourceBeginWebview({
  required String dir,
  required String sourceId,
  required String url,
}) async => await httpApiClient.call('wasm_source_begin_webview', {
  'sourceId': sourceId,
  'url': url,
}) as String;

Future<void> wasmSourceCacheWebviewChecked({
  required String dir,
  required String sourceId,
  required String url,
  required String finalUrl,
  required String body,
  required List<WasmCookie> cookies,
  required String receipt,
}) async {
  await httpApiClient.call('wasm_source_cache_webview_checked', {
    'sourceId': sourceId,
    'url': url,
    'finalUrl': finalUrl,
    'body': body,
    'cookies': [for (final cookie in cookies) cookie.toJson()],
    'receipt': receipt,
  });
}

/// Legacy method kept for wire compatibility. Current servers reject an
/// unbound handoff. Never retry a checked failure via this method.
Future<void> wasmSourceCacheWebview({
  required String dir,
  required String sourceId,
  required String url,
  required String finalUrl,
  required String body,
  required List<WasmCookie> cookies,
}) async {
  await httpApiClient.call('wasm_source_cache_webview', {
    'sourceId': sourceId,
    'url': url,
    'finalUrl': finalUrl,
    'body': body,
    'cookies': [for (final cookie in cookies) cookie.toJson()],
  });
}

Future<String?> vaultRead({
  required String namespace,
  required String key,
}) async =>
    await httpApiClient.call('vault_read', {'namespace': namespace, 'key': key})
        as String?;

Future<void> vaultReplace({
  required String namespace,
  required String key,
  required String? value,
}) async {
  await httpApiClient.call('vault_replace', {
    'namespace': namespace,
    'key': key,
    'value': value,
  });
}

Future<({String id, String label})> storageBackupDir() async {
  final raw =
      await httpApiClient.call('storage_backup_dir') as Map<String, dynamic>;
  return (id: raw['id'] as String, label: raw['label'] as String);
}

Future<String> storageWriteBackup({
  required String name,
  required List<int> data,
}) async => await httpApiClient.call('storage_write_backup', {
  'name': name,
  'data': _b64(data),
}) as String;

Future<Map<String, Object>> prefsGetAll() async {
  final raw = await httpApiClient.call('prefs_get_all') as Map<String, dynamic>;
  final result = <String, Object>{};
  for (final entry in raw.entries) {
    final record = entry.value as Map<String, dynamic>;
    final type = record['type'] as String;
    final val = record['value'];
    switch (type) {
      case 'Bool':
        if (val is bool) result[entry.key] = val;
      case 'Int':
        if (val is num) result[entry.key] = val.toInt();
      case 'Double':
        if (val is num) result[entry.key] = val.toDouble();
      case 'String':
        if (val is String) result[entry.key] = val;
      case 'StringList':
        if (val is List) {
          result[entry.key] = [for (final item in val) item.toString()];
        }
    }
  }
  return result;
}

Future<void> prefsSet({
  required String key,
  required String valueType,
  required Object value,
}) async {
  await httpApiClient.call('prefs_set', {
    'key': key,
    'valueType': valueType,
    'value': value,
  });
}

Future<void> prefsRemove({required String key}) async {
  await httpApiClient.call('prefs_remove', {'key': key});
}

Future<void> prefsClear({
  required String prefix,
  Set<String>? allowList,
}) async {
  await httpApiClient.call('prefs_clear', {
    'prefix': prefix,
    'allowList': allowList?.toList(),
  });
}

Future<void> translationSave({
  required String db,
  required TranslationRecord entry,
  String? original,
}) async {
  await httpApiClient.call('translation_save', {
    'entry': entry.toJson(),
    'original': original,
  });
}

Future<TranslationRecord?> translationGet({
  required String db,
  required int bookId,
  required int chapterIndex,
  required bool matching,
}) async {
  final result = await httpApiClient.call('translation_get', {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
    'matching': matching,
  });
  return result == null ? null : _one(result, TranslationRecord.fromJson);
}

Future<List<TranslationSummary>> translationSearchPage({
  required String db,
  int? bookId,
  required String query,
  int? chapterNumber,
  required int offset,
  required int limit,
  required bool inspectStored,
}) async {
  try {
    final rows = await httpApiClient.call('translation_search_page', {
      'bookId': bookId,
      'query': query,
      'chapterNumber': chapterNumber,
      'offset': offset,
      'limit': limit,
      'inspectStored': inspectStored,
    });
    return _many(rows, TranslationSummary.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'translation_search_page'") {
      rethrow;
    }
    throw const RpcFailure('translation.upgrade');
  }
}

Future<List<TranslationSummary>> translationPage({
  required String db,
  int? bookId,
  required int offset,
  required int limit,
  required bool inspectStored,
}) async => _many(
  await httpApiClient.call('translation_page', {
    'bookId': bookId,
    'offset': offset,
    'limit': limit,
    'inspectStored': inspectStored,
  }),
  TranslationSummary.fromJson,
);

Future<List<TranslationSummary>> translationList({
  required String db,
  int? bookId,
}) async => _many(
  await httpApiClient.call('translation_list', {'bookId': bookId}),
  TranslationSummary.fromJson,
);

Future<String> translationReviewDelete({
  required String db,
  required TranslationSummary expected,
}) async {
  try {
    return await httpApiClient.call('translation_review_delete', {
      'expected': expected.toJson(),
    }) as String;
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'translation_review_delete'") {
      rethrow;
    }
    throw const RpcFailure('translation.upgrade');
  }
}

Future<void> translationDeleteReviewed({
  required String db,
  required TranslationSummary expected,
  required String previewId,
}) async {
  try {
    await httpApiClient.call('translation_delete_reviewed', {
      'expected': expected.toJson(),
      'previewId': previewId,
    });
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'translation_delete_reviewed'") {
      rethrow;
    }
    throw const RpcFailure('translation.upgrade');
  }
}

Future<void> translationDelete({
  required String db,
  required int bookId,
  int? chapterIndex,
}) async {
  await httpApiClient.call('translation_delete', {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
  });
}

Future<ReviewRecord?> reviewGet({
  required String db,
  required int bookId,
  int? chapterIndex,
}) async {
  final value = await httpApiClient.call('review_get', {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
  });
  return value == null ? null : _one(value, ReviewRecord.fromJson);
}

Future<void> reviewChange({
  required String db,
  ReviewRecord? expected,
  ReviewRecord? replacement,
}) async {
  try {
    await httpApiClient.call('review_change', {
      'expected': expected?.toJson(),
      'replacement': replacement?.toJson(),
    });
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'review_change'") rethrow;
    throw const RpcFailure('review.upgrade');
  }
}

Future<void> reviewSave({
  required String db,
  required ReviewRecord entry,
}) async {
  await httpApiClient.call('review_save', {'entry': entry.toJson()});
}

Future<void> reviewDelete({
  required String db,
  required int bookId,
  int? chapterIndex,
}) async {
  await httpApiClient.call('review_delete', {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
  });
}

Future<List<ReviewRecord>> chapterReviews({
  required String db,
  required int bookId,
}) async => _many(
  await httpApiClient.call('chapter_reviews', {'bookId': bookId}),
  ReviewRecord.fromJson,
);

Future<int> chapterReviewCount({
  required String db,
  required int bookId,
}) async =>
    (await httpApiClient.call('chapter_review_count', {'bookId': bookId}))
        as int;

Future<int> quoteCount({required String db}) async =>
    (await httpApiClient.call('quote_count')) as int;

Future<List<QuoteRecord>> quoteList({
  required String db,
  String? query,
}) async => _many(
  await httpApiClient.call('quote_list', {'query': query}),
  QuoteRecord.fromJson,
);

Future<List<QuoteSummary>> quotePage({
  required String db,
  String? query,
  required bool includeText,
  required int offset,
  required int limit,
}) async => _many(
  await httpApiClient.call('quote_page', {
    'query': query,
    'includeText': includeText,
    'offset': offset,
    'limit': limit,
  }),
  QuoteSummary.fromJson,
);

Future<QuoteRecord> quoteSave({
  required String db,
  required QuoteRecord entry,
}) async => _one(
  await httpApiClient.call('quote_save', {'entry': entry.toJson()}),
  QuoteRecord.fromJson,
);

Future<void> quoteDelete({
  required String db,
  required String id,
  required int updatedAtMs,
}) async {
  await httpApiClient.call('quote_delete', {
    'id': id,
    'updatedAtMs': updatedAtMs,
  });
}

Future<QuoteExports> quoteExports({
  required String db,
  required String id,
  required int updatedAtMs,
  required int background,
  required int foreground,
  required int accent,
}) async => _one(
  await httpApiClient.call('quote_exports', {
    'id': id,
    'updatedAtMs': updatedAtMs,
    'background': background,
    'foreground': foreground,
    'accent': accent,
  }),
  QuoteExports.fromJson,
);

Future<CategoryOrder> categoryOrder({required String db}) async =>
    _one(await httpApiClient.call('category_order'), CategoryOrder.fromJson);

Future<CategoryOrder> categoryReorder({
  required String db,
  required CategoryOrder expected,
  required List<int> ids,
  required bool showEmpty,
}) async => _one(
  await httpApiClient.call('category_reorder', {
    'expected': expected.toJson(),
    'ids': ids,
    'showEmpty': showEmpty,
  }),
  CategoryOrder.fromJson,
);

Future<CategoryResetReview> categoryResetReview({required String db}) async =>
    _one(
      await httpApiClient.call('category_reset_review'),
      CategoryResetReview.fromJson,
    );

Future<void> categoryResetApply({
  required String db,
  required String previewId,
  required bool undo,
}) async {
  await httpApiClient.call('category_reset_apply', {
    'previewId': previewId,
    'undo': undo,
  });
}

Future<DefaultCategory> categoryDefault({required String db}) async => _one(
  await httpApiClient.call('category_default'),
  DefaultCategory.fromJson,
);

Future<DefaultCategory> categoryChooseDefault({
  required String db,
  required int expected,
  required int choice,
}) async => _one(
  await httpApiClient.call('category_choose_default', {
    'expected': expected,
    'choice': choice,
  }),
  DefaultCategory.fromJson,
);

Future<Uint32List?> categoryPendingBatch({
  required String db,
  required List<int> books,
}) async {
  try {
    final values = await httpApiClient.call('category_pending_batch', {
      'books': books,
    }) as List;
    return Uint32List.fromList(values.cast<int>());
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'category_pending_batch'") rethrow;
    // Keep filing on older servers using their original per-book operations.
    return null;
  }
}

Future<void> categoryFinishBatch({
  required String db,
  required List<int> books,
  int? categoryId,
  String? expectedName,
}) async {
  await httpApiClient.call('category_finish_batch', {
    'books': books,
    'categoryId': ?categoryId,
    'expectedName': ?expectedName,
  });
}

Future<bool> categoryPending({required String db, required int bookId}) async =>
    await httpApiClient.call('category_pending', {'bookId': bookId}) as bool;

Future<void> categoryFinish({
  required String db,
  required int bookId,
  int? categoryId,
}) async {
  await httpApiClient.call('category_finish', {
    'bookId': bookId,
    'categoryId': categoryId,
  });
}

Future<CategoryOverview> categoryOverview({
  required String db,
  int? bookId,
}) async => _one(
  await httpApiClient.call('category_overview', {'bookId': bookId}),
  CategoryOverview.fromJson,
);

Future<List<CategoryEntry>> categoryPage({
  required String db,
  int? bookId,
  required int offset,
  required int limit,
}) async => _many(
  await httpApiClient.call('category_page', {
    'bookId': bookId,
    'offset': offset,
    'limit': limit,
  }),
  CategoryEntry.fromJson,
);

Future<List<CategoryRuleRecord>> categoryRulePage({
  required String db,
  required int offset,
  required int limit,
}) async => _many(
  await httpApiClient.call('category_rule_page', {
    'offset': offset,
    'limit': limit,
  }),
  CategoryRuleRecord.fromJson,
);

Future<RuleApplication> previewCategoryRules({required String db}) async =>
    _one(
      await httpApiClient.call('preview_category_rules'),
      RuleApplication.fromJson,
    );

Future<CategoryRuleRecord> categoryRuleSave({
  required String db,
  required CategoryRuleRecord entry,
}) async => _one(
  await httpApiClient.call('category_rule_save', {'entry': entry.toJson()}),
  CategoryRuleRecord.fromJson,
);

Future<void> categoryRuleDelete({
  required String db,
  required String id,
  required int updatedAtMs,
}) async {
  await httpApiClient.call('category_rule_delete', {
    'id': id,
    'updatedAtMs': updatedAtMs,
  });
}

Future<CategoryApplicationReview?> reviewCategoryRules({
  required String db,
}) async {
  try {
    return _one<CategoryApplicationReview>(
      await httpApiClient.call('review_category_rules'),
      CategoryApplicationReview.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'review_category_rules'") rethrow;
    return null;
  }
}

Future<RuleApplication> applyCategoryRulesReviewed({
  required String db,
  required String previewId,
}) async => _one(
  await httpApiClient.call('apply_category_rules_reviewed', {
    'previewId': previewId,
  }),
  RuleApplication.fromJson,
);

Future<RuleApplication> applyCategoryRules({required String db}) async => _one(
  await httpApiClient.call('apply_category_rules'),
  RuleApplication.fromJson,
);

Future<CloudSyncState> _cloudState(
  String method,
  Map<String, dynamic> params,
) async =>
    _one(await httpApiClient.call(method, params), CloudSyncState.fromJson);

Future<CloudSyncState> cloudStatus({required String db}) =>
    _cloudState('cloud_status', const {});

Future<CloudSyncState> cloudLoad({
  required String db,
  required String platform,
}) => _cloudState('cloud_load', {'platform': platform});

Future<int> cloudRevision({required String db}) async =>
    await httpApiClient.call('cloud_revision') as int;

Future<CloudSyncState> cloudEnqueueSnapshot({
  required String db,
  required int revision,
}) => _cloudState('cloud_enqueue_snapshot', {'revision': revision});

Future<CloudSyncState> cloudSetStrategy({
  required String db,
  required CloudStrategy strategy,
  required int revision,
}) => _cloudState('cloud_set_strategy', {
  'strategy': strategy.name,
  'revision': revision,
});

Future<CloudSyncState> cloudResolve({
  required String db,
  required String id,
  required CloudChoice choice,
  required int revision,
}) => _cloudState('cloud_resolve', {
  'id': id,
  'choice': choice.name,
  'revision': revision,
});

Future<CloudSyncState> cloudRegisterDevice({
  required String db,
  required String name,
  required String platform,
  required int revision,
}) => _cloudState('cloud_register_device', {
  'name': name,
  'platform': platform,
  'revision': revision,
});

Future<CloudSyncState> cloudRenameDevice({
  required String db,
  required String id,
  required String name,
  required int revision,
}) => _cloudState('cloud_rename_device', {
  'id': id,
  'name': name,
  'revision': revision,
});

Future<CloudSyncState> cloudRevokeDevice({
  required String db,
  required String id,
  required int revision,
}) => _cloudState('cloud_revoke_device', {'id': id, 'revision': revision});

Future<CloudSyncState> cloudSyncQueue({
  required String db,
  required String url,
  required String anonKey,
  required int revision,
}) => _cloudState('cloud_sync_queue', {
  'url': url,
  'anonKey': anonKey,
  'revision': revision,
});

Future<CloudSyncState> cloudSyncLibrary({
  required String db,
  required String url,
  required String anonKey,
  required bool includeManifest,
  required int revision,
}) => _cloudState('cloud_sync_library', {
  'url': url,
  'anonKey': anonKey,
  'includeManifest': includeManifest,
  'revision': revision,
});

Future<CloudSyncState> cloudReset({
  required String db,
  required int revision,
}) => _cloudState('cloud_reset', {'revision': revision});

Future<CloudSyncState> driveConfigure({
  required String db,
  required String clientId,
  required String accountLabel,
  required int revision,
}) => _cloudState('drive_configure', {
  'clientId': clientId,
  'accountLabel': accountLabel,
  'revision': revision,
});

Future<DriveAuthorization> driveBegin({
  required String db,
  required int revision,
  required String reply,
}) async => _one(
  await httpApiClient.call('drive_begin', {
    'revision': revision,
    'reply': reply,
  }),
  DriveAuthorization.fromJson,
);

Future<CloudSyncState> driveCancelAuthorization({
  required String db,
  required int revision,
}) => _cloudState('drive_cancel_authorization', {'revision': revision});

Future<CloudSyncState> driveExchange({
  required String db,
  required String callback,
  String? clientSecret,
  required int revision,
}) => _cloudState('drive_exchange', {
  'callback': callback,
  'clientSecret': clientSecret,
  'revision': revision,
});

Future<CloudSyncState> driveSaveToken({
  required String db,
  required String accessToken,
  String? refreshToken,
  required int revision,
}) => _cloudState('drive_save_token', {
  'accessToken': accessToken,
  'refreshToken': refreshToken,
  'revision': revision,
});

Future<CloudSyncState> driveRefresh({
  required String db,
  String? clientSecret,
  required int revision,
}) => _cloudState('drive_refresh', {
  'clientSecret': clientSecret,
  'revision': revision,
});

Future<CloudSyncState> driveDisconnect({
  required String db,
  required int revision,
}) => _cloudState('drive_disconnect', {'revision': revision});

Future<List<DriveFile>> driveList({required String db}) async =>
    _many(await httpApiClient.call('drive_list'), DriveFile.fromJson);

Future<List<DriveBackupChoice>?> driveBackupChoices({
  required String db,
}) async {
  try {
    return _many(
      await httpApiClient.call('drive_backup_choices'),
      DriveBackupChoice.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'drive_backup_choices'") rethrow;
    return null;
  }
}

Future<DrivePreview> drivePreviewChoice({
  required String db,
  required String fileId,
  required String transfer,
  required String revision,
}) async => _one(
  await httpApiClient.call('drive_preview_choice', {
    'fileId': fileId,
    'transfer': transfer,
    'revision': revision,
  }),
  DrivePreview.fromJson,
);

Future<void> driveDeleteChoice({
  required String db,
  required String fileId,
  required String revision,
}) async {
  await httpApiClient.call('drive_delete_choice', {
    'fileId': fileId,
    'revision': revision,
  });
}

Future<DriveFile> driveUploadChecked({
  required String db,
  required String transfer,
  required int revision,
}) async {
  try {
    return await _one(
      await httpApiClient.call('drive_upload_checked', {
        'transfer': transfer,
        'revision': revision,
      }),
      DriveFile.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'drive_upload_checked'") rethrow;
    // Never replay an approved upload on a route that ignores the account.
    throw const RpcFailure('drive.upgrade');
  }
}

Future<DriveFile> driveUpload({
  required String db,
  required String transfer,
}) async => _one(
  await httpApiClient.call('drive_upload', {'transfer': transfer}),
  DriveFile.fromJson,
);

Future<DrivePreview> drivePreview({
  required String db,
  required String fileId,
  required String transfer,
}) async => _one(
  await httpApiClient.call('drive_preview', {
    'fileId': fileId,
    'transfer': transfer,
  }),
  DrivePreview.fromJson,
);

Future<RestoreReport> driveApply({
  required String db,
  required String token,
}) async => _one(
  await httpApiClient.call('drive_apply', {'token': token}),
  RestoreReport.fromJson,
);

Future<void> driveDiscard({required String db, required String token}) async {
  await httpApiClient.call('drive_discard', {'token': token});
}

Future<void> driveDelete({required String db, required String fileId}) async {
  await httpApiClient.call('drive_delete', {'fileId': fileId});
}

Future<void> driveCancel({required String db, required String transfer}) async {
  await httpApiClient.call('drive_cancel', {'transfer': transfer});
}

Future<DriveProgress?> driveProgress({
  required String db,
  required String transfer,
}) async {
  final result = await httpApiClient.call('drive_progress', {
    'transfer': transfer,
  });
  return result == null ? null : _one(result, DriveProgress.fromJson);
}

Future<String> wasmCompareStart({
  required String dir,
  required String query,
  required List<ComparisonSource> sources,
  String? currentSourceId,
}) async => await httpApiClient.call('wasm_compare_start', {
  'query': query,
  'sources': [for (final source in sources) source.toJson()],
  'currentSourceId': currentSourceId,
}) as String;

Future<SourceComparison> wasmComparePoll({
  required String dir,
  required String token,
  String? challengeId,
  bool? verified,
}) async => _one(
  await httpApiClient.call('wasm_compare_poll', {
    'token': token,
    'challengeId': challengeId,
    'verified': verified,
  }),
  SourceComparison.fromJson,
);

Future<void> wasmCompareCancel({
  required String dir,
  required String token,
}) async {
  await httpApiClient.call('wasm_compare_cancel', {'token': token});
}

// A one-shot credential belongs to the in-process engine. Reject it before
// constructing an RPC payload, including on retries and background requests.
void _requireKeylessTranslation(String? key) {
  if (key != null && key.isNotEmpty) {
    throw const RpcFailure('translation.rejected');
  }
}

Future<List<TranslationModel>> translationModels({
  required String db,
  required String provider,
  required String endpoint,
  required String apiKey,
}) async {
  _requireKeylessTranslation(apiKey);
  return _many(
    await httpApiClient.call('translation_models', {
      'provider': provider,
      'endpoint': endpoint,
      'apiKey': '',
    }),
    TranslationModel.fromJson,
  );
}

Future<TranslationConnectionStatus> translationTestConnection({
  required String db,
  required String provider,
  required String endpoint,
  required String apiKey,
}) async {
  _requireKeylessTranslation(apiKey);
  return _one(
    await httpApiClient.call('translation_test_connection', {
      'provider': provider,
      'endpoint': endpoint,
      'apiKey': '',
    }),
    TranslationConnectionStatus.fromJson,
  );
}

Future<TranslationConnectionStatus> translationTestConnectionV2({
  required String db,
  required String provider,
  required String endpoint,
  required String apiKey,
  String? model,
}) async {
  _requireKeylessTranslation(apiKey);
  return _one(
    await httpApiClient.call('translation_test_connection_v2', {
      'provider': provider,
      'endpoint': endpoint,
      'apiKey': '',
      'model': model,
    }),
    TranslationConnectionStatus.fromJson,
  );
}

Future<TranslationState> translationInspect({
  required String db,
  int? bookId,
  int? chapterIndex,
  required bool replaceExisting,
}) async => _one(
  await httpApiClient.call('translation_inspect', {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
    'replaceExisting': replaceExisting,
  }),
  TranslationState.fromJson,
);

Future<TranslationState> translationStartExclusive({
  required String db,
  required TranslationRequest request,
  required bool replaceExisting,
}) async {
  _requireKeylessTranslation(request.apiKey);
  return _one(
    await httpApiClient.call('translation_start_exclusive', {
      'request': request.toJson(),
      'replaceExisting': replaceExisting,
    }),
    TranslationState.fromJson,
  );
}

Future<NextTranslation?> translationReviewNext({
  required String db,
  required int bookId,
  required int chapterIndex,
  required int revision,
}) async {
  final value = await httpApiClient.call('translation_review_next', {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
    'revision': revision,
  });
  return value == null ? null : _one(value, NextTranslation.fromJson);
}

Future<TranslationState> translationEnqueueNext({
  required String db,
  required TranslationRequest request,
  required String foregroundJob,
  required String identity,
}) async {
  _requireKeylessTranslation(request.apiKey);
  return _one(
    await httpApiClient.call('translation_enqueue_next', {
      'request': request.toJson(),
      'foregroundJob': foregroundJob,
      'identity': identity,
    }),
    TranslationState.fromJson,
  );
}

Future<TranslationState> translationStart({
  required String db,
  required TranslationRequest request,
}) async {
  _requireKeylessTranslation(request.apiKey);
  return _one(
    await httpApiClient.call('translation_start', {
      'request': request.toJson(),
    }),
    TranslationState.fromJson,
  );
}

Future<String> communityTranslationEndpoint({required String db}) async =>
    await httpApiClient.call('community_translation_endpoint') as String;

Future<void> communityTranslationHealth({
  required String db,
  required String approvedEndpoint,
}) async {
  await httpApiClient.call('community_translation_health', {
    'approvedEndpoint': approvedEndpoint,
  });
}

Future<CommunityChapter> communityTranslationPrepare({
  required String db,
  required String dir,
  required int bookId,
  required int chapterIndex,
}) async => _one(
  await httpApiClient.call('community_translation_prepare', {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
  }),
  CommunityChapter.fromJson,
);

Future<List<CommunityTranslation>> communityTranslationRun({
  required String db,
  required String dir,
  required CommunityTranslationRequest request,
}) async => _many(
  await httpApiClient.call('community_translation_run', {
    'request': request.toJson(),
  }),
  CommunityTranslation.fromJson,
);

Future<String> translationSubtitleApprove({
  required String db,
  required int revision,
  required String apiKey,
  required bool consent,
}) async {
  _requireKeylessTranslation(apiKey);
  return await httpApiClient.call('translation_subtitle_approve', {
    'revision': revision,
    'apiKey': apiKey,
    'consent': consent,
  }) as String;
}

Future<void> translationSubtitleRevoke({
  required String db,
  required String token,
}) async {
  await httpApiClient.call('translation_subtitle_revoke', {'token': token});
}

Future<List<String>> translationSubtitleText({
  required String db,
  required String token,
  required List<String> texts,
}) async => (await httpApiClient.call('translation_subtitle_text', {
  'token': token,
  'texts': texts,
}) as List).cast<String>();

Future<String> translationCatalogApprove({
  required String db,
  required int revision,
  required bool titles,
  required bool descriptions,
  required String apiKey,
}) async {
  _requireKeylessTranslation(apiKey);
  return await httpApiClient.call('translation_catalog_approve', {
    'revision': revision,
    'titles': titles,
    'descriptions': descriptions,
    'apiKey': apiKey,
  }) as String;
}

Future<void> translationCatalogRevoke({
  required String db,
  required String token,
}) async {
  await httpApiClient.call('translation_catalog_revoke', {'token': token});
}

Future<List<String>> translationCatalogText({
  required String db,
  required String token,
  required bool description,
  required List<String> texts,
}) async => (await httpApiClient.call('translation_catalog_text', {
  'token': token,
  'description': description,
  'texts': texts,
}) as List).cast<String>();

Future<TranslationState> translationState({required String db}) async => _one(
  await httpApiClient.call('translation_state'),
  TranslationState.fromJson,
);

Future<TranslationState> translationClearReviewed({
  required String db,
  required List<TranslationTaskRecord> tasks,
}) async => _one(
  await httpApiClient.call('translation_clear_reviewed', {
    'tasks': [for (final task in tasks) task.toJson()],
  }),
  TranslationState.fromJson,
);

Future<TranslationState> translationControl({
  required String db,
  required TranslationAction action,
  String? id,
  String? apiKey,
}) async {
  _requireKeylessTranslation(apiKey);
  return _one(
    await httpApiClient.call('translation_control', {
      'action': action.name,
      'id': id,
      'apiKey': apiKey,
    }),
    TranslationState.fromJson,
  );
}

Future<String> translationResult({
  required String db,
  required String id,
}) async =>
    await httpApiClient.call('translation_result', {'id': id}) as String;

Future<Uint32List> translationBilingualColumns({
  required String original,
  required String translated,
}) async => Uint32List.fromList([
  for (final offset in await httpApiClient.call(
    'translation_bilingual_columns',
    {'original': original, 'translated': translated},
  ) as List)
    offset as int,
]);

Future<String> translationBilingual({
  required String original,
  required String translated,
}) async => await httpApiClient.call('translation_bilingual', {
  'original': original,
  'translated': translated,
}) as String;

Future<SpeechProfiles> _speechProfiles(
  String method, [
  Map<String, dynamic> args = const {},
]) async =>
    _one(await httpApiClient.call(method, args), SpeechProfiles.fromJson);

Future<SpeechProfiles> speechProfilesLoad({required String dbPath}) =>
    _speechProfiles('speech_profiles_load');

Future<SpeechProfiles> speechProfileSave({
  required String dbPath,
  required SpeechProfile profile,
  required int expectedRevision,
}) => _speechProfiles('speech_profile_save', {
  'profile': profile.toJson(),
  'expectedRevision': expectedRevision,
});

Future<SpeechProfiles> speechProfileDelete({
  required String dbPath,
  required String id,
  required int expectedRevision,
}) => _speechProfiles('speech_profile_delete', {
  'id': id,
  'expectedRevision': expectedRevision,
});

Future<SpeechProfiles> speechProfileSelect({
  required String dbPath,
  String? id,
  required int expectedRevision,
}) => _speechProfiles('speech_profile_select', {
  'id': id,
  'expectedRevision': expectedRevision,
});

Future<int> speechLegacyMatches({
  required String db,
  required int bookId,
  required int index,
  required String title,
}) async => await httpApiClient.call('speech_legacy_matches', {
  'bookId': bookId,
  'index': index,
  'title': title,
}) as int;

Future<SearchPage> speechFindText({
  required String text,
  required String query,
  required int fromUtf16,
  required int limit,
}) async => _one(
  await httpApiClient.call('speech_find_text', {
    'text': text,
    'query': query,
    'fromUtf16': fromUtf16,
    'limit': limit,
  }),
  SearchPage.fromJson,
);

Future<Uint32List> speechPassageEnds({required String text}) async =>
    Uint32List.fromList([
      for (final offset in await httpApiClient.call('speech_passage_ends', {
        'text': text,
      }) as List)
        (offset as num).toInt(),
    ]);

Future<SpeechServer> speechValidate({required SpeechServer server}) async =>
    _one(
      await httpApiClient.call('speech_validate', {'server': server.toJson()}),
      SpeechServer.fromJson,
    );

Map<String, dynamic> _speechRequest(
  SpeechServer server,
  String passage,
  bool approved,
  String requestId,
) => {
  'server': server.toJson(),
  'passage': passage,
  'approved': approved,
  'requestId': requestId,
};

Future<List<String>> speechDiscover({
  required SpeechServer server,
  required String kind,
  required bool approved,
  required String requestId,
}) async => (await httpApiClient.call('speech_discover', {
  'server': server.toJson(),
  'kind': kind,
  'approved': approved,
  'requestId': requestId,
}) as List).cast<String>();

Future<SpeechMetadata> speechProbe({
  required SpeechServer server,
  required String passage,
  required bool approved,
  required String requestId,
}) async => _one(
  await httpApiClient.call(
    'speech_probe',
    _speechRequest(server, passage, approved, requestId),
  ),
  SpeechMetadata.fromJson,
);

Future<Uint8List> speechRender({
  required SpeechServer server,
  required String passage,
  required bool approved,
  required String requestId,
}) async => _unb64(
  await httpApiClient.call(
    'speech_render',
    _speechRequest(server, passage, approved, requestId),
  ),
);

Future<Uint8List> speechCache({
  required String db,
  required SpeechServer server,
  required String passage,
  required String action,
  required bool approved,
  required String requestId,
}) async => _unb64(
  await httpApiClient.call('speech_cache', {
    ..._speechRequest(server, passage, approved, requestId),
    'action': action,
  }),
);

Future<SpeechDownloadReview?> speechCacheReviewedPlan({
  required String db,
  required SpeechServer server,
  required String passage,
  required String platform,
  String? approval,
}) async {
  try {
    return _one<SpeechDownloadReview>(
      await httpApiClient.call('speech_cache_reviewed_plan', {
        'server': server.toJson(),
        'passage': passage,
        'platform': platform,
        'approval': ?approval,
      }),
      SpeechDownloadReview.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'speech_cache_reviewed_plan'") {
      rethrow;
    }
    if (approval != null) throw const RpcFailure('speech.stale');
    return null;
  }
}

Future<SpeechCacheCoverage?> speechCacheChapter({
  required String db,
  required SpeechServer server,
  required String passage,
  required String platform,
  String? review,
}) async {
  try {
    return _one<SpeechCacheCoverage>(
      await httpApiClient.call('speech_cache_chapter', {
        'server': server.toJson(),
        'passage': passage,
        'platform': platform,
        'review': ?review,
      }),
      SpeechCacheCoverage.fromJson,
    );
  } on RpcFailure catch (error) {
    // Older engines only expose the whole cache. Never broaden a removal.
    if (review != null ||
        error.message != "unknown RPC method 'speech_cache_chapter'") {
      rethrow;
    }
    return null;
  }
}

Future<SpeechCacheInventory?> speechCacheInventory({required String db}) async {
  try {
    return _one<SpeechCacheInventory>(
      await httpApiClient.call('speech_cache_inventory'),
      SpeechCacheInventory.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'speech_cache_inventory'") rethrow;
    return null;
  }
}

Future<void> speechClearInventory({
  required String db,
  required String revision,
}) async {
  await httpApiClient.call('speech_clear_inventory', {'revision': revision});
}

Future<SpeechCacheInventory?> speechAgedInventory({
  required String db,
  required int days,
}) async {
  try {
    return _one<SpeechCacheInventory>(
      await httpApiClient.call('speech_aged_inventory', {'days': days}),
      SpeechCacheInventory.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'speech_aged_inventory'") rethrow;
    return null;
  }
}

Future<void> speechClearAgedInventory({
  required String db,
  required int days,
  required String revision,
}) async {
  await httpApiClient.call('speech_clear_aged_inventory', {
    'days': days,
    'revision': revision,
  });
}

Future<int> speechCacheSize({required String db, required bool clear}) async =>
    await httpApiClient.call('speech_cache_size', {'clear': clear}) as int;

Future<Uint32List> speechCacheDownloadPlan({
  required String db,
  required SpeechServer server,
  required String passage,
  required String platform,
}) async {
  try {
    final values = await httpApiClient.call('speech_cache_download_plan', {
      'server': server.toJson(),
      'passage': passage,
      'platform': platform,
    }) as List;
    return Uint32List.fromList([for (final value in values) value as int]);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'speech_cache_download_plan'") {
      rethrow;
    }
    // Older engines check each cache entry during the approved download.
    return speechCachePlan(passage: passage, platform: platform);
  }
}

Future<Uint32List> speechCachePlan({
  required String passage,
  required String platform,
}) async => Uint32List.fromList([
  for (final offset in await httpApiClient.call('speech_cache_plan', {
    'passage': passage,
    'platform': platform,
  }) as List)
    (offset as num).toInt(),
]);

Future<void> speechCancel({required String requestId}) async {
  await httpApiClient.call('speech_cancel', {'requestId': requestId});
}

Future<SyncConfigView> _syncView(
  String method,
  Map<String, dynamic> parameters,
) async =>
    _one(await httpApiClient.call(method, parameters), SyncConfigView.fromJson);

Future<SyncConfigView> syncConfigLoad({
  required String db,
  SyncDefaults? defaults,
}) => _syncView('sync_config_load', {'defaults': defaults?.toJson()});

Future<SyncConfigView> syncConfigRestoreDefaults({
  required String db,
  required int revision,
  required SyncDefaults defaults,
}) => _syncView('sync_config_restore_defaults', {
  'revision': revision,
  'defaults': defaults.toJson(),
});

Future<SyncConfigView> syncConfigUpdate({
  required String db,
  required int revision,
  required SyncSettingsPatch patch,
}) => _syncView('sync_config_update', {
  'revision': revision,
  'patch': patch.toJson(),
});

Future<void> syncConfigProbe({
  required String db,
  required int revision,
  required String url,
  String? anonKey,
}) async {
  await httpApiClient.call('sync_config_probe', {
    'revision': revision,
    'url': url,
    'anonKey': anonKey,
  });
}

Future<SyncConfigView> syncConfigProject({
  required String db,
  required int revision,
  required String url,
  String? anonKey,
}) => _syncView('sync_config_project', {
  'revision': revision,
  'url': url,
  'anonKey': anonKey,
});

Future<SyncConfigView> syncConfigImport({
  required String db,
  required int revision,
  required String text,
}) => _syncView('sync_config_import', {'revision': revision, 'text': text});

Future<SyncConfigView> syncConfigClear({
  required String db,
  required int revision,
}) => _syncView('sync_config_clear', {'revision': revision});

Future<String> syncConfigExport({
  required String db,
  required int revision,
}) async =>
    await httpApiClient.call('sync_config_export', {'revision': revision})
        as String;

Future<PersonalStatus> personalSyncStatus({required String db}) async => _one(
  await httpApiClient.call('personal_sync_status'),
  PersonalStatus.fromJson,
);

Future<PersonalStatus> personalSyncConfigure({
  required String db,
  required int revision,
  required String url,
  required String key,
  String? configText,
}) async => _one(
  await httpApiClient.call('personal_sync_configure', {
    'revision': revision,
    'url': url,
    'key': key,
    'configText': configText,
  }),
  PersonalStatus.fromJson,
);

Future<void> personalSyncProbe({
  required String db,
  required int revision,
  required String url,
  String? key,
}) async {
  await httpApiClient.call('personal_sync_probe', {
    'revision': revision,
    'url': url,
    'key': key,
  });
}

Future<String> personalSyncExport({
  required String db,
  required int revision,
}) async =>
    await httpApiClient.call('personal_sync_export', {'revision': revision})
        as String;

Future<PersonalStatus> personalSyncLink({
  required String db,
  required int revision,
  required String approvedUrl,
}) async => _one(
  await httpApiClient.call('personal_sync_link', {
    'revision': revision,
    'approvedUrl': approvedUrl,
  }),
  PersonalStatus.fromJson,
);

Future<PersonalStatus> personalSyncSignIn({
  required String db,
  required int revision,
  required String approvedUrl,
  required CommunityLogin login,
}) async => _one(
  await httpApiClient.call('personal_sync_sign_in', {
    'revision': revision,
    'approvedUrl': approvedUrl,
    'login': login.toJson(),
  }),
  PersonalStatus.fromJson,
);

Future<PersonalStatus> personalSyncDisconnect({
  required String db,
  required int revision,
  required bool clear,
}) async => _one(
  await httpApiClient.call('personal_sync_disconnect', {
    'revision': revision,
    'clear': clear,
  }),
  PersonalStatus.fromJson,
);

Future<PersonalStatus> personalSyncActivate({
  required String db,
  required int revision,
  required PersonalProvider provider,
}) async => _one(
  await httpApiClient.call('personal_sync_activate', {
    'revision': revision,
    'provider': provider.name,
  }),
  PersonalStatus.fromJson,
);

Future<PersonalStatus> personalSyncSelect({
  required String db,
  required int revision,
  required PersonalSelection selection,
  required String approvedUrl,
}) async => _one(
  await httpApiClient.call('personal_sync_select', {
    'revision': revision,
    'selection': selection.toJson(),
    'approvedUrl': approvedUrl,
  }),
  PersonalStatus.fromJson,
);

Future<PersonalRecovery> personalSyncRecover({
  required String db,
  required int revision,
  required String approvedUrl,
  String? previewId,
}) async => _one(
  await httpApiClient.call('personal_sync_recover', {
    'revision': revision,
    'approvedUrl': approvedUrl,
    'previewId': previewId,
  }),
  PersonalRecovery.fromJson,
);

Future<PersonalRecoveryOptions?> personalSyncRecoveryOptions({
  required String db,
  required int revision,
  required String approvedUrl,
}) async {
  try {
    return _one<PersonalRecoveryOptions>(
      await httpApiClient.call('personal_sync_recovery_options', {
        'revision': revision,
        'approvedUrl': approvedUrl,
      }),
      PersonalRecoveryOptions.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message ==
        "unknown RPC method 'personal_sync_recovery_options'") {
      return null;
    }
    rethrow;
  }
}

Future<PersonalRecovery> personalSyncRecoverSelected({
  required String db,
  required int revision,
  required String approvedUrl,
  required String previewId,
  required Uint32List slots,
}) async => _one(
  await httpApiClient.call('personal_sync_recover_selected', {
    'revision': revision,
    'approvedUrl': approvedUrl,
    'previewId': previewId,
    'slots': slots.toList(growable: false),
  }),
  PersonalRecovery.fromJson,
);

Future<PersonalBookmarkReview?> personalSyncReviewBookmarks({
  required String db,
  required int revision,
  required String approvedUrl,
  required int offset,
}) async {
  try {
    return _one<PersonalBookmarkReview>(
      await httpApiClient.call('personal_sync_review_bookmarks', {
        'revision': revision,
        'approvedUrl': approvedUrl,
        'offset': offset,
      }),
      PersonalBookmarkReview.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message ==
        "unknown RPC method 'personal_sync_review_bookmarks'") {
      return null;
    }
    rethrow;
  }
}

Future<PersonalStatus> personalSyncResolveBookmarks({
  required String db,
  required int revision,
  required String approvedUrl,
  required String previewId,
  required Uint32List keep,
  required Uint32List remove,
}) async => _one(
  await httpApiClient.call('personal_sync_resolve_bookmarks', {
    'revision': revision,
    'approvedUrl': approvedUrl,
    'previewId': previewId,
    'keep': keep.toList(growable: false),
    'remove': remove.toList(growable: false),
  }),
  PersonalStatus.fromJson,
);

Future<PersonalStatus> personalSyncRun({
  required String db,
  required int revision,
  required String approvedUrl,
  required PersonalTrigger trigger,
  required bool wifi,
  PersonalReader? reader,
}) async => _one(
  await httpApiClient.call('personal_sync_run', {
    'revision': revision,
    'approvedUrl': approvedUrl,
    'trigger': trigger.name,
    'wifi': wifi,
    'reader': reader?.toJson(),
  }),
  PersonalStatus.fromJson,
);

Future<void> personalSyncCancel({required String db}) async {
  await httpApiClient.call('personal_sync_cancel');
}

Future<String> personalSyncSchema() async =>
    await httpApiClient.call('personal_sync_schema') as String;

Future<CloudSyncState> cloudSyncConfiguredQueue({
  required String db,
  required int revision,
  required int configRevision,
  required String approvedUrl,
}) => _cloudState('cloud_sync_configured_queue', {
  'revision': revision,
  'configRevision': configRevision,
  'approvedUrl': approvedUrl,
});

Future<CloudSyncState> cloudSyncConfiguredLibrary({
  required String db,
  required int revision,
  required int configRevision,
  required String approvedUrl,
  required bool includeManifest,
}) => _cloudState('cloud_sync_configured_library', {
  'revision': revision,
  'configRevision': configRevision,
  'approvedUrl': approvedUrl,
  'includeManifest': includeManifest,
});

Future<List<TrackingLinkedBook>> trackingLinked({
  required String db,
  required Tracker tracker,
  required String revision,
}) async => _many(
  await httpApiClient.call('tracking_linked', {
    'tracker': tracker.name,
    'revision': revision,
  }),
  TrackingLinkedBook.fromJson,
);

Future<List<TrackingProgressItem>> trackingReviewProgress({
  required String db,
  required Tracker tracker,
  required String revision,
  required List<int> bookIds,
}) async => _many(
  await httpApiClient.call('tracking_review_progress', {
    'tracker': tracker.name,
    'revision': revision,
    'bookIds': bookIds,
  }),
  TrackingProgressItem.fromJson,
);

Future<String> trackingSendProgress({
  required String db,
  required Tracker tracker,
  required String revision,
  required TrackingProgressItem item,
}) async => await httpApiClient.call('tracking_send_progress', {
  'tracker': tracker.name,
  'revision': revision,
  'item': item.toJson(),
}) as String;

Future<TrackingSyncPolicy> trackingSyncPolicy({
  required String db,
  required String action,
  required bool enabled,
  required int minutes,
  required bool wifi,
}) async => _one(
  await httpApiClient.call('tracking_sync_policy', {
    'action': action,
    'enabled': enabled,
    'minutes': minutes,
    'wifi': wifi,
  }),
  TrackingSyncPolicy.fromJson,
);

Future<TrackingSyncPolicy> trackingSyncReviewed({
  required String db,
  required String action,
  required TrackingSyncPolicy expected,
  required bool enabled,
  required int minutes,
  required bool wifi,
}) async {
  try {
    return _one<TrackingSyncPolicy>(
      await httpApiClient.call('tracking_sync_reviewed', {
        'action': action,
        'expected': expected.toJson(),
        'enabled': enabled,
        'minutes': minutes,
        'wifi': wifi,
      }),
      TrackingSyncPolicy.fromJson,
    );
  } on RpcFailure catch (error) {
    // An older server must not turn a reviewed write into an unconditional one.
    if (error.message == "unknown RPC method 'tracking_sync_reviewed'") {
      throw StateError('tracking.unavailable');
    }
    rethrow;
  }
}

Future<void> trackingRecordNetwork({
  required String db,
  required int bookId,
  required int chapter,
  required int total,
  required bool incognito,
  required bool wifiConnected,
}) async {
  await httpApiClient.call('tracking_record_network', {
    'bookId': bookId,
    'chapter': chapter,
    'total': total,
    'incognito': incognito,
    // A browser has no trusted view of the host network.
    'wifiConnected': false,
  });
}

Future<List<TrackerInfo>> trackingAccounts({
  required String db,
  int? bookId,
}) async => _many(
  await httpApiClient.call('tracking_accounts', {'bookId': bookId}),
  TrackerInfo.fromJson,
);

Future<String> trackingOrigin({required String address}) async =>
    await httpApiClient.call('tracking_origin', {'address': address}) as String;

Future<void> trackingConnect({
  required String db,
  required TrackingSignIn input,
}) async {
  await httpApiClient.call('tracking_connect', {'input': input.toJson()});
}

Future<TrackingAuthorization> trackingAuthorize({
  required String db,
  required Tracker tracker,
  required String clientId,
  required String reply,
}) async => _one(
  await httpApiClient.call('tracking_authorize', {
    'tracker': tracker.name,
    'clientId': clientId,
    'reply': reply,
  }),
  TrackingAuthorization.fromJson,
);

Future<void> trackingFinish({
  required String db,
  required String attemptId,
}) async {
  await httpApiClient.call('tracking_finish', {'attemptId': attemptId});
}

Future<void> trackingCancel({
  required String db,
  required String attemptId,
}) async {
  await httpApiClient.call('tracking_cancel', {'attemptId': attemptId});
}

Future<List<TrackerTitle>> trackingSearch({
  required String db,
  required Tracker tracker,
  required String revision,
  required String query,
}) async => _many(
  await httpApiClient.call('tracking_search', {
    'tracker': tracker.name,
    'revision': revision,
    'query': query,
  }),
  TrackerTitle.fromJson,
);

Future<void> trackingChange({
  required String db,
  required TrackingChange change,
}) async {
  // Older servers reject unknown fields. Never drop an actual approval.
  final payload = change.toJson();
  if (change.reviewKey == null) payload.remove('reviewKey');
  await httpApiClient.call('tracking_change', {'change': payload});
}

Future<void> trackingRecord({
  required String db,
  required int bookId,
  required int chapter,
  required int total,
  required bool incognito,
}) async {
  await httpApiClient.call('tracking_record', {
    'bookId': bookId,
    'chapter': chapter,
    'total': total,
    'incognito': incognito,
  });
}

Future<CommunityHubSnapshot> communityHub({required String db}) async => _one(
  await httpApiClient.call('community_hub'),
  CommunityHubSnapshot.fromJson,
);

Future<ProfileSummary> communityProfileSummary({
  required String db,
  required int today,
  required int accountLevel,
  required int accountXp,
}) async => _one(
  await httpApiClient.call('community_profile_summary', {
    'today': today,
    'accountLevel': accountLevel,
    'accountXp': accountXp,
  }),
  ProfileSummary.fromJson,
);

Future<DonationLeaderboardEntry?> communityOwnDonation({
  required String db,
  required String profileId,
}) async {
  final data = await httpApiClient.call('community_own_donation', {
    'profileId': profileId,
  });
  return data == null ? null : _one(data, DonationLeaderboardEntry.fromJson);
}

Future<LeaderboardEntry?> communityOwnRank({
  required String db,
  required String profileId,
}) async {
  final data = await httpApiClient.call('community_own_rank', {
    'profileId': profileId,
  });
  return data == null ? null : _one(data, LeaderboardEntry.fromJson);
}

Future<int?> communityDiscordOnline({required String db}) async =>
    (await httpApiClient.call('community_discord_online') as num?)?.toInt();

Future<ProfileSocial> communityProfileSocial({
  required String db,
  required String profileId,
}) async => _one(
  await httpApiClient.call('community_profile_social', {
    'profileId': profileId,
  }),
  ProfileSocial.fromJson,
);

Future<void> communityPostProfileComment({
  required String db,
  required String profileId,
  required String text,
  required bool approved,
}) async {
  await httpApiClient.call('community_post_profile_comment', {
    'profileId': profileId,
    'text': text,
    'approved': approved,
  });
}

Future<Uint8List> communityProfileAvatar({
  required String db,
  required String profileId,
  required String url,
  required bool approved,
}) async => _unb64(
  await httpApiClient.call('community_profile_avatar', {
    'profileId': profileId,
    'url': url,
    'approved': approved,
  }),
);

Future<Uint8List> communityProfileCover({
  required String db,
  required String profileId,
  required String url,
  required bool approved,
}) async => _unb64(
  await httpApiClient.call('community_profile_cover', {
    'profileId': profileId,
    'url': url,
    'approved': approved,
  }),
);

Future<CloudProfile?> communityProfile({
  required String db,
  required bool forceRefresh,
}) async {
  final value = await httpApiClient.call('community_profile', {
    'forceRefresh': forceRefresh,
  });
  return value == null ? null : _one(value, CloudProfile.fromJson);
}

Future<CloudProfile> communitySignIn({
  required String db,
  required CommunityLogin input,
}) async => _one(
  await httpApiClient.call('community_sign_in', {'input': input.toJson()}),
  CloudProfile.fromJson,
);

Future<CloudProfile?> communityLoginAt({
  required String db,
  required CommunityLogin input,
  required bool signup,
  required int revision,
  required String approvedUrl,
}) async {
  final value = await httpApiClient.call('community_login_at', {
    'input': input.toJson(),
    'signup': signup,
    'revision': revision,
    'approvedUrl': approvedUrl,
  });
  return value == null ? null : _one(value, CloudProfile.fromJson);
}

Future<CloudProfile?> communitySignUp({
  required String db,
  required CommunityLogin input,
}) async {
  final value = await httpApiClient.call('community_sign_up', {
    'input': input.toJson(),
  });
  return value == null ? null : _one(value, CloudProfile.fromJson);
}

Future<void> communitySignOut({required String db}) async {
  await httpApiClient.call('community_sign_out');
}

Future<void> communityChangePassword({
  required String db,
  required String profileId,
  required String currentPassword,
  required String newPassword,
}) async {
  await httpApiClient.call('community_change_password', {
    'profileId': profileId,
    'currentPassword': currentPassword,
    'newPassword': newPassword,
  });
}

Future<void> communityResetPassword({
  required String db,
  required String email,
}) async {
  await httpApiClient.call('community_reset_password', {'email': email});
}

Future<void> communityResetPasswordAt({
  required String db,
  required String email,
  required int revision,
  required String approvedUrl,
}) async {
  await httpApiClient.call('community_reset_password_at', {
    'email': email,
    'revision': revision,
    'approvedUrl': approvedUrl,
  });
}

Future<CloudProfile> communityUpdateProfile({
  required String db,
  required CommunityProfilePatch input,
}) async => _one(
  await httpApiClient.call('community_update_profile', {
    // Older servers reject unknown fields. Omit only absent values. A supplied
    // account guard must never be dropped, even if the server rejects it.
    'input': input.toJson()..removeWhere((_, value) => value == null),
  }),
  CloudProfile.fromJson,
);

Future<List<LeaderboardEntry>> communityReadingLeaderboard({
  required String db,
  required int limit,
  required int offset,
}) async => _many(
  await httpApiClient.call('community_reading_leaderboard', {
    'limit': limit,
    'offset': offset,
  }),
  LeaderboardEntry.fromJson,
);

Future<List<DonationLeaderboardEntry>> communityDonationLeaderboard({
  required String db,
  required int limit,
  required int offset,
}) async => _many(
  await httpApiClient.call('community_donation_leaderboard', {
    'limit': limit,
    'offset': offset,
  }),
  DonationLeaderboardEntry.fromJson,
);

Future<void> communitySyncReviewedReadingStats({
  required String db,
  required int today,
  required bool approved,
  required bool speedApproved,
  required String approval,
}) async {
  await httpApiClient.call('community_sync_reviewed_reading_stats', {
    'today': today,
    'approved': approved,
    'speedApproved': speedApproved,
    'approval': approval,
  });
}

Future<void> communitySyncReadingStatsWithSpeed({
  required String db,
  required int today,
  required bool approved,
  required bool speedApproved,
}) async {
  await httpApiClient.call('community_sync_reading_stats_with_speed', {
    'today': today,
    'approved': approved,
    'speedApproved': speedApproved,
  });
}

Future<void> communitySyncReadingStats({
  required String db,
  required int today,
  required bool approved,
}) async {
  await httpApiClient.call('community_sync_reading_stats', {
    'today': today,
    'approved': approved,
  });
}

Future<List<CommunityBookItem>> communityBooks({
  required String db,
  String? query,
  required int limit,
}) async => _many(
  await httpApiClient.call('community_books', {'query': query, 'limit': limit}),
  CommunityBookItem.fromJson,
);

Future<List<CommunityChapterItem>> communityChapters({
  required String db,
  required String bookId,
}) async => _many(
  await httpApiClient.call('community_chapters', {'bookId': bookId}),
  CommunityChapterItem.fromJson,
);

Future<String> communityChapterContent({
  required String db,
  required String chapterId,
}) async => await httpApiClient.call('community_chapter_content', {
  'chapterId': chapterId,
}) as String;

Future<CommunityBookItem> communityPublishBook({
  required String db,
  required CommunityBookDraft input,
}) async => _one(
  await httpApiClient.call('community_publish_book', {'input': input.toJson()}),
  CommunityBookItem.fromJson,
);

Future<void> communityRateChapter({
  required String db,
  required String chapterId,
  required int rating,
}) async {
  await httpApiClient.call('community_rate_chapter', {
    'chapterId': chapterId,
    'rating': rating,
  });
}

Future<List<CharacterArtItem>> communityArt({
  required String db,
  required int limit,
}) async => _many(
  await httpApiClient.call('community_art', {'limit': limit}),
  CharacterArtItem.fromJson,
);

Future<List<CharacterArtItem>> communityArtForBook({
  required String db,
  required String bookTitle,
  required bool approved,
}) async => _many(
  await httpApiClient.call('community_art_for_book', {
    'bookTitle': bookTitle,
    'approved': approved,
  }),
  CharacterArtItem.fromJson,
);

Future<Uint8List> communityArtDetail({
  required String db,
  required String artId,
  required String approvedUrl,
  required bool approved,
}) async => _unb64(
  await httpApiClient.call('community_art_detail', {
    'artId': artId,
    'approvedUrl': approvedUrl,
    'approved': approved,
  }),
);

Future<void> communityReportArt({
  required String db,
  required String artId,
  required String reason,
  required bool approved,
}) async {
  await httpApiClient.call('community_report_art', {
    'artId': artId,
    'reason': reason,
    'approved': approved,
  });
}

Future<List<ArtModel>> artModels() async =>
    _many(await httpApiClient.call('art_models'), ArtModel.fromJson);

Future<String> artPrompt({
  required String address,
  required String character,
  required String book,
  required String style,
  required String input,
}) async => await httpApiClient.call('art_prompt', {
  'address': address,
  'character': character,
  'book': book,
  'style': style,
  'input': input,
}) as String;

Future<Uint8List> artGenerate({
  required String address,
  required String model,
  required String prompt,
  required bool approved,
  required String requestId,
}) async => _unb64(
  await httpApiClient.call('art_generate', {
    'address': address,
    'model': model,
    'prompt': prompt,
    'approved': approved,
    'requestId': requestId,
  }),
);

Future<void> artCancel({required String requestId}) async {
  await httpApiClient.call('art_cancel', {'requestId': requestId});
}

Future<DiscordDestination> communityDiscordDestination({
  required String db,
}) async => _one(
  await httpApiClient.call('community_discord_destination'),
  DiscordDestination.fromJson,
);

Future<String> communityDiscordMessage({
  required String kind,
  required String username,
  required String title,
  required String detail,
  required int number,
  required List<String> titles,
}) async => await httpApiClient.call('community_discord_message', {
  'kind': kind,
  'username': username,
  'title': title,
  'detail': detail,
  'number': number,
  'titles': titles,
}) as String;

Future<Uint8List> communityDiscordImage({required List<int> image}) async =>
    _unb64(
      await httpApiClient.call('community_discord_image', {
        'image': _b64(image),
      }),
    );

Future<void> communityDiscordPost({
  required String db,
  required DiscordPost post,
  required List<int> image,
}) async {
  await httpApiClient.call('community_discord_post', {
    'post': post.toJson(),
    'image': _b64(image),
  });
}

Future<Uint8List> communityArtwork({
  required String db,
  required String artId,
}) async =>
    _unb64(await httpApiClient.call('community_artwork', {'artId': artId}));

Future<CharacterArtItem> communitySubmitArt({
  required String db,
  required CommunityArtDraft input,
}) async => _one(
  await httpApiClient.call('community_submit_art', {'input': input.toJson()}),
  CharacterArtItem.fromJson,
);

Future<bool> communityToggleLike({
  required String db,
  required String artId,
}) async =>
    await httpApiClient.call('community_toggle_like', {'artId': artId}) as bool;

Future<List<FeaturePluginItem>> communityPlugins({required String db}) async =>
    _many(
      await httpApiClient.call('community_plugins'),
      FeaturePluginItem.fromJson,
    );

Future<List<BadgeCatalogItem>> communityBadges({required String db}) async =>
    _many(
      await httpApiClient.call('community_badges'),
      BadgeCatalogItem.fromJson,
    );

Future<List<SpiritStoneTransaction>> communityTransactions({
  required String db,
  required int limit,
}) async => _many(
  await httpApiClient.call('community_transactions', {'limit': limit}),
  SpiritStoneTransaction.fromJson,
);

Future<DailyCheckinResult> communityCheckIn({required String db}) async => _one(
  await httpApiClient.call('community_check_in'),
  DailyCheckinResult.fromJson,
);

Future<DailyCheckinResult> communityClaimCheckIn({
  required String db,
  required String approval,
}) async => _one(
  await httpApiClient.call('community_claim_check_in', {'approval': approval}),
  DailyCheckinResult.fromJson,
);

Future<TitleShelf> communityTitles({required String db}) async =>
    _one(await httpApiClient.call('community_titles'), TitleShelf.fromJson);

Future<void> communityEquipTitle({
  required String db,
  required String scope,
  String? titleId,
}) async {
  await httpApiClient.call('community_equip_title', {
    'scope': scope,
    'titleId': titleId,
  });
}

Future<int> communityPurchaseTitle({
  required String db,
  required String scope,
  required String titleId,
  required int cost,
}) async => (await httpApiClient.call('community_purchase_title', {
  'scope': scope,
  'titleId': titleId,
  'cost': cost,
}) as num).toInt();

Future<int> communitySpend({
  required String db,
  required CommunitySpend input,
}) async => (await httpApiClient.call('community_spend', {
  'input': input.toJson(),
}) as num).toInt();

Future<void> communitySubmitProof({
  required String db,
  required CommunityProofDraft input,
}) async {
  await httpApiClient.call('community_submit_proof', {'input': input.toJson()});
}

Future<List<DeveloperPluginItem>> communityDeveloperPlugins({
  required String db,
}) async => _many(
  await httpApiClient.call('community_developer_plugins'),
  DeveloperPluginItem.fromJson,
);

Future<DeveloperPluginItem> communityRegisterPlugin({
  required String db,
  required CommunityPluginDraft input,
}) async => _one(
  await httpApiClient.call('community_register_plugin', {
    'input': input.toJson(),
  }),
  DeveloperPluginItem.fromJson,
);

Future<List<PaymentProofItem>> communityPendingProofs({
  required String db,
}) async => _many(
  await httpApiClient.call('community_pending_proofs'),
  PaymentProofItem.fromJson,
);

Future<void> communityReviewProof({
  required String db,
  required CommunityModeration input,
}) async {
  await httpApiClient.call('community_review_proof', {'input': input.toJson()});
}

Future<List<CharacterArtItem>> communityPendingArt({
  required String db,
}) async => _many(
  await httpApiClient.call('community_pending_art'),
  CharacterArtItem.fromJson,
);

Future<void> communityReviewArt({
  required String db,
  required CommunityModeration input,
}) async {
  await httpApiClient.call('community_review_art', {'input': input.toJson()});
}

Future<List<AdminUserItem>> communityAdminUsers({
  required String db,
  String? search,
  required int limit,
}) async => _many(
  await httpApiClient.call('community_admin_users', {
    'search': search,
    'limit': limit,
  }),
  AdminUserItem.fromJson,
);

Future<void> communityAssignBadge({
  required String db,
  required String userId,
  required String badgeId,
}) async {
  await httpApiClient.call('community_assign_badge', {
    'userId': userId,
    'badgeId': badgeId,
  });
}

Future<void> communityAnnounce({
  required String db,
  required CommunityAnnouncementDraft input,
}) async {
  await httpApiClient.call('community_announce', {'input': input.toJson()});
}

Future<List<RemoteBookReviewItem>> communityBookReviews({
  required String db,
  required String bookTitle,
}) async => _many(
  await httpApiClient.call('community_book_reviews', {'bookTitle': bookTitle}),
  RemoteBookReviewItem.fromJson,
);

Future<CommunityReviewApproval> communityReviewSubmission({
  required String db,
  required String kind,
}) async => _one(
  await httpApiClient.call('community_review_submission', {'kind': kind}),
  CommunityReviewApproval.fromJson,
);

Future<CommunityReviewApproval?> communityReviewPublication({
  required String db,
  required CommunityReviewDraft input,
}) async {
  try {
    return _one<CommunityReviewApproval>(
      await httpApiClient.call('community_review_publication', {
        'input': input.toJson(),
      }),
      CommunityReviewApproval.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'community_review_publication'") {
      rethrow;
    }
    return null;
  }
}

Future<RemoteBookReviewItem> communityPublishBookReview({
  required String db,
  required CommunityReviewDraft input,
  required String approval,
}) async => _one(
  await httpApiClient.call('community_publish_book_review', {
    'input': input.toJson(),
    'approval': approval,
  }),
  RemoteBookReviewItem.fromJson,
);

Future<RemoteChapterReviewItem> communityPublishChapterReview({
  required String db,
  required CommunityReviewDraft input,
  required String approval,
}) async => _one(
  await httpApiClient.call('community_publish_chapter_review', {
    'input': input.toJson(),
    'approval': approval,
  }),
  RemoteChapterReviewItem.fromJson,
);

Future<RemoteBookReviewItem> communitySubmitBookReview({
  required String db,
  required CommunityReviewDraft input,
}) async => _one(
  await httpApiClient.call('community_submit_book_review', {
    'input': input.toJson(),
  }),
  RemoteBookReviewItem.fromJson,
);

Future<List<RemoteChapterReviewItem>> communityChapterReviews({
  required String db,
  required String bookTitle,
}) async => _many(
  await httpApiClient.call('community_chapter_reviews', {
    'bookTitle': bookTitle,
  }),
  RemoteChapterReviewItem.fromJson,
);

Future<RemoteChapterReviewItem> communitySubmitChapterReview({
  required String db,
  required CommunityReviewDraft input,
}) async => _one(
  await httpApiClient.call('community_submit_chapter_review', {
    'input': input.toJson(),
  }),
  RemoteChapterReviewItem.fromJson,
);

Future<List<RemoteGlossaryEntry>> communityPublicGlossary({
  required String db,
  String? bookKey,
}) async => _many(
  await httpApiClient.call('community_public_glossary', {'bookKey': bookKey}),
  RemoteGlossaryEntry.fromJson,
);

Future<List<RemoteGlossaryEntry>> communityMyGlossary({
  required String db,
}) async => _many(
  await httpApiClient.call('community_my_glossary'),
  RemoteGlossaryEntry.fromJson,
);

Future<void> communitySyncGlossary({
  required String db,
  required CommunityGlossaryDraft input,
}) async {
  await httpApiClient.call('community_sync_glossary', {
    'input': input.toJson(),
  });
}

Future<List<RemoteAchievementItem>> communityAchievements({
  required String db,
}) async => _many(
  await httpApiClient.call('community_achievements'),
  RemoteAchievementItem.fromJson,
);

Future<List<RemoteAchievementItem>> communityEvaluateReviewedAchievements({
  required String db,
  required String approval,
}) async => _many(
  await httpApiClient.call('community_evaluate_reviewed_achievements', {
    'approval': approval,
  }),
  RemoteAchievementItem.fromJson,
);

Future<List<RemoteAchievementItem>> communityEvaluateAchievements({
  required String db,
}) async => _many(
  await httpApiClient.call('community_evaluate_achievements'),
  RemoteAchievementItem.fromJson,
);

Future<GlossaryUploadReview?> communityReviewReadingGlossary({
  required String db,
  required int revision,
  required int configRevision,
  required String approvedUrl,
}) async {
  try {
    return _one<GlossaryUploadReview>(
      await httpApiClient.call('community_review_reading_glossary', {
        'revision': revision,
        'configRevision': configRevision,
        'approvedUrl': approvedUrl,
      }),
      GlossaryUploadReview.fromJson,
    );
  } on RpcFailure catch (error) {
    if (error.message !=
        "unknown RPC method 'community_review_reading_glossary'") {
      rethrow;
    }
    return null;
  }
}

Future<int> communityUploadReviewedGlossary({
  required String db,
  required int revision,
  required int configRevision,
  required String approvedUrl,
  required String approval,
  required List<String> selected,
}) async => (await httpApiClient.call('community_upload_reviewed_glossary', {
  'revision': revision,
  'configRevision': configRevision,
  'approvedUrl': approvedUrl,
  'approval': approval,
  'selected': selected,
}) as num).toInt();

Future<int> communitySyncReadingGlossary({
  required String db,
  required int revision,
  required int configRevision,
  required String approvedUrl,
}) async => (await httpApiClient.call('community_sync_reading_glossary', {
  'revision': revision,
  'configRevision': configRevision,
  'approvedUrl': approvedUrl,
}) as num).toInt();

Future<LocalIssueCounts> localIssueCounts({
  required String db,
  required String action,
  String? expected,
  required int framework,
  required int asynchronous,
  required int memory,
}) async => _one(
  await httpApiClient.call('local_issue_counts', {
    'action': action,
    'expected': expected,
    'framework': framework,
    'asynchronous': asynchronous,
    'memory': memory,
  }),
  LocalIssueCounts.fromJson,
);

Future<RuntimeDiagnostics> runtimeDiagnostics({required String db}) async =>
    _one(
      await httpApiClient.call('runtime_diagnostics', {}),
      RuntimeDiagnostics.fromJson,
    );

Future<LibraryDiagnostics> libraryDiagnostics({
  required String db,
  required bool checkIntegrity,
}) async => _one(
  await httpApiClient.call('library_diagnostics', {
    'checkIntegrity': checkIntegrity,
  }),
  LibraryDiagnostics.fromJson,
);

Future<SourceDiagnostics> sourceDiagnostics({
  required String dir,
  required String sourceId,
}) async => _one(
  await httpApiClient.call('source_diagnostics', {'sourceId': sourceId}),
  SourceDiagnostics.fromJson,
);

Future<Uint8List?> wasmSourceCoverPreview({
  required String db,
  required String dir,
  required String sourceId,
  required String expectedSha256,
  required String url,
}) async {
  final raw = await httpApiClient.call('wasm_source_cover_preview', {
    'sourceId': sourceId,
    'expectedSha256': expectedSha256,
    'url': url,
  });
  return raw == null ? null : _unb64(raw);
}
