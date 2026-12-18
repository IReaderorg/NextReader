import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';

/// Full IReader-style About screen with version details, Changelog, Help/FAQ,
/// and Open-Source Licenses.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  static const appVersion = '0.1.0';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('About NextReader')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                Material(
                  color: colors.surfaceContainerLow,
                  borderRadius: Space.card,
                  child: Padding(
                    padding: const EdgeInsets.all(Space.xl),
                    child: Column(
                      children: [
                        const BrandMark(size: 64),
                        const SizedBox(height: Space.md),
                        Text(
                          'NextReader',
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Version $appVersion · Flutter & Rust',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: Space.md),
                        Text(
                          'Novel and ebook reader built on IReader design with a pure-Rust SQLite and WebAssembly source engine.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: Space.lg),
                SettingsGroup(
                  children: [
                    ActionTile(
                      icon: Icons.new_releases_outlined,
                      title: 'Changelog',
                      subtitle: 'Recent migration milestones and improvements',
                      onTap: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => const ChangelogPage(),
                        ),
                      ),
                    ),
                    ActionTile(
                      icon: Icons.help_outline_rounded,
                      title: 'Help & FAQ',
                      subtitle: 'WASM sources, backups, translation and speech',
                      onTap: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(builder: (_) => const HelpPage()),
                      ),
                    ),
                    ActionTile(
                      icon: Icons.description_outlined,
                      title: 'Open-source licenses',
                      subtitle: 'Flutter, Rust, Roboto, Lora and Iris UI Kit',
                      onTap: () => showLicensePage(
                        context: context,
                        applicationName: 'NextReader',
                        applicationVersion: appVersion,
                        applicationIcon: const BrandMark(size: 48),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ChangelogPage extends StatelessWidget {
  const ChangelogPage({super.key});

  static const _entries =
      <({String version, String title, List<String> items})>[
        (
          version: '0.1.0',
          title: 'IReader Migration Preview',
          items: [
            'Pure-Rust SQLite library with automatic smart categories, filters, search, and multi-select actions.',
            'External Rust WebAssembly (.wasm ABI v1) source engine with repository installer, per-source settings, Source Comparison, and native WebView2 verification.',
            'Book Detail Chapter Health scanner with copyable reports and one-tap broken-chapter re-download.',
            'Translation suite with Content Filters (literal & regex), Glossary, Text Replacements, LibreTranslate / OpenAI-compatible / DeepL engines, saved chapter translations, and batch background queue.',
            'Listening Player with Android foreground service, Windows synthesis, and Browser Web Speech API support.',
            'Reading Hub with daily/weekly/monthly goals, streak calendar, Reading Badges, and styled Local Quotes & Quote Editor.',
            'Native Windows DPAPI vault (zero C++ ATL prerequisite), Argon2id App Lock, Adult Content Lock, and portable .nrb + legacy IReader backup restore.',
          ],
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Changelog')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                for (final entry in _entries)
                  Material(
                    color: colors.surfaceContainerLow,
                    borderRadius: Space.card,
                    child: Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.primaryContainer,
                                  borderRadius: Space.pill,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  child: Text(
                                    'v${entry.version}',
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: colors.onPrimaryContainer,
                                        ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: Space.sm),
                              Expanded(
                                child: Text(
                                  entry.title,
                                  style: theme.textTheme.titleMedium,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: Space.md),
                          for (final item in entry.items)
                            Padding(
                              padding: const EdgeInsets.only(bottom: Space.sm),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('•  '),
                                  Expanded(child: Text(item)),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  static const _topics = <({String question, String answer})>[
    (
      question: 'How do I add novel sources?',
      answer: 'NextReader ships with zero built-in sources. Open Sources → Extensions to add an external HTTPS repository URL (index.json) or install a compiled Rust .wasm source file directly. Review its SHA-256 digest and approved origins before installing.',
    ),
    (
      question: 'What happens when a site requires browser verification?',
      answer: 'When a WASM source hits Cloudflare or a JavaScript check, NextReader opens a native verification window (WebView2 on Windows, WebView on Android) so you can complete the check yourself. Verified cookies are stored only for that source.',
    ),
    (
      question: 'How do I migrate my existing IReader library?',
      answer: 'Open More → Backup and restore → Restore backup and select your IReader backup file or NextReader .nrb archive. Inspect the preview summary before applying. Legacy books are imported offline without executing legacy plugins.',
    ),
    (
      question: 'How do Content Filters, Glossary, and Translation work?',
      answer: 'Open More → Text & translation to add Content Filters (strip watermark/ad lines via text or regex), Text Replacements, and Glossary terms. Choose LibreTranslate, an OpenAI-compatible API, or DeepL; chapters are only sent after explicit confirmation and API keys are never persisted.',
    ),
    (
      question: 'How does the Listening Player (TTS) work?',
      answer: 'Tap the headphones icon in the Reader to open the full Listening Player. Android and Windows use native system synthesis, and the web UI uses your browser’s Web Speech API with voice selection, rate/pitch, sleep timer, and automatic chapter transitions.',
    ),
    (
      question: 'Where are my secrets and library stored on Windows?',
      answer: 'Your library, backups, preferences, and saved translations live under your NextReader data directory. App Lock hashes and tracker tokens are encrypted with Windows DPAPI scoped to your Windows user account.',
    ),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Help & FAQ')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(Space.page),
            children: [
              SettingsGroup(
                children: [
                  for (final topic in _topics)
                    ExpansionTile(
                      title: Text(topic.question),
                      childrenPadding: const EdgeInsets.fromLTRB(
                        Space.lg,
                        0,
                        Space.lg,
                        Space.md,
                      ),
                      expandedAlignment: Alignment.centerLeft,
                      children: [Text(topic.answer)],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
