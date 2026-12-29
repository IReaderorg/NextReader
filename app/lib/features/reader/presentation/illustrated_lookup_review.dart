part of 'source_illustrated_action.dart';

class _IllustratedLookupProgress extends StatelessWidget {
  const _IllustratedLookupProgress({
    required this.label,
    required this.onCancel,
  });

  final String label;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(Space.page),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const LoadingSpinner.page(),
          const SizedBox(height: Space.lg),
          Semantics(
            liveRegion: true,
            child: Text(label, textAlign: TextAlign.center),
          ),
          const SizedBox(height: Space.md),
          OutlinedButton(onPressed: onCancel, child: Text(context.l10n.cancel)),
        ],
      ),
    ),
  );
}
