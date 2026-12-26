import 'package:material_ui/material_ui.dart';

import 'design/controls.dart';
import 'design/motion.dart';
import 'design/theme.dart';
import 'l10n/app_strings.dart';

class StartupRecovery extends StatefulWidget {
  const StartupRecovery({super.key, required this.retry});
  final Future<Widget?> Function() retry;

  @override
  State<StartupRecovery> createState() => _StartupRecoveryState();
}

class _StartupRecoveryState extends State<StartupRecovery> {
  bool _busy = false;
  Widget? _reader;

  Future<void> _retry() async {
    if (_busy || _reader != null) return;
    setState(() => _busy = true);
    final reader = await widget.retry();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _reader = reader;
    });
  }

  @override
  Widget build(BuildContext context) =>
      _reader ??
      MaterialApp(
        onGenerateTitle: (context) => context.l10n.appHomeTitle,
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        localeListResolutionCallback: AppStrings.resolve,
        debugShowCheckedModeBanner: false,
        theme: ReaderDesign.theme(
          Palette.system,
          MediaQuery.platformBrightnessOf(context),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: SafeArea(
              child: _busy
                  ? const Center(child: LoadingSpinner())
                  : EmptyPanel(
                      title: context.l10n.shelfUnavailable,
                      message: context.l10n.shelfLoadFailed,
                      action: TextButton(
                        onPressed: _retry,
                        child: Text(context.l10n.retry),
                      ),
                    ),
            ),
          ),
        ),
      );
}
