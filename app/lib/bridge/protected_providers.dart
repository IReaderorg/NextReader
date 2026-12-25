// These operations accept one-shot keys from a native device. There is
// deliberately no transport of provider credentials to a browser server.
export 'api_client_io.dart'
    if (dart.library.js_interop) 'protected_providers_web.dart'
    show
        speechAuthenticated,
        speechDiscoverAuthenticated,
        speechProbeAuthenticated,
        artGenerateAuthenticated,
        artAvailableModels,
        personalSyncWebDavUrl,
        personalSyncWebDav,
        webdavTarget,
        webdavSource,
        webdavUpload,
        webdavPreview,
        webdavFinish;
