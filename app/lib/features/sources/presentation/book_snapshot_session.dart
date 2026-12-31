import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../domain/public_book_page.dart';
import '../domain/source.dart';
import 'book_web_view.dart';

const _changed = SourceFailure(
  SourceIssue.changed,
  operation: SourceOperation.catalog,
);

/// A single anonymous page, from the reader's Open action to explicit approval
/// or revocation. Renderers receive only the projection for their own surface.
abstract base class BookSnapshotSession extends ValueNotifier<BookWebStatus>
    with WidgetsBindingObserver
    implements BookSnapshotView {
  BookSnapshotSession(this._port) : super(_status(''));

  static const unsupported = SourceFailure(
    SourceIssue.nativeVerification,
    operation: SourceOperation.catalog,
  );

  Future<BookWebView> open(
    BookPageTarget target, {
    PublicBookPage? captured,
  }) async {
    final binding = WidgetsBinding.instance;
    if (_closed ||
        _started ||
        binding.lifecycleState != AppLifecycleState.resumed) {
      if (captured != null) _release(captured.sessionId);
      throw _changed;
    }
    _started = true;
    binding.addObserver(this);
    try {
      _install(captured ?? await _port.open(target));
      return this;
    } catch (_) {
      dispose();
      rethrow;
    }
  }

  @protected
  bool get retired => _closed;

  @protected
  bool accept(Uint8List display, List<String> paragraphs);

  @protected
  Future<bool> current();

  @protected
  void release();

  @protected
  void presented() {
    if (_closed) return;
    _timeout?.cancel();
    value = _ready;
  }

  static BookWebStatus _status(
    String origin, {
    String? pageId,
    Set<BookPageAction> actions = const {},
  }) => (
    currentOrigin: origin,
    approvedOrigin: origin,
    pageId: pageId,
    loading: origin.isNotEmpty && pageId == null,
    progress: null,
    canBack: false,
    canForward: false,
    actions: actions,
  );

  final PublicBookPagePort _port;
  String? _session;
  late final BookWebStatus _ready;
  Timer? _timeout;
  (BookPageAction, String)? _approval;
  bool _started = false;
  bool _closed = false;
  bool _disposed = false;
  bool _busy = false;

  void _install(PublicBookPage page) {
    if (_closed) {
      _release(page.sessionId);
      throw _changed;
    }
    _session = page.sessionId;
    if (page.sessionId.isEmpty ||
        page.pageId.isEmpty ||
        page.origin.isEmpty ||
        !accept(page.display, page.paragraphs)) {
      throw const SourceFailure(
        SourceIssue.content,
        operation: SourceOperation.catalog,
      );
    }
    _ready = _status(
      page.origin,
      pageId: page.pageId,
      actions: Set.unmodifiable(page.actions),
    );
    value = _status(page.origin);
    _timeout = Timer(const Duration(seconds: 120), retire);
  }

  @override
  Future<void> navigate(BookWebCommand command) async => throw unsupported;

  void _require(BookPageAction action, String pageId) {
    if (_closed || value.pageId != pageId || !value.actions.contains(action)) {
      throw _changed;
    }
  }

  Future<void> _visible() async {
    if (_closed) throw _changed;
    try {
      if (await current().timeout(const Duration(seconds: 3))) return;
    } catch (error) {
      retire();
      throw SourceFailure(
        SourceIssue.nativeVerification,
        operation: SourceOperation.catalog,
        cause: error,
      );
    }
    retire();
    throw _changed;
  }

  @override
  Future<BookPageReview> prepare(BookPageAction action, String pageId) async {
    _require(action, pageId);
    if (_busy || _approval != null) throw _changed;
    _busy = true;
    try {
      await _visible();
      _require(action, pageId);
      final review = await _port.prepare(_session!, pageId, action);
      await _visible();
      _require(action, pageId);
      if (review.receipt.isEmpty) throw _changed;
      _approval = (action, review.receipt);
      return review;
    } finally {
      _busy = false;
    }
  }

  @override
  Future<void> apply(
    BookPageAction action,
    String pageId,
    String receipt,
  ) async {
    _require(action, pageId);
    if (_busy || _approval != (action, receipt)) throw _changed;
    _busy = true;
    try {
      await _visible();
      _require(action, pageId);
      if (_approval != (action, receipt)) throw _changed;
      _approval = null;
      // The engine rechecks and consumes the receipt atomically. A completed
      // commit still belongs to the original caller after the route closes.
      try {
        await _port.apply(_session!, pageId, action, receipt);
      } catch (_) {
        if (!_closed) {
          Future.sync(() => _port.discard(_session!, receipt)).ignore();
        }
        rethrow;
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Future<void> discard(String receipt) async {
    if (_closed || _approval?.$2 != receipt) return;
    _approval = null;
    await _port.discard(_session!, receipt);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) retire();
  }

  void _release(String id) {
    if (id.isNotEmpty) Future.sync(() => _port.close(id)).ignore();
  }

  @protected
  void retire() {
    if (_closed) return;
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    _timeout?.cancel();
    _approval = null;
    release();
    if (_session case final id?) _release(id);
    if (!_disposed) value = _status('');
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    retire();
    super.dispose();
  }
}
