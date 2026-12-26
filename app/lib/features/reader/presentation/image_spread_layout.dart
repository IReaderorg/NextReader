part of 'image_viewer.dart';

/// Logical page order stays the same in both reading directions.
final class _WideSpreads {
  const _WideSpreads._(this._starts);

  // The final entry is the exclusive end of the last spread.
  final List<int> _starts;

  static _WideSpreads? build(ChapterIllustrations pictures, bool cover) {
    final pages = pictures.images.items;
    final starts = <int>[];
    var pending = false;
    for (var page = 0; page < pages.length; page++) {
      final item = pages[page];
      if (item.width <= 0 || item.height <= 0) return null;
      final single =
          (cover && page == 0) || item.width * 100 >= item.height * 115;
      if (single || !pending) starts.add(page);
      pending = !single && !pending;
    }
    starts.add(pages.length);
    return _WideSpreads._(starts);
  }

  int spread(int page) {
    var low = 0;
    var high = _starts.length - 1;
    while (high - low > 1) {
      final middle = (low + high) ~/ 2;
      if (_starts[middle] <= page) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return low;
  }

  int first(int spread) => _starts[spread];
  int last(int spread) => _starts[spread + 1] - 1;
}
