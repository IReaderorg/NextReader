import 'dart:js_interop';

import 'browser_wake_lock.dart';

@JS('window.isSecureContext')
external bool? get _secure;

@JS('document.visibilityState')
external String get _visibility;

@JS('navigator.wakeLock')
external _WakeLock? get _api;

extension type _WakeLock._(JSObject _) implements JSObject {
  external JSPromise<_Sentinel> request(String type);
}

extension type _Sentinel._(JSObject _) implements JSObject {
  external bool get released;
  external set onrelease(JSFunction? listener);
  external JSPromise<JSAny?> release();
}

final class _Handle implements ScreenWakeHandle {
  _Handle(this._lock);
  final _Sentinel _lock;

  @override
  bool get released => _lock.released;

  @override
  set onRelease(void Function()? listener) {
    _lock.onrelease = listener == null ? null : ((JSAny? _) => listener()).toJS;
  }

  @override
  Future<void> release() async {
    await _lock.release().toDart;
  }
}

final browserWakeLock = BrowserWakeLock(
  isSecure: () => _secure == true,
  isSupported: () => _api != null,
  isVisible: () => _visibility == 'visible',
  request: () async => _Handle(await _api!.request('screen').toDart),
);
