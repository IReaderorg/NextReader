import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/translation_keys.dart';
import '../domain/translation_settings.dart';

/// Keep credential entry and transport warnings consistent across approvals.
/// Automatically pre-fills the saved API key for the active provider when present.
class TranslationCredentials extends StatefulWidget {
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
  State<TranslationCredentials> createState() => _TranslationCredentialsState();
}

class _TranslationCredentialsState extends State<TranslationCredentials> {
  bool _obscure = true;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_prefill());
  }

  @override
  void didUpdateWidget(TranslationCredentials oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.server.provider != widget.server.provider ||
        oldWidget.server.endpoint != widget.server.endpoint) {
      unawaited(_prefill());
    }
  }

  Future<void> _prefill() async {
    if (kIsWeb) return;
    final provider = widget.server.provider;
    if (provider.onDevice ||
        provider == TranslationProviderKind.googleTranslate) {
      return;
    }
    if (widget.controller.text.trim().isNotEmpty) return;
    final seq = ++_loadSeq;
    final saved = await TranslationKeys.load(provider);
    if (!mounted || seq != _loadSeq) return;
    if (saved != null &&
        saved.isNotEmpty &&
        widget.controller.text.trim().isEmpty) {
      widget.controller.text = saved;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final provider = widget.server.provider;
    if (provider.onDevice) {
      return Text(
        provider == TranslationProviderKind.geminiNano
            ? s.deviceNanoManage
            : s.deviceManageHint,
      );
    }
    if (provider.showLocalNetworkWarning(widget.server.endpoint)) {
      return Text(s.tuningOllamaHttp);
    }
    if (provider == TranslationProviderKind.googleTranslate) {
      return Text(s.providerGoogleHint);
    }
    if (kIsWeb) return Text(s.providerNativeKeys);
    return TextField(
      key: widget.fieldKey,
      controller: widget.controller,
      enabled: widget.enabled,
      obscureText: _obscure,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: null,
      maxLength: 512,
      decoration: InputDecoration(
        labelText: provider.requiresKey ? s.modelsKey : s.translationApiKey,
        helperText: widget.helperText,
        helperMaxLines: 4,
        counterText: '',
        suffixIcon: IconButton(
          tooltip: _obscure ? s.translationApiKey : s.hide,
          icon: Icon(
            _obscure
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
          onPressed: widget.enabled
              ? () => setState(() => _obscure = !_obscure)
              : null,
        ),
      ),
    );
  }
}
