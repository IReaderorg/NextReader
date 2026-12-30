import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/theme.dart';
import '../domain/public_book_page.dart';
import 'book_snapshot_session.dart';
import 'book_web_view.dart';

/// The server-backed web app receives only Rust's plain text projection.
/// A paragraph is always book content, never a document or a link.
OpenBookWebView webBookSnapshot(PublicBookPagePort port) =>
    (target) => _TextSnapshot(port).open(target);

/// A reviewed projection of the live document must never trigger another GET.
Future<BookWebView> fetchedBookPage(
  PublicBookPagePort port,
  BookPageTarget target,
  PublicBookPage page,
) => _TextSnapshot(port).open(target, captured: page);

final class _TextSnapshot extends BookSnapshotSession {
  _TextSnapshot(super.port);

  final _surface = GlobalKey();
  List<String> _paragraphs = const [];

  @override
  bool accept(Uint8List display, List<String> paragraphs) {
    if (display.isNotEmpty || paragraphs.isEmpty || paragraphs.length > 8192) {
      return false;
    }
    // Rust bounds UTF-8 bytes before transport. Reject impossible shapes
    // without re-encoding text on the UI isolate.
    var units = 0;
    for (final paragraph in paragraphs) {
      units += paragraph.length;
      if (paragraph.isEmpty || paragraph.length > 4096 || units > 1024 * 1024) {
        return false;
      }
    }
    _paragraphs = List.unmodifiable(paragraphs);
    return true;
  }

  bool get _shown {
    final context = _surface.currentContext;
    if (context == null ||
        ModalRoute.isCurrentOf(context) != true ||
        !TickerMode.valuesOf(context).enabled) {
      return false;
    }
    final box = context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize && !box.size.isEmpty;
  }

  @override
  Widget build(BuildContext context) {
    if (value.loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (retired) return;
        if (_shown) {
          presented();
        } else {
          retire();
        }
      });
    }
    final lines = _paragraphs;
    return ListView.separated(
      key: _surface,
      primary: true,
      padding: const EdgeInsets.fromLTRB(
        Space.page,
        Space.md,
        Space.page,
        Space.target + Space.xl,
      ),
      itemCount: lines.length,
      itemBuilder: (_, index) => ChapterBody(text: lines[index]),
      separatorBuilder: (_, _) => const SizedBox(height: Space.md),
    );
  }

  @override
  Future<bool> current() async => _shown;

  @override
  void release() => _paragraphs = const [];
}
