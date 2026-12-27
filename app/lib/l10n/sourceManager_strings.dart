part of 'app_strings.dart';

extension SourceManagerStrings on AppStrings {
  String sourceManagerActions(String name) =>
      _text('sourceManager.actions', 'Manage {0}', [name]);
  String get sourceManagerInstalling =>
      _text('sourceManager.installing', 'Installing source…');
  String get sourceManagerUpdating =>
      _text('sourceManager.updating', 'Updating source…');
  String sourceManagerUpdatingStep(int position, int total) => _text(
    'sourceManager.updatingStep',
    'Updating source {0} of {1}…',
    [formatNumber(position), formatNumber(total)],
  );
  String get sourceManagerReloading =>
      _text('sourceManager.reloading', 'Reloading installed sources…');
  String get sourceManagerRefreshing =>
      _text('sourceManager.refreshing', 'Refreshing repositories…');
  String get sourceManagerInspecting =>
      _text('sourceManager.inspecting', 'Inspecting package…');
}
