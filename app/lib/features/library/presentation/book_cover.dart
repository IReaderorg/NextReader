import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../domain/library.dart';

/// Shared by library, resume, history, and book details.
class BookCover extends StatefulWidget {
  const BookCover({
    super.key,
    required this.book,
    required this.library,
    required this.width,
  });
  final Book book;
  final LibraryRepository library;
  final double width;

  @override
  State<BookCover> createState() => _BookCoverState();
}

class _BookCoverState extends State<BookCover> {
  Future<Uint8List?>? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(BookCover old) {
    super.didUpdateWidget(old);
    if (old.book.id != widget.book.id ||
        old.book.hasCover != widget.book.hasCover ||
        old.library != widget.library) {
      _load();
    }
  }

  void _load() {
    _bytes = widget.book.hasCover ? widget.library.cover(widget.book.id) : null;
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width;
    final fallback = _ClothCover(book: widget.book);
    return ExcludeSemantics(
      child: Container(
        width: w,
        height: w * 1.44,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular((w * .06).clamp(4, 12)),
        ),
        child: _bytes == null
            ? fallback
            : FutureBuilder<Uint8List?>(
                future: _bytes,
                builder: (context, snapshot) {
                  final bytes = snapshot.data;
                  if (bytes == null ||
                      snapshot.connectionState != ConnectionState.done) {
                    return fallback;
                  }
                  return Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    cacheWidth: (w * MediaQuery.devicePixelRatioOf(context))
                        .ceil()
                        .clamp(1, 720),
                    errorBuilder: (_, _, _) => fallback,
                  );
                },
              ),
      ),
    );
  }
}

/// A typographic jacket when the file does not contain cover art.
class _ClothCover extends StatelessWidget {
  const _ClothCover({required this.book});
  final Book book;

  static const inks = [
    0xff234c43,
    0xff783e38,
    0xff3b4d68,
    0xff67445a,
    0xff5c5035,
    0xff3e3959,
  ];

  @override
  Widget build(BuildContext context) {
    final key = book.title.codeUnits.fold(0, (sum, unit) => sum + unit);
    const paper = Color(0xfffff1ce);
    return ColoredBox(
      color: Color(inks[key % inks.length]),
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: 160,
          height: 230,
          child: Stack(
            children: [
              const PositionedDirectional(
                start: 9,
                top: 0,
                bottom: 0,
                child: VerticalDivider(width: 1, color: Color(0x44fff1ce)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 14, 14),
                child: Column(
                  children: [
                    const SizedBox(
                      width: 26,
                      child: Divider(color: paper, thickness: 2),
                    ),
                    const Spacer(),
                    Text(
                      book.title,
                      textScaler: TextScaler.noScaling,
                      textAlign: TextAlign.center,
                      maxLines: 5,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'Lora',
                        fontSize: 21,
                        height: 1.16,
                        color: paper,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      book.author,
                      textScaler: TextScaler.noScaling,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        letterSpacing: .65,
                        color: paper,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
