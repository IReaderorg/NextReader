part of '../../../settings.dart';

/// These names are persisted display preferences, never catalog identifiers.
enum LibraryMode { universal, novels, manga, movies, series, audio }

enum LibraryAspect {
  automatic(null),
  portrait(3 / 2),
  square(1),
  wide(9 / 16);

  const LibraryAspect(this.heightPerWidth);
  final double? heightPerWidth;
}

/// A null layout follows the existing library display controls, including
/// automatic column counts and the separate landscape setting.
final class LibraryStyle {
  const LibraryStyle({
    this.layout,
    this.columns = ReadingPreferences.defaultPortraitColumns,
    this.landscapeColumns = ReadingPreferences.defaultLandscapeColumns,
    this.aspect = LibraryAspect.automatic,
    this.metadata = true,
    this.progress = true,
    this.source = true,
    this.resume = true,
  });

  final ShelfLayout? layout;
  final int columns, landscapeColumns;
  final LibraryAspect aspect;
  final bool metadata, progress, source, resume;

  double? ratioFor(LibraryMode mode) =>
      aspect.heightPerWidth ??
      switch (mode) {
        LibraryMode.audio => 1.0,
        LibraryMode.series => 9 / 16,
        LibraryMode.manga || LibraryMode.movies => 3 / 2,
        LibraryMode.universal || LibraryMode.novels => null,
      };

  int columnsFor(ReadingPreferences settings, Orientation orientation) =>
      layout == null
      ? settings.columnsFor(orientation)
      : orientation == Orientation.landscape
      ? landscapeColumns
      : columns;

  LibraryStyle copyWith({
    ShelfLayout? layout,
    bool inherit = false,
    int? columns,
    int? landscapeColumns,
    LibraryAspect? aspect,
    bool? metadata,
    bool? progress,
    bool? source,
    bool? resume,
  }) => LibraryStyle(
    layout: inherit ? null : layout ?? this.layout,
    columns: columns ?? this.columns,
    landscapeColumns: landscapeColumns ?? this.landscapeColumns,
    aspect: aspect ?? this.aspect,
    metadata: metadata ?? this.metadata,
    progress: progress ?? this.progress,
    source: source ?? this.source,
    resume: resume ?? this.resume,
  );

  Map<String, Object?> _record() => {
    if (layout != null) 'layout': layout!.name,
    'columns': columns,
    'landscape': landscapeColumns,
    'aspect': aspect.name,
    'metadata': metadata,
    'progress': progress,
    'source': source,
    'resume': resume,
  };

  static LibraryStyle _restore(Map<String, Object?> map) {
    int count(String key, int fallback) => switch (map[key]) {
      final int n when n >= 0 && n <= 8 => n,
      _ => fallback,
    };
    return LibraryStyle(
      layout: ShelfLayout.values.asNameMap()[map['layout']],
      columns: count('columns', ReadingPreferences.defaultPortraitColumns),
      landscapeColumns: count(
        'landscape',
        ReadingPreferences.defaultLandscapeColumns,
      ),
      aspect:
          LibraryAspect.values.asNameMap()[map['aspect']] ??
          LibraryAspect.automatic,
      metadata: map['metadata'] != false,
      progress: map['progress'] != false,
      source: map['source'] != false,
      resume: map['resume'] != false,
    );
  }
}

/// One atomic opt-in record. Toggling a tab never discards its presentation.
final class LibraryModes {
  LibraryModes({
    this.enabled = false,
    this.initial = LibraryMode.universal,
    Iterable<LibraryMode> visible = LibraryMode.values,
    Map<LibraryMode, LibraryStyle> styles = const {},
  }) : visible = Set.unmodifiable({...visible, initial}),
       _styles = Map.unmodifiable(styles);

  final bool enabled;
  final LibraryMode initial;
  final Set<LibraryMode> visible;
  final Map<LibraryMode, LibraryStyle> _styles;

  LibraryStyle style(LibraryMode mode) => _styles[mode] ?? const LibraryStyle();

  LibraryModes copyWith({
    bool? enabled,
    LibraryMode? initial,
    Set<LibraryMode>? visible,
    Map<LibraryMode, LibraryStyle>? styles,
  }) => LibraryModes(
    enabled: enabled ?? this.enabled,
    initial: initial ?? this.initial,
    visible: visible ?? this.visible,
    styles: {..._styles, ...?styles},
  );

  Map<String, Object?> _record() => {
    'enabled': enabled,
    'initial': initial.name,
    'visible': [for (final mode in visible) mode.name],
    'styles': {
      for (final entry in _styles.entries)
        entry.key.name: entry.value._record(),
    },
  };
}
