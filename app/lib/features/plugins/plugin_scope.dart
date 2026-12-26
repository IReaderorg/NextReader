import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../design/theme.dart';
import '../speech/domain/speech_server.dart';
import '../translation/domain/translation_settings.dart';
import 'domain/plugins.dart';
export 'domain/plugins.dart' show PluginInterval;

/// Only installed and enabled packages reach the editors. A theme's Material
/// colors are computed when first displayed and reused on subsequent frames.
class InstalledPlugin {
  const InstalledPlugin({
    required this.id,
    required this.name,
    required this.author,
    required this.description,
    required this.version,
    this.toolKind,
    this.sha256 = '',
    this.selectionKey = '',
    this._light,
    this._dark,
    this.timer = const [],
    this.speech,
    this.translation,
  });

  final String id, name, author, description, sha256, selectionKey;
  final String? toolKind;
  final int version;
  final ColorScheme? _light, _dark;
  ColorScheme? get light => _light;
  ColorScheme? get dark => _dark;
  bool get hasTheme => light != null && dark != null;
  Color? primaryFor(Brightness brightness) =>
      (brightness == Brightness.dark ? dark : light)?.primary;
  final List<PluginInterval> timer;
  final SpeechServer? speech;
  final TranslationServer? translation;
}

final class _EnabledPlugin extends InstalledPlugin {
  _EnabledPlugin(PluginPackage package)
    : _lightRoles = package.light,
      _darkRoles = package.dark,
      super(
        id: package.info.id,
        name: package.info.name,
        version: package.info.version,
        toolKind: package.info.toolKind,
        author: package.info.author,
        description: package.info.description,
        sha256: package.info.sha256,
        selectionKey: package.selectionKey,
        timer: package.timer,
        speech: package.speech,
        translation: package.translation,
      );

  final PluginColors? _lightRoles, _darkRoles;

  // The host binds the selection key to the repository and ID, and the
  // digest to the entire validated package, including its preset values.
  bool matches(PluginPackage package) =>
      selectionKey.isNotEmpty &&
      selectionKey == package.selectionKey &&
      sha256.length == 64 &&
      sha256 == package.info.sha256 &&
      id == package.info.id &&
      version == package.info.version &&
      toolKind == package.info.toolKind;

  @override
  bool get hasTheme => _lightRoles != null && _darkRoles != null;

  @override
  Color? primaryFor(Brightness brightness) {
    final roles = brightness == Brightness.dark ? _darkRoles : _lightRoles;
    return roles == null ? null : Color(roles.primary);
  }

  @override
  late final ColorScheme? light = _scheme(_lightRoles, Brightness.light);

  @override
  late final ColorScheme? dark = _scheme(_darkRoles, Brightness.dark);

  ColorScheme? _scheme(PluginColors? roles, Brightness brightness) {
    if (roles == null) return null;
    return ReaderDesign.pluginColors(
      ColorScheme.fromSeed(
        seedColor: Color(roles.primary),
        brightness: brightness,
      ).copyWith(
        primary: Color(roles.primary),
        onPrimary: Color(roles.onPrimary),
        primaryContainer: Color(roles.primaryContainer),
        onPrimaryContainer: Color(roles.onPrimaryContainer),
        secondary: Color(roles.secondary),
        onSecondary: Color(roles.onSecondary),
        secondaryContainer: Color(roles.secondaryContainer),
        onSecondaryContainer: Color(roles.onSecondaryContainer),
        tertiary: Color(roles.tertiary),
        onTertiary: Color(roles.onTertiary),
        tertiaryContainer: Color(roles.tertiaryContainer),
        onTertiaryContainer: Color(roles.onTertiaryContainer),
        error: Color(roles.error),
        onError: Color(roles.onError),
        errorContainer: Color(roles.errorContainer),
        onErrorContainer: Color(roles.onErrorContainer),
        surfaceContainerLowest: Color(roles.background),
        surface: Color(roles.surface),
        onSurface: Color(roles.onSurface),
        surfaceContainerHighest: Color(roles.surfaceVariant),
        onSurfaceVariant: Color(roles.onSurfaceVariant),
        outline: Color(roles.outline),
        outlineVariant: Color(roles.outlineVariant),
        scrim: Color(roles.scrim),
        inverseSurface: Color(roles.inverseSurface),
        onInverseSurface: Color(roles.inverseOnSurface),
        inversePrimary: Color(roles.inversePrimary),
      ),
    );
  }
}

final class PluginController extends ChangeNotifier {
  PluginController(this.store);

  final PluginStore store;
  PluginLibrary? _library;
  Future<void>? _opening;
  bool _disposed = false;
  List<_EnabledPlugin> _enabled = const [];

  PluginLibrary? get library => _library;
  List<InstalledPlugin> get enabled => _enabled;

  Future<void> restore() async {
    try {
      await refresh();
    } on PluginFailure {
      // The offline reader remains usable. Opening Plugins retries the load
      // and exposes any persistent storage error with a recovery action.
    }
  }

  // Opening Plugins can overlap the startup read. Share only that pending
  // operation, never a completed result or a later stale-revision refresh.
  Future<void> refresh() {
    if (_disposed) return Future<void>.value();
    if (_library != null) return _load();
    return _opening ??= _load().whenComplete(() {
      _opening = null;
    });
  }

  Future<void> _load() async {
    accept(await store.load());
  }

  void accept(PluginLibrary value) {
    if (_disposed || (_library?.revision ?? -1) >= value.revision) return;
    _library = value;
    final previous = {for (final item in _enabled) item.selectionKey: item};
    final next = <_EnabledPlugin>[];
    for (final package in value.installed) {
      if (!package.enabled) continue;
      final item = previous[package.selectionKey];
      next.add(
        item != null && item.matches(package) ? item : _EnabledPlugin(package),
      );
    }
    // Revision guards and management see every accepted change. Keep the
    // inherited editor list stable for disabled or bookkeeping-only changes.
    if (!listEquals(_enabled, next)) {
      _enabled = next.isEmpty ? const [] : List.unmodifiable(next);
    }
    notifyListeners();
  }

  InstalledPlugin? themeOwner(String? key) {
    if (key == null || key.isEmpty) return null;
    for (final plugin in enabled) {
      if (plugin.selectionKey == key && plugin.hasTheme) return plugin;
    }
    return null;
  }

  ColorScheme? theme(String? key, Brightness brightness) {
    final plugin = themeOwner(key);
    return brightness == Brightness.dark ? plugin?.dark : plugin?.light;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class PluginScope extends InheritedWidget {
  const PluginScope({
    super.key,
    required this.enabled,
    this.controller,
    this.configure,
    this.openSource,
    required super.child,
  });

  final List<InstalledPlugin> enabled;
  final PluginController? controller;
  final Future<void> Function(BuildContext, PluginKind)? configure;
  final Future<void> Function(BuildContext context, String sourceId)?
  openSource;

  static PluginScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PluginScope>();

  static List<InstalledPlugin> enabledOf(BuildContext context) =>
      maybeOf(context)?.enabled ?? const [];

  static PluginController? controllerOf(BuildContext context) =>
      maybeOf(context)?.controller;

  @override
  bool updateShouldNotify(PluginScope oldWidget) =>
      !identical(enabled, oldWidget.enabled) ||
      controller != oldWidget.controller ||
      configure != oldWidget.configure ||
      openSource != oldWidget.openSource;
}
