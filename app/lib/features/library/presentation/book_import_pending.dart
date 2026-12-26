part of 'book_import_dialog.dart';

class _PendingDocument extends StatelessWidget {
  const _PendingDocument({
    required this.index,
    required this.name,
    required this.included,
    required this.onChanged,
  });

  final int index;
  final String? name;
  final bool included;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final displayName = name;
    return CheckboxListTile(
      controlAffinity: ListTileControlAffinity.leading,
      selected: included,
      value: included,
      title: Text(s.appHomeImportFile(s.formatNumber(index + 1))),
      subtitle: displayName == null || displayName.isEmpty
          ? null
          : Text(displayName),
      onChanged: (value) {
        if (value != null) onChanged(value);
      },
    );
  }
}
