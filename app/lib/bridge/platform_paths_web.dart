/// The web build never touches a local filesystem: nextreader-server owns the
/// database and WASM source directory, so these values are ignored by the RPC
/// client.
Future<String> libraryDatabasePath() async => 'server';

Future<String> wasmSourcesDirectory() async => 'server';
