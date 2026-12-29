import 'dart:typed_data';

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:material_ui/material_ui.dart';

import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';

/// The adjacent source name owns semantics. Artwork never opens a URL.
class SourceBadge extends StatefulWidget {
  const SourceBadge(this.name, {super.key, this.size = 44})
    : _identity = null,
      _load = null,
      _current = null;

  const SourceBadge._(
    this.name,
    this.size,
    this._identity,
    this._load,
    this._current,
  );

  factory SourceBadge.installed(
    SourceRegistry registry,
    InstalledSource item, {
    double size = 44,
  }) {
    final Object owner = registry.repository;
    final source = item.source;
    if (owner is! SourceArtwork ||
        !item.enabled ||
        item.repository == null ||
        source.sha256.isEmpty) {
      return SourceBadge(source.name, size: size);
    }
    return SourceBadge._(
      source.name,
      size,
      (owner, item),
      () => owner.sourceIcon(source),
      () => identical(registry.find(source.id), item),
    );
  }

  /// A management sheet can remain open while the installation is replaced.
  static Widget current(
    SourceRegistry registry,
    Source source, {
    double size = 56,
  }) => StreamBuilder<void>(
    stream: registry.changes,
    builder: (context, _) {
      final item = registry.find(source.id);
      if (item == null || !identical(item.source, source)) {
        return SourceBadge(source.name, size: size);
      }
      return SourceBadge.installed(registry, item, size: size);
    },
  );

  factory SourceBadge.repository(
    SourceRegistry registry,
    SourceRepository backend,
    Uri? repository,
    WasmRepoEntry entry, {
    bool Function()? active,
  }) {
    final Object owner = backend;
    if (owner is! SourceArtwork ||
        entry.cachedOnly ||
        repository == null ||
        entry.iconUrl?.isNotEmpty != true ||
        entry.sha256.isEmpty) {
      return SourceBadge(entry.name);
    }
    return SourceBadge._(
      entry.name,
      44,
      (owner, repository, entry),
      () => owner.repositoryIcon(repository, entry),
      () =>
          active?.call() != false &&
          registry.allows(entry.requiresAdultAccess) &&
          registry.find(entry.id)?.enabled != false,
    );
  }

  final String name;
  final double size;
  final Object? _identity;
  final Future<Uint8List?> Function()? _load;
  final bool Function()? _current;
  @override
  State<SourceBadge> createState() => _SourceBadgeState();
}

class _SourceBadgeState extends State<SourceBadge> with WidgetsBindingObserver {
  int _revision = 0;
  bool _requested = false;
  Uint8List? _image;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(SourceBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget._identity != oldWidget._identity ||
        widget._current?.call() == false) {
      _revision++;
      _requested = false;
      _image = null;
    }
  }

  @override
  void didHaveMemoryPressure() {
    _revision++;
    if (_image != null) setState(() => _image = null);
  }

  Future<void> _request() async {
    if (!mounted || _requested || widget._current?.call() != true) return;
    _requested = true;
    final revision = _revision;
    try {
      final data = await widget._load!();
      if (!mounted ||
          revision != _revision ||
          data == null ||
          data.isEmpty ||
          widget._current?.call() != true) {
        return;
      }
      setState(() => _image = data);
    } catch (_) {
      // This optional decoration must never replace a source action with an error.
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = widget.name.trim();
    final radius = BorderRadius.circular(12);
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: radius,
      ),
      child: Center(
        child: name.isEmpty
            ? Icon(Icons.public, color: colors.onPrimaryContainer)
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  name.characters.first.toUpperCase(),
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: colors.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
      ),
    );
    Widget child = fallback;
    final current = widget._current?.call() == true;
    if (_image case final bytes? when current) {
      final pixels = (widget.size * MediaQuery.devicePixelRatioOf(context))
          .ceil()
          .clamp(1, 256);
      child = ClipRRect(
        borderRadius: radius,
        child: Image(
          image: ResizeImage(
            MemoryImage(bytes),
            width: pixels,
            height: pixels,
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.contain,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    } else if (!_requested &&
        current &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false) {
      child = _OnPaint(
        key: ValueKey(_revision),
        onVisible: _request,
        child: fallback,
      );
    }
    return ExcludeSemantics(
      child: SizedBox.square(dimension: widget.size, child: child),
    );
  }
}

/// A ListView can build rows in its cache before they enter the viewport.
class _OnPaint extends SingleChildRenderObjectWidget {
  const _OnPaint({
    required super.key,
    required this.onVisible,
    required super.child,
  });
  final VoidCallback onVisible;
  @override
  _PaintBox createRenderObject(BuildContext context) => _PaintBox(onVisible);
}

class _PaintBox extends RenderProxyBox {
  _PaintBox(this._notify);
  VoidCallback? _notify;
  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final request = _notify;
    if (request == null) return;
    _notify = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) request();
    });
  }
}
