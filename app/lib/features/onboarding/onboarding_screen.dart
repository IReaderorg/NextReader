import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../design/theme.dart';
import '../../l10n/app_strings.dart';
import '../../settings.dart';
import '../more/presentation/info_pages.dart';
import '../security/security_controller.dart';
import 'domain/onboarding.dart';
import 'presentation/setup_frame.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.settings,
    required this.repository,
    required this.onComplete,
  });
  final ReadingPreferences settings;
  final OnboardingRepository repository;
  final VoidCallback onComplete;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  late Onboarding _flow = Onboarding(widget.repository);
  SecurityController? _owner;
  bool _pending = false;
  String Function(AppStrings)? _error;

  bool get _busy => _pending || _flow.busy;
  bool get _blocked => _busy || (_owner?.sealed ?? false);

  void _reset() {
    _flow = Onboarding(widget.repository);
    _error = null;
    _pending = false;
  }

  @override
  void didUpdateWidget(OnboardingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.repository, oldWidget.repository) ||
        !identical(widget.settings, oldWidget.settings)) {
      _reset();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    // The native folder picker can background this same session.
    if (!identical(owner, _owner)) {
      _owner = owner;
      _reset();
    }
  }

  void _move(void Function() action) {
    if (_blocked) return;
    setState(() {
      _error = null;
      action();
    });
  }

  Future<void> _run(
    Future<bool> Function() action,
    String Function(AppStrings) failure, {
    bool finalStep = false,
  }) async {
    if (_blocked) return;
    final flow = _flow;
    setState(() {
      _pending = true;
      _error = null;
    });
    bool changed;
    try {
      changed = await action();
    } catch (_) {
      if (!mounted || !identical(_flow, flow)) return;
      setState(() {
        _pending = false;
        _error = failure;
      });
      return;
    }
    if (!mounted || !identical(_flow, flow)) return;
    if (finalStep && changed) {
      widget.onComplete();
      return;
    }
    setState(() => _pending = false);
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: _flow.step == SetupStep.welcome && !_blocked,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _flow.step != SetupStep.welcome) _move(_flow.back);
    },
    child: CallbackShortcuts(
      bindings: {
        if (_flow.step != SetupStep.welcome)
          const SingleActivator(
            LogicalKeyboardKey.escape,
            includeRepeats: false,
          ): () =>
              _move(_flow.back),
      },
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: switch (_flow.step) {
          SetupStep.welcome => _welcome(context),
          SetupStep.storage => _storage(context),
          SetupStep.privacy => _privacy(context),
        },
      ),
    ),
  );

  Widget _welcome(BuildContext context) {
    final strings = context.l10n;
    final flow = _flow;
    final settings = widget.settings;
    final tag = AppStrings.localeFor(settings.languageTag) ?? strings.locale;
    return SetupFrame(
      step: _flow.step,
      busy: _busy,
      error: _error?.call(strings),
      title: strings.welcomeTo(strings.appHomeTitle),
      subtitle: strings.welcomeSubtitle,
      symbol: const BrandMark(size: 120),
      content: SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.language_rounded,
            title: strings.appLanguage,
            subtitle: strings.languageName(tag.toLanguageTag()),
            onTap: _blocked
                ? null
                : () => showLanguagePicker(
                    context,
                    selected: settings.languageTag,
                    onSelected: (tag) async {
                      if (!mounted || !identical(flow, _flow)) return;
                      await _run(() async {
                        await settings.update(languageTag: tag);
                        return true;
                      }, (s) => s.readerOptionFailed);
                    },
                  ),
          ),
        ],
      ),
      actions: [
        FilledButton(
          onPressed: _blocked ? null : () => _move(_flow.start),
          child: Text(strings.getStarted, textAlign: TextAlign.center),
        ),
        TextButton.icon(
          onPressed: _blocked
              ? null
              : () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => const QuickStartTutorialPage(),
                  ),
                ),
          icon: const Icon(Icons.explore_outlined, size: 18),
          label: Text(strings.optionsGuide, textAlign: TextAlign.center),
        ),
      ],
    );
  }

  Widget _storage(BuildContext context) {
    final strings = context.l10n;
    final canChoose = widget.repository.canChooseFolder;
    final selected = canChoose && _flow.folder != null;
    return SetupFrame(
      step: _flow.step,
      busy: _busy,
      title: strings.storageSetup,
      subtitle: canChoose
          ? strings.setupStorageChoice
          : strings.setupPrivateStorage,
      symbol: _icon(context, Icons.folder_open_rounded),
      content: selected ? _folder(context) : null,
      error: _error?.call(strings),
      actions: [
        if (selected)
          _button(strings.continueAction, () => _move(_flow.keepFolder)),
        if (canChoose)
          _button(
            strings.selectFolder,
            () => _run(_flow.chooseFolder, (s) => s.setupFolderFailed),
            secondary: selected,
          ),
        _button(
          canChoose ? strings.useAppStorage : strings.continueAction,
          () => _run(_flow.useAppStorage, (s) => s.setupStorageFailed),
          secondary: canChoose,
        ),
        _back(strings),
      ],
    );
  }

  Widget _privacy(BuildContext context) {
    final strings = context.l10n;
    final repository = widget.repository;
    final available = repository.canSync || repository.canShareTranslations;
    return SetupFrame(
      step: _flow.step,
      busy: _busy,
      title: strings.cloudCommunity,
      subtitle: available ? strings.optional : strings.offlineMode,
      symbol: _icon(
        context,
        available ? Icons.cloud_outlined : Icons.cloud_off_outlined,
      ),
      error: _error?.call(strings),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (available)
            SettingsGroup(
              children: [
                if (repository.canSync)
                  SwitchListTile.adaptive(
                    title: Text(strings.cloudSync),
                    subtitle: Text(strings.readingProgressSyncAcrossDevices),
                    value: _flow.cloudSync,
                    onChanged: _blocked
                        ? null
                        : (value) => _move(() => _flow.cloudSync = value),
                  ),
                if (repository.canShareTranslations)
                  SwitchListTile.adaptive(
                    title: Text(strings.shareAiTranslations),
                    subtitle: Text(strings.helpOthersBySharingYourTranslations),
                    value: _flow.shareTranslations,
                    onChanged: _blocked
                        ? null
                        : (value) =>
                              _move(() => _flow.shareTranslations = value),
                  ),
              ],
            )
          else
            Text(
              strings.setupOffline,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          if (_flow.folder != null) ...[
            const SizedBox(height: Space.xl),
            _folder(context),
          ],
        ],
      ),
      actions: [
        _button(
          strings.completeSetup,
          () => _run(_flow.finish, (s) => s.setupSaveFailed, finalStep: true),
        ),
        _back(strings),
      ],
    );
  }

  Widget _folder(BuildContext context) => SettingsGroup(
    children: [
      ListTile(
        leading: const Icon(Icons.folder_outlined),
        title: Text(context.l10n.folderSelected),
        subtitle: Text(_flow.folder!),
      ),
    ],
  );

  Widget _icon(BuildContext context, IconData icon) {
    final colors = Theme.of(context).colorScheme;
    return CircleAvatar(
      radius: 50,
      backgroundColor: colors.primaryContainer,
      child: Icon(icon, size: 48, color: colors.onPrimaryContainer),
    );
  }

  Widget _back(AppStrings strings) => TextButton(
    onPressed: _blocked ? null : () => _move(_flow.back),
    child: Text(strings.back, textAlign: TextAlign.center),
  );

  Widget _button(String label, VoidCallback action, {bool secondary = false}) {
    final onPressed = _blocked ? null : action;
    final text = Text(label, textAlign: TextAlign.center);
    return secondary
        ? OutlinedButton(onPressed: onPressed, child: text)
        : FilledButton(onPressed: onPressed, child: text);
  }
}
