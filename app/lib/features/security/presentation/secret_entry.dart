import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/app_lock.dart';

class SecretEntry extends StatefulWidget {
  const SecretEntry({
    super.key,
    required this.kind,
    required this.controller,
    this.confirm = false,
    this.current = false,
    this.enabled = true,
    this.onSubmit,
  });
  final SecretKind kind;
  final TextEditingController controller;
  final bool confirm;
  final bool current;
  final bool enabled;
  final VoidCallback? onSubmit;

  @override
  State<SecretEntry> createState() => _SecretEntryState();
}

class _SecretEntryState extends State<SecretEntry> {
  bool _hidden = true;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pin = widget.kind == SecretKind.pin;
    final title = pin ? l.pinCode : l.password;
    final label = widget.confirm
        ? (pin ? l.confirmPin : l.confirmPassword)
        : widget.current
        ? (pin ? l.safeCurrentPin : l.safeCurrentPassword)
        : title;
    return TextField(
      controller: widget.controller,
      enabled: widget.enabled,
      keyboardType: pin ? TextInputType.number : TextInputType.visiblePassword,
      textInputAction: widget.onSubmit == null
          ? TextInputAction.next
          : TextInputAction.done,
      textDirection: pin ? TextDirection.ltr : null,
      onSubmitted: widget.onSubmit == null ? null : (_) => widget.onSubmit!(),
      obscureText: _hidden,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      inputFormatters: pin
          ? [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ]
          : [LengthLimitingTextInputFormatter(256)],
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          tooltip: pin
              ? (_hidden ? l.safeShowPin : l.safeHidePin)
              : (_hidden ? l.safeShowPassword : l.safeHidePassword),
          onPressed: () => setState(() => _hidden = !_hidden),
          icon: Icon(
            _hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
          ),
        ),
      ),
    );
  }
}
