import '../library.dart';
import 'generated/api.dart' as api;
import 'generated/frb_generated.dart';

Library createLibrary() => _NativeLibrary();

class _NativeLibrary implements Library {
  Future<void>? _initializing;

  Future<void> _ready() async {
    try {
      await (_initializing ??= RustLib.init());
    } catch (_) {
      _initializing = null;
      rethrow;
    }
  }

  @override
  Future<List<Book>> books() async {
    await _ready();
    final shelf = await api.library_();
    return [for (final item in shelf) Book(item.id, item.title, item.author)];
  }

  @override
  Future<String?> chapter(String id) async {
    await _ready();
    return api.chapter(id: id);
  }
}
