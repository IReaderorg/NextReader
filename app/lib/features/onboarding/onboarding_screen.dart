import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../design/theme.dart';
import '../../l10n/app_strings.dart';
import '../../settings.dart';
import '../more/presentation/info_pages.dart';
import '../preferences/presentation/reader_controls.dart' show savePreference;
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
  late final _flow = Onboarding(widget.repository);
  String? _error;

  void _move(void Function() action) {
    if (_flow.busy) return;
    setState(() {
      _error = null;
      action();
    });
  }

  Future<void> _run(
    Future<bool> Function() action,
    String failure, {
    bool finalStep = false,
  }) async {
    if (_flow.busy) return;
    final pending = action();
    setState(() => _error = null);
    bool changed;
    try {
      changed = await pending;
    } catch (_) {
      if (mounted) setState(() => _error = failure);
      return;
    }
    if (!mounted) return;
    if (finalStep && changed) {
      widget.onComplete();
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: _flow.step == SetupStep.welcome && !_flow.busy,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _move(_flow.back);
    },
    child: switch (_flow.step) {
      SetupStep.welcome => _welcome(context),
      SetupStep.storage => _storage(context),
      SetupStep.privacy => _privacy(context),
    },
  );

  Widget _welcome(BuildContext context) {
    final strings = context.l10n;
    final settings = widget.settings;
    final tag = AppStrings.localeFor(settings.languageTag) ?? strings.locale;
    return SetupFrame(
      step: _flow.step,
      title: strings.welcomeTo('NextReader'),
      subtitle: strings.welcomeSubtitle,
      symbol: const BrandMark(size: 120),
      content: SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.language_rounded,
            title: strings.appLanguage,
            subtitle: strings.languageName(tag.toLanguageTag()),
            onTap: () => showLanguagePicker(
              context,
              selected: settings.languageTag,
              onSelected: (tag) => savePreference(
                context,
                () => settings.update(languageTag: tag),
              ),
            ),
          ),
        ],
      ),
      actions: [
        FilledButton(
          onPressed: () => _move(_flow.start),
          child: Text(strings.getStarted, textAlign: TextAlign.center),
        ),
        TextButton.icon(
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => const QuickStartTutorialPage()),
          ),
          icon: const Icon(Icons.explore_outlined, size: 18),
          label: const Text('Quick-Start Guide', textAlign: TextAlign.center),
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
      title: strings.storageSetup,
      subtitle: canChoose
          ? 'Choose a folder for local backups or use app storage. Your books and reading progress stay in private app storage.'
          : 'Your books and reading progress stay in private app storage.',
      symbol: _icon(context, Icons.folder_open_rounded),
      content: selected ? _folder(context) : null,
      error: _error,
      actions: [
        if (selected)
          _button(strings.continueAction, () => _move(_flow.keepFolder)),
        if (canChoose)
          _button(
            strings.selectFolder,
            () => _run(
              _flow.chooseFolder,
              'Could not access that folder. Try another folder or use app storage.',
            ),
            secondary: selected,
          ),
        _button(
          canChoose ? strings.useAppStorage : strings.continueAction,
          () => _run(
            _flow.useAppStorage,
            'Could not save your storage choice. Please try again.',
          ),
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
      title: strings.cloudCommunity,
      subtitle: available ? strings.optional : strings.offlineMode,
      symbol: _icon(
        context,
        available ? Icons.cloud_outlined : Icons.cloud_off_outlined,
      ),
      error: _error,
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
                    onChanged: _flow.busy
                        ? null
                        : (value) => _move(() => _flow.cloudSync = value),
                  ),
                if (repository.canShareTranslations)
                  SwitchListTile.adaptive(
                    title: Text(strings.shareAiTranslations),
                    subtitle: Text(strings.helpOthersBySharingYourTranslations),
                    value: _flow.shareTranslations,
                    onChanged: _flow.busy
                        ? null
                        : (value) =>
                              _move(() => _flow.shareTranslations = value),
                  ),
              ],
            )
          else
            Text(
              'No account is needed. Setup won’t upload your reading history or translations.',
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
          () => _run(
            _flow.finish,
            'Could not save your setup. Please try again.',
            finalStep: true,
          ),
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
        subtitle: Text(
          _flow.folder!,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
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
    onPressed: _flow.busy ? null : () => _move(_flow.back),
    child: Text(strings.back, textAlign: TextAlign.center),
  );

  Widget _button(String label, VoidCallback action, {bool secondary = false}) {
    final onPressed = _flow.busy ? null : action;
    final text = Text(
      _flow.busy && !secondary ? context.l10n.loading : label,
      textAlign: TextAlign.center,
    );
    return secondary
        ? OutlinedButton(onPressed: onPressed, child: text)
        : FilledButton(onPressed: onPressed, child: text);
  }
}
