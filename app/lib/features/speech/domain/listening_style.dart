import '../../reader/domain/reader_options.dart';

/// The listening screen starts with IReader’s own typography and colour
/// defaults. Only explicit colour overrides replace the reader’s paper.
final class ListeningStyle {
  const ListeningStyle({
    this.custom = false,
    this.background = 0xff1e1e1e,
    this.current = 0xffffffff,
    this.mark = 0,
    this.other = 0xff808080,
    this.size = 18,
    this.alignment = ProseAlignment.left,
  });

  final bool custom;
  final int background, current, mark, other;
  final int size;
  final ProseAlignment alignment;

  ListeningStyle copyWith({
    bool? custom,
    int? background,
    int? current,
    int? mark,
    int? other,
    int? size,
    ProseAlignment? alignment,
  }) => ListeningStyle(
    custom: custom ?? this.custom,
    background: background ?? this.background,
    current: current ?? this.current,
    mark: mark ?? this.mark,
    other: other ?? this.other,
    size: (size ?? this.size).clamp(14, 36),
    alignment: alignment ?? this.alignment,
  );
}
