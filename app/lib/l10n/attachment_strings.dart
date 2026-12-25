part of 'app_strings.dart';

extension AttachmentStrings on AppStrings {
  String get attachmentLimit =>
      _text('attachment.limit', 'This file exceeds the 2 MiB export limit.');
  String get attachmentBrowse =>
      _text('attachment.browse', 'Export source files');
  String get attachmentIntro =>
      _text('attachment.intro', 'Choose a file to review. Each export is limited to 2 MiB.');
  String get attachmentTruncated =>
      _text('attachment.truncated', 'Only some of the available files are shown.');
  String get attachmentChapter =>
      _text('attachment.chapter', 'Chapter text');
  String get attachmentDocument =>
      _text('attachment.document', 'Extracted document text');
  String get attachmentDocumentHint =>
      _text('attachment.documentHint', 'The export contains plain text only. Images and original PDF or EPUB files are excluded.');
  String get attachmentMetadata =>
      _text('attachment.metadata', 'Bibliographic metadata');
  String get attachmentMetadataHint =>
      _text('attachment.metadataHint', 'The JSON file contains selected publication details with private fields removed.');
  String get attachmentSubtitle =>
      _text('attachment.subtitle', 'Subtitles');
  String get attachmentTranscript =>
      _text('attachment.transcript', 'Transcript');
  String attachmentSize(int bytes) =>
      _text('attachment.size', 'Source size · {0} bytes', [formatNumber(bytes)]);
  String get attachmentUnknownSize =>
      _text('attachment.unknownSize', 'Source size unknown');
  String get attachmentReview =>
      _text('attachment.review', 'Review file export');
  String get attachmentFilename =>
      _text('attachment.filename', 'Output file');
  String get attachmentOrigins =>
      _text('attachment.origins', 'Allow requests to the following websites for this file?');
  String get attachmentLocal =>
      _text('attachment.local', 'This export uses local data and requires no network requests.');
  String get attachmentExtractor =>
      _text('attachment.extractor', 'This file also uses the following installed extractor.');
  String get attachmentSaved =>
      _text('attachment.saved', 'File exported.');
  String get attachmentFailed =>
      _text('attachment.failed', 'Could not export this file. Check the source and your save location.');
  String get attachmentExpired =>
      _text('attachment.expired', 'File access has changed. Reopen this book and choose the file again.');
}
