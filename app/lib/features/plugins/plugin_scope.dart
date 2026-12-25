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
  final List<PluginInterval> timer;
  final SpeechServer? speech;
  final TranslationServer? translation;
}

final class _EnabledPlugin extends InstalledPlugin {
  _EnabledPlugin(this.package)
    : super(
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

  final PluginPackage package;

  @override
  late final ColorScheme? light = _scheme(package.light, Brightness.light);

  @override
  late final ColorScheme? dark = _scheme(package.dark, Brightness.dark);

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
  bool _disposed = false;
  List<InstalledPlugin> _enabled = const [];

  PluginLibrary? get library => _library;
  List<InstalledPlugin> get enabled => _enabled;

  Future<void> restore() async {
    try {
      accept(await store.load());
    } on PluginFailure {
      // The offline reader remains usable. Opening Plugins retries the load
      // and exposes any persistent storage error with a recovery action.
    }
  }

  void accept(PluginLibrary value) {
    if (_disposed || (_library?.revision ?? -1) >= value.revision) return;
    _library = value;
    _enabled = List.unmodifiable(
      value.installed.where((p) => p.enabled).map(_EnabledPlugin.new),
    );
    notifyListeners();
  }

  ColorScheme? theme(String? key, Brightness brightness) {
    if (key == null || key.isEmpty) return null;
    for (final plugin in enabled) {
      if (plugin.selectionKey == key) {
        return brightness == Brightness.dark ? plugin.dark : plugin.light;
      }
    }
    return null;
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
  final Future<void> Function(BuildContext context, String sourceId)? openSource;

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
