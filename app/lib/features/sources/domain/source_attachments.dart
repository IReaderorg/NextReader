import 'source.dart';

/// Selection metadata only. Input size may be unknown and is independent of
/// the rendered output. Source URLs and content bytes remain in the adapter.
typedef SourceAttachment = ({
  String id,
  String kind,
  String title,
  String extension,
  String? libraryFormat,
  String? language,
  int size,
  List<String> extractors,
  List<String> origins,
});

extension SourceAttachmentFile on SourceAttachment {
  bool get canExport => extension.isNotEmpty;
  String get filename => 'NextReader.$extension';
}

typedef SourceAttachmentCatalog = ({
  List<SourceAttachment> items,
  bool truncated,
});

typedef AttachmentRequest<T> = ({
  Future<T> result,
  Future<void> Function() cancel,
});

abstract interface class SourceAttachments {
  AttachmentRequest<SourceAttachmentCatalog> attachmentCatalog(
    Source source,
    Uri book, {
    required bool Function() active,
  });

  /// Only a one-use receipt crosses the bridge before the local commit.
  AttachmentRequest<int> importAttachment(
    Source source,
    Uri book,
    SourceAttachment item, {
    required Future<bool> Function() approved,
    required void Function() onCommitting,
  });

  /// Approval is specific to this item and its complete origin set. Recheck
  /// before both fetch and save. False indicates a cancelled save dialog.
  AttachmentRequest<bool> exportAttachment(
    Source source,
    Uri book,
    SourceAttachment item, {
    required Future<bool> Function() approved,
  });
}
