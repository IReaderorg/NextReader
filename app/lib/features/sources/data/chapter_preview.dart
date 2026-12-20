import '../../../bridge/wire.dart' as wire;
import '../domain/source.dart';

/// The online preview and immediate linked read can only accept text.
String sourcePreviewText(List<wire.WasmChapterPageContent> pages) {
  if (pages.any((part) => part.kind == 'image_url')) {
    throw const SourceFailure(
      SourceIssue.illustratedChapter,
      operation: SourceOperation.read,
    );
  }
  final buffer = StringBuffer();
  for (final page in pages) {
    if (page.text case final text? when text.trim().isNotEmpty) {
      if (buffer.isNotEmpty) buffer.write('\n\n');
      buffer.write(text.trim());
    } else if (page.html case final html? when html.trim().isNotEmpty) {
      if (buffer.isNotEmpty) buffer.write('\n\n');
      buffer.write(html.trim());
    }
  }
  final text = buffer.toString();
  if (text.isEmpty) {
    throw const SourceFailure(
      SourceIssue.content,
      operation: SourceOperation.read,
    );
  }
  return text;
}
