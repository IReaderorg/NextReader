import 'package:material_ui/material_ui.dart';

import 'library.dart';

class Reader extends StatefulWidget {
  const Reader({super.key, required this.book, required this.library});
  final Book book;
  final Library library;

  @override
  State<Reader> createState() => _ReaderState();
}

class _ReaderState extends State<Reader> {
  late Future<String?> _text = widget.library.chapter(widget.book.id);

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    return Scaffold(
      appBar: AppBar(title: const Text('Library')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 710),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 80),
              children: [
                Text(
                  book.title,
                  style: const TextStyle(fontFamily: 'Lora', fontSize: 36),
                ),
                const SizedBox(height: 10),
                Text(
                  book.author,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 36),
                FutureBuilder<String?>(
                  future: _text,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const LinearProgressIndicator();
                    }
                    final text = snapshot.data;
                    if (text == null) {
                      return Column(
                        children: [
                          const Text('This story is unavailable.'),
                          TextButton(
                            onPressed: () => setState(
                              () => _text = widget.library.chapter(book.id),
                            ),
                            child: const Text('Try again'),
                          ),
                        ],
                      );
                    }
                    return SelectableText(
                      text,
                      style: const TextStyle(
                        fontFamily: 'Lora',
                        fontSize: 20,
                        height: 1.75,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
