import 'data/fonts/stub.dart'
    if (dart.library.io) 'data/fonts/native.dart'
    as platform;
import 'domain/reader_font.dart';

export 'domain/reader_font.dart' show ReaderFontRepository;
export 'domain/reader_fonts.dart' show ReaderFonts;

/// One set of registered faces per running application.
final ReaderFontRepository? readerFontRepository = platform.createRepository();
