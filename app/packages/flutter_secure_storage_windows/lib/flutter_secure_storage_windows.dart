import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';

/// Routes Windows `FlutterSecureStorage` operations to NextReader's native
/// Win32 DPAPI runner channel (`dev.nextreader.app/vault`), avoiding the
/// upstream `flutter_secure_storage_windows` C++ ATL plugin prerequisite.
final class FlutterSecureStorageWindows extends FlutterSecureStoragePlatform {
  FlutterSecureStorageWindows({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'dev.nextreader.app/vault';

  final MethodChannel _channel;

  static void registerWith() {
    FlutterSecureStoragePlatform.instance = FlutterSecureStorageWindows();
  }

  String? _namespace(Map<String, String> options) {
    final ns = options['storageNamespace'] ?? options['namespace'];
    return (ns != null && ns.isNotEmpty) ? ns : null;
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => _channel.invokeMethod<void>('write', <String, Object>{
    'key': key,
    'value': value,
    'namespace': ?_namespace(options),
  });

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) => _channel.invokeMethod<String>('read', <String, Object>{
    'key': key,
    'namespace': ?_namespace(options),
  });

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) async =>
      await _channel.invokeMethod<bool>('containsKey', <String, Object>{
        'key': key,
        'namespace': ?_namespace(options),
      }) ??
      false;

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) => _channel.invokeMethod<void>('delete', <String, Object>{
    'key': key,
    'namespace': ?_namespace(options),
  });

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>(
      'readAll',
      <String, Object>{'namespace': ?_namespace(options)},
    );
    if (raw == null) return const {};
    return {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is String)
          entry.key! as String: entry.value! as String,
    };
  }

  @override
  Future<void> deleteAll({required Map<String, String> options}) =>
      _channel.invokeMethod<void>('deleteAll', <String, Object>{
        'namespace': ?_namespace(options),
      });
}
