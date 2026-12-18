// Wire types: native builds use the FRB-generated classes, the web build uses
// plain JSON models with the same names and fields.
export 'wire_io.dart' if (dart.library.js_interop) 'wire_web.dart';
