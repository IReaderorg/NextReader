part of 'app_strings.dart';

extension AttachmentStrings on AppStrings {
  String get attachmentPublication =>
      _text('attachment.publication', 'Book file');
  String get attachmentReviewFile =>
      _text('attachment.reviewFile', 'Review file');
  String get attachmentSaveToLibrary =>
      _text('attachment.saveToLibrary', 'Save to library');
  String attachmentLibraryFormat(String format) =>
      _text('attachment.libraryFormat', 'Library copy ({0})', [format]);
  String get attachmentIndependent => _text(
    'attachment.independent',
    'The local copy is separate from the source book and won’t receive its updates.',
  );
  String get attachmentPdfHint =>
      _text('attachment.pdfHint', 'Text only. PDF files can be up to 32 MiB.');
  String get attachmentIllustratedHint => _text(
    'attachment.illustratedHint',
    'Supported illustrations are included. Files can be up to 32 MiB.',
  );
  String get attachmentTextHint =>
      _text('attachment.textHint', 'Plain text up to 2 MiB.');
  String get attachmentExportLimit =>
      _text('attachment.exportLimit', 'Exports are limited to 2 MiB.');
  String get attachmentSaving =>
      _text('attachment.saving', 'Saving to your library…');
  String get attachmentLibraryReady => _text(
    'attachment.libraryReady',
    'Your local copy is ready in the library.',
  );
  String get attachmentImportFailed => _text(
    'attachment.importFailed',
    'Could not save this file to your library. Check the source and available storage.',
  );
  String get attachmentImportLimit => _text(
    'attachment.importLimit',
    'This file exceeds the import limit for its format.',
  );
  String get attachmentLimit =>
      _text('attachment.limit', 'This file exceeds the 2 MiB export limit.');
  String get attachmentBrowse => _text('attachment.browse', 'Source files');
  String get attachmentIntro => _text(
    'attachment.intro',
    'Select a file to review its format, size and source.',
  );
  String get attachmentTruncated => _text(
    'attachment.truncated',
    'Only some of the available files are shown.',
  );
  String get attachmentChapter => _text('attachment.chapter', 'Chapter text');
  String get attachmentDocument =>
      _text('attachment.document', 'Extracted document text');
  String get attachmentDocumentHint => _text(
    'attachment.documentHint',
    'The export contains plain text only. Images and original PDF or EPUB files are excluded.',
  );
  String get attachmentMetadata =>
      _text('attachment.metadata', 'Bibliographic metadata');
  String get attachmentMetadataHint => _text(
    'attachment.metadataHint',
    'The JSON file contains selected publication details with private fields removed.',
  );
  String get attachmentSubtitle => _text('attachment.subtitle', 'Subtitles');
  String get attachmentTranscript =>
      _text('attachment.transcript', 'Transcript');
  String attachmentSize(int bytes) => _text(
    'attachment.size',
    'Source size · {0} bytes',
    [formatNumber(bytes)],
  );
  String get attachmentUnknownSize =>
      _text('attachment.unknownSize', 'Source size unknown');
  String get attachmentReview =>
      _text('attachment.review', 'Review file export');
  String get attachmentFilename => _text('attachment.filename', 'Output file');
  String get attachmentOrigins => _text(
    'attachment.origins',
    'Allow requests to the following websites for this file?',
  );
  String get attachmentLocal => _text(
    'attachment.local',
    'This file is available without a network request.',
  );
  String get attachmentExtractor => _text(
    'attachment.extractor',
    'This file also uses the following installed extractor.',
  );
  String get attachmentSaved => _text('attachment.saved', 'File exported.');
  String get attachmentFailed => _text(
    'attachment.failed',
    'Could not export this file. Check the source and your save location.',
  );
  String get attachmentExpired => _text(
    'attachment.expired',
    'File access has changed. Reopen this book and choose the file again.',
  );
  String get attachmentImageChapter =>
      _text('attachment.imageChapter', 'Image chapter');
  String get attachmentMixedChapter =>
      _text('attachment.mixedChapter', 'Illustrated chapter with text');
  String get attachmentExtractors =>
      _text('attachment.extractors', 'Installed extractors used by this file');
  String get attachmentPageHint => _text(
    'attachment.pageHint',
    'Save every page in order. The chapter must fit within 48 MiB of image downloads and 48 MiB of saved content. An interrupted download won’t add a partial copy.',
  );
}
