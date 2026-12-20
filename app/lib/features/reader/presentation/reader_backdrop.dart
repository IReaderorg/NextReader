import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui show Image;

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../security/security_controller.dart';
import '../domain/reader_backdrop.dart';

part 'reader_backdrop_choice.dart';

// Use a view-owned handle, never an ImageProvider key or the shared image cache.
Future<ui.Image> _decode(Uint8List canonicalPng) async {
  try {
    return await decodeImageFromList(canonicalPng);
  } catch (_) {
    throw BackdropIssue.invalidImage;
  }
}

/// Both the reader and its settings can remain mounted behind other routes
/// and the privacy gate. Each visible session owns its own asynchronous work.
abstract class _BackdropState<T extends StatefulWidget> extends State<T>
    with WidgetsBindingObserver {
  ReadingPreferences get settings;
  ReaderBackdropStore? _store;
  BackdropAccess _access = BackdropAccess.unavailable;
  ModalRoute<dynamic>? _route;
  SecurityController? _gate;
  int _cover = 0;
  int _generation = 0;
  bool _active = false;
  bool _routeCurrent = false;
  bool _highContrast = false;
  ui.Image? _image;

  bool get _hidden =>
      _highContrast ||
      settings.palette == Palette.ink ||
      settings.palette == Palette.oled;
  bool get _enabled => true;
  bool get _inFront =>
      _route?.isCurrent != false &&
      _gate?.sealed != true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool _current(int ticket) =>
      mounted &&
      ticket == _generation &&
      _active &&
      _inFront &&
      _cover == (_gate?.coverSession ?? 0) &&
      identical(settings.backdrop, _store) &&
      _store?.access == _access;

  Future<void> _load(ReaderBackdropStore store, int ticket);
  bool _keepPicker(bool covered) => false;
  void _clear() {
    _image?.dispose();
    _image = null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final gate = SecurityScope.maybeOf(context);
    final route = ModalRoute.of(context);
    final changed = !identical(gate, _gate) || route != _route;
    _gate = gate;
    _route = route;
    _highContrast = MediaQuery.highContrastOf(context);
    _sync(force: changed);
  }

  @override
  void didUpdateWidget(T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _sync());
  }

  void _sync({bool force = false}) {
    final store = settings.backdrop;
    final access = store?.access ?? BackdropAccess.unavailable;
    final current = _route?.isCurrent != false;
    final changed =
        force ||
        !identical(store, _store) ||
        access != _access ||
        _routeCurrent != current;
    final active = _enabled && _inFront && access != BackdropAccess.unavailable;
    final cover = _gate?.coverSession ?? 0;
    final covered = _cover != cover;
    if (!changed && _active == active && !covered) return;
    _store = store;
    _routeCurrent = current;
    _access = access;
    _active = active;
    _cover = cover;
    if (!changed &&
        _route?.isCurrent != false &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.detached &&
        _keepPicker(covered)) {
      return;
    }
    _generation++;
    _clear();
    if (active && store != null) unawaited(_load(store, _generation));
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    _clear();
    super.dispose();
  }
}

/// One center crop per active reader viewport, independent of chapter count.
class ReaderBackdropSurface extends StatefulWidget {
  const ReaderBackdropSurface({
    super.key,
    required this.settings,
    required this.child,
  });
  final ReadingPreferences settings;
  final Widget child;

  @override
  State<ReaderBackdropSurface> createState() => _ReaderBackdropSurfaceState();
}

class _ReaderBackdropSurfaceState
    extends _BackdropState<ReaderBackdropSurface> {
  @override
  ReadingPreferences get settings => widget.settings;
  @override
  bool get _enabled => !_hidden;

  @override
  Future<void> _load(ReaderBackdropStore store, int ticket) async {
    try {
      final revision = await store.revision();
      if (revision == null || !_current(ticket)) return;
      final bytes = await store.read(revision);
      if (!_current(ticket)) return;
      final decoded = await _decode(bytes);
      if (!_current(ticket)) {
        decoded.dispose();
        return;
      }
      setState(() => _image = decoded);
    } catch (_) {
      // The solid paper stays usable. Never clear a saved copy on read failure.
    }
  }

  @override
  Widget build(BuildContext context) => ReaderPaper(
    settings: settings,
    backdrop: _store == null
        ? null
        : RawImage(
            key: _image == null ? null : const Key('reader-backdrop-image'),
            image: _image,
            fit: BoxFit.cover,
          ),
    child: widget.child,
  );
}
