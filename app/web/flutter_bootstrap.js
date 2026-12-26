{{flutter_js}}
{{flutter_build_config}}

// The local server ships Flutter's renderer alongside the reader. A new
// browser profile must be able to open the library without internet access.
_flutter.loader.load({
  config: {canvasKitBaseUrl: new URL('canvaskit/', document.baseURI).href},
});
