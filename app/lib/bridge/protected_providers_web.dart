import 'dart:typed_data';

import 'wire.dart';

// Do not transmit a protected native key through the browser transport.
Future<Uint8List> speechAuthenticated({
  required String db,
  required SpeechServer server,
  required String passage,
  required String action,
  required bool approved,
  required String requestId,
  required String secret,
}) async => throw UnsupportedError('speech.unavailable');

Future<List<String>> speechDiscoverAuthenticated({
  required SpeechServer server,
  required String kind,
  required bool approved,
  required String requestId,
  required String secret,
}) async => throw UnsupportedError('speech.unavailable');

Future<SpeechMetadata> speechProbeAuthenticated({
  required SpeechServer server,
  required String passage,
  required bool approved,
  required String requestId,
  required String secret,
}) async => throw UnsupportedError('speech.unavailable');

Future<List<ArtModel>> artAvailableModels({
  required String secret,
  required bool approved,
}) async => throw UnsupportedError('art.unavailable');

Future<Uint8List> artGenerateAuthenticated({
  required String address,
  required String model,
  required String prompt,
  required bool approved,
  required String requestId,
  required String secret,
}) async => throw UnsupportedError('art.unavailable');

Future<String> webdavTarget({required String folder}) async =>
    throw UnsupportedError('webdav.unavailable');

Future<String> webdavSource({required String url}) async =>
    throw UnsupportedError('webdav.unavailable');

Future<void> webdavUpload({
  required String db,
  required String url,
  required String username,
  required String password,
  required bool approved,
}) async => throw UnsupportedError('webdav.unavailable');

Future<RestorePreview> webdavPreview({
  required String db,
  required String url,
  required String username,
  required String password,
  required bool approved,
}) async => throw UnsupportedError('webdav.unavailable');

Future<void> webdavFinish({
  required String db,
  required String previewId,
  required bool apply,
}) async => throw UnsupportedError('webdav.unavailable');

Future<String> personalSyncWebDavUrl({required String folder}) async =>
    throw UnsupportedError('webdav.unavailable');

Future<PersonalStatus> personalSyncWebDav({
  required String db,
  required int revision,
  required String url,
  required String username,
  required String password,
}) async => throw UnsupportedError('webdav.unavailable');
