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
    this.focusNode,
    this.nextFocus,
    this.onSubmit,
    this.label,
  });
  final SecretKind kind;
  final TextEditingController controller;
  final String? label;
  final bool confirm;
  final bool current;
  final bool enabled;
  final FocusNode? focusNode;
  final FocusNode? nextFocus;
  final VoidCallback? onSubmit;

  @override
  State<SecretEntry> createState() => _SecretEntryState();
}

class _SecretEntryState extends State<SecretEntry> with WidgetsBindingObserver {
  bool _hidden = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(SecretEntry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        oldWidget.controller != widget.controller ||
        widget.controller.text.isEmpty) {
      _hidden = true;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      widget.controller.clear();
    }
    if (state != AppLifecycleState.resumed && !_hidden) {
      setState(() => _hidden = true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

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
      focusNode: widget.focusNode,
      enabled: widget.enabled,
      keyboardType: pin ? TextInputType.number : TextInputType.visiblePassword,
      textInputAction: widget.onSubmit == null
          ? TextInputAction.next
          : TextInputAction.done,
      textDirection: pin ? TextDirection.ltr : null,
      onEditingComplete: widget.enabled && widget.nextFocus != null
          ? () => widget.nextFocus!.requestFocus()
          : null,
      onSubmitted: widget.enabled && widget.onSubmit != null
          ? (_) => widget.onSubmit?.call()
          : null,
      obscureText: _hidden,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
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
        labelText: widget.label ?? label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          tooltip: pin
              ? (_hidden ? l.safeShowPin : l.safeHidePin)
              : (_hidden ? l.safeShowPassword : l.safeHidePassword),
          onPressed: widget.enabled
              ? () => setState(() => _hidden = !_hidden)
              : null,
          icon: Icon(
            _hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
          ),
        ),
      ),
    );
  }
}
