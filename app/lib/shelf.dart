import 'package:material_ui/material_ui.dart';

import 'artwork.dart';
import 'library.dart';
import 'reader.dart';

class Shelf extends StatefulWidget {
  const Shelf({super.key, required this.library});
  final Library library;

  @override
  State<Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<Shelf> {
  late Future<List<Book>> _books = widget.library.books();

  void _open(Book book) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Reader(book: book, library: widget.library),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 48),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Image.asset(
                        'assets/mark.png',
                        width: 30,
                        height: 30,
                        color: colors.primary,
                        excludeFromSemantics: true,
                      ),
                      const SizedBox(width: 10),
                      const Flexible(
                        child: Text(
                          'NextReader',
                          style: TextStyle(
                            fontFamily: 'Lora',
                            fontSize: 23,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.8,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  FutureBuilder<List<Book>>(
                    future: _books,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Column(
                          children: [
                            const Text('Couldn’t open your library.'),
                            TextButton(
                              onPressed: () => setState(
                                () => _books = widget.library.books(),
                              ),
                              child: const Text('Try again'),
                            ),
                          ],
                        );
                      }
                      final books = snapshot.data;
                      if (books == null) return const LinearProgressIndicator();
                      if (books.isEmpty) {
                        return const Text('Your library is empty.');
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _Featured(
                            book: books.first,
                            onOpen: () => _open(books.first),
                          ),
                          if (books.length > 1) ...[
                            const SizedBox(height: 32),
                            const Text(
                              'More short reads',
                              style: TextStyle(
                                fontFamily: 'Lora',
                                fontSize: 24,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 12),
                            LayoutBuilder(
                              builder: (context, box) {
                                final columns =
                                    box.maxWidth >= 720 &&
                                    MediaQuery.textScalerOf(context)
                                            .scale(18) <=
                                        25;
                                return Wrap(
                                  spacing: 24,
                                  runSpacing: 4,
                                  children: [
                                    for (final book in books.skip(1))
                                      SizedBox(
                                        width: columns
                                            ? (box.maxWidth - 24) / 2
                                            : box.maxWidth,
                                        child: _StoryRow(
                                          book: book,
                                          onOpen: () => _open(book),
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Featured extends StatelessWidget {
  const _Featured({required this.book, required this.onOpen});
  final Book book;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide =
          box.maxWidth > 640 && MediaQuery.textScalerOf(context).scale(20) < 28;
      return ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(
                color: const Color(0xff102f33),
                child: Align(
                  alignment: Alignment.topRight,
                  child: SizedBox(
                    width: wide ? box.maxWidth * .63 : box.maxWidth,
                    height: wide ? double.infinity : 190,
                    child: const CustomPaint(painter: FerryArt()),
                  ),
                ),
              ),
            ),
            if (wide)
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xff102f33), Color(0x00102f33)],
                      stops: [.38, .66],
                    ),
                  ),
                ),
              ),
            Padding(
              padding: wide
                  ? EdgeInsets.fromLTRB(48, 48, box.maxWidth * .47, 48)
                  : const EdgeInsets.fromLTRB(22, 210, 22, 24),
              child: SizedBox(
                width: double.infinity,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'FEATURED STORY',
                      style: TextStyle(
                        color: Color(0xffaadcd2),
                        fontWeight: FontWeight.w600,
                        fontSize: 11,
                        letterSpacing: 2.2,
                      ),
                    ),
                    const SizedBox(height: 12),
                    GestureDetector(
                      onTap: onOpen,
                      child: Text(
                        book.title,
                        style: TextStyle(
                          color: const Color(0xfffff7e4),
                          fontFamily: 'Lora',
                          fontSize: wide ? 48 : 32,
                          height: 1.14,
                          letterSpacing: -1,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      book.author,
                      style: const TextStyle(
                        color: Color(0xffd0dfdb),
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 28),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        foregroundColor: const Color(0xff15362e),
                        backgroundColor: const Color(0xfffff1ce),
                        minimumSize: const Size(0, 48),
                      ),
                      onPressed: onOpen,
                      icon: const Icon(Icons.menu_book_rounded, size: 19),
                      label: const Text('Read story'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _StoryRow extends StatelessWidget {
  const _StoryRow({required this.book, required this.onOpen});
  final Book book;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onOpen,
    borderRadius: BorderRadius.circular(12),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: CustomPaint(
              size: const Size(70, 96),
              painter: CoverArt(orchard: book.id == 'orchard'),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  book.title,
                  style: const TextStyle(
                    fontFamily: 'Lora',
                    fontSize: 20,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  book.author,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right_rounded),
        ],
      ),
    ),
  );
}
