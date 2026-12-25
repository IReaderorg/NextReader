import '../../bridge/native_library.dart';
import '../downloads/domain/linked_library.dart';
import 'data/provider_links.dart';
import 'domain/provider_links.dart';

export 'presentation/provider_links_page.dart' show ProviderLinksPage;

ProviderLinksRepository? providerLinksFor(LinkedLibrary library) =>
    library is NativeLibrary ? EngineProviderLinks(library.database) : null;
