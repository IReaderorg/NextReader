import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/translation_settings.dart';

/// Keep credential entry and transport warnings consistent across approvals.
class TranslationCredentials extends StatelessWidget {
  const TranslationCredentials({
    super.key,
    required this.server,
    required this.controller,
    this.enabled = true,
    this.fieldKey,
    this.helperText,
  });

  final TranslationServer server;
  final TextEditingController controller;
  final bool enabled;
  final Key? fieldKey;
  final String? helperText;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final provider = server.provider;
    if (provider.onDevice) {
      return Text(
        provider == TranslationProviderKind.geminiNano
            ? s.deviceNanoManage
            : s.deviceManageHint,
      );
    }
    if (provider.showLocalNetworkWarning(server.endpoint)) {
      return Text(s.tuningOllamaHttp);
    }
    if (provider == TranslationProviderKind.googleTranslate) {
      return Text(s.providerGoogleHint);
    }
    if (kIsWeb) return Text(s.providerNativeKeys);
    return TextField(
      key: fieldKey,
      controller: controller,
      enabled: enabled,
      obscureText: true,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: null,
      maxLength: 512,
      decoration: InputDecoration(
        labelText: provider.requiresKey ? s.modelsKey : s.translationApiKey,
        helperText: helperText,
        helperMaxLines: 4,
        counterText: '',
      ),
    );
  }
}
