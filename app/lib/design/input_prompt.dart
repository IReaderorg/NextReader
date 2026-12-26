import 'package:nextreader/design/motion.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'theme.dart';

final class PromptField {
  const PromptField(
    this.key,
    this.label, {
    this.secret = false,
    this.initial = '',
    this.lines = 1,
    this.hint,
    this.keyboardType,
  }) : assert(!secret || lines == 1);

  final String key;
  final String label;
  final bool secret;
  final String initial;
  final int lines;
  final String? hint;
  final TextInputType? keyboardType;
}

/// Optionally submit before dismissal so a rejected edit stays available.
/// The fields own their controllers and dispose them with the dialog.
Future<List<String>?> showInputPrompt(
  BuildContext context, {
  required String title,
  required String action,
  required List<PromptField> fields,
  String? hint,
  Future<void> Function(List<String>)? submit,
  String Function(AppStrings, Object)? errorText,
  ValueChanged<ModalRoute<dynamic>>? onRoute,
}) {
  assert(submit == null || errorText != null);
  final values = [for (final field in fields) field.initial];
  var sending = false;
  String? error;

  return showDialog<List<String>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        final route = ModalRoute.of<List<String>>(ctx)!;
        onRoute?.call(route);
        Future<void> accept() async {
          if (sending || !route.isCurrent) return;
          if (submit != null) {
            update(() {
              sending = true;
              error = null;
            });
            try {
              await submit(List.unmodifiable(values));
            } catch (failure) {
              if (!ctx.mounted) return;
              update(() {
                sending = false;
                error = errorText!(ctx.l10n, failure);
              });
              return;
            }
          }
          if (!ctx.mounted || !route.isActive) return;
          final navigator = Navigator.of(ctx);
          if (route.isCurrent) {
            navigator.pop(values);
          } else {
            // A lock or another dialog can cover this prompt during a write.
            navigator.removeRoute(route, values);
          }
        }

        return PopScope(
          canPop: !sending,
          child: AlertDialog(
            title: Text(title),
            scrollable: true,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hint != null) Text(hint),
                for (final (index, field) in fields.indexed)
                  Padding(
                    padding: const EdgeInsets.only(top: Space.sm),
                    child: TextFormField(
                      key: ValueKey(field.key),
                      initialValue: field.initial,
                      maxLines: field.lines,
                      readOnly: sending,
                      obscureText: field.secret,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: field.keyboardType,
                      textDirection: field.secret ? TextDirection.ltr : null,
                      textInputAction: field.lines > 1
                          ? TextInputAction.newline
                          : index == fields.length - 1
                          ? TextInputAction.done
                          : TextInputAction.next,
                      onChanged: (value) => values[index] = value,
                      decoration: InputDecoration(
                        labelText: field.label,
                        hintText: field.hint,
                        floatingLabelBehavior: field.hint == null
                            ? null
                            : FloatingLabelBehavior.always,
                      ),
                    ),
                  ),
                if (error != null)
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.only(top: Space.sm),
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: sending ? null : () => Navigator.pop(ctx),
                child: Text(ctx.l10n.cancel),
              ),
              FilledButton(
                onPressed: sending ? null : accept,
                child: sending
                    ? const SizedBox.square(
                        dimension: 20,
                        child: LoadingSpinner(strokeWidth: 2),
                      )
                    : Text(action),
              ),
            ],
          ),
        );
      },
    ),
  );
}
