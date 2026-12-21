part of 'app_strings.dart';

extension SharingStrings on AppStrings {
  String get sharingWorkerHint => _text(
    'sharing.workerHint',
    'Uses the community proxy from Sync & Cloud. Test contacts only its health endpoint.',
  );
  String get sharingContributorSettings => _text(
    'sharing.contributorSettings',
    'Contributor settings',
  );
  String get sharingBadge => _text(
    'sharing.badge',
    'Show contributor badge',
  );
  String get sharingBadgeHint => _text(
    'sharing.badgeHint',
    'Highlight contributor names in results and previews on this device. Names are self-reported.',
  );
  String get sharingWorker => _text(
    'sharing.worker',
    'Cloudflare D1 + R2',
  );
  String get sharingConfigured => _text(
    'sharing.configured',
    'Configured · Connection not confirmed',
  );
  String get sharingWorkerDetails => _text(
    'sharing.workerDetails',
    'The Worker uses D1 for metadata and R2 for compressed translations. A successful health check does not confirm write access. Publishing to servers requiring an app key is unavailable.',
  );
  String get sharingContent => _text(
    'sharing.content',
    'Content preferences',
  );
  String get sharingPreferredLanguage => _text(
    'sharing.preferredLanguage',
    'Preferred language',
  );
  String get sharingMature => _text(
    'sharing.mature',
    'Show mature content',
  );
  String get sharingMatureHint => _text(
    'sharing.matureHint',
    'Allow community translations for adult sources, mature genres and linked books with unknown source ratings. The server does not classify translations.',
  );
  String get sharingLocked => _text(
    'sharing.locked',
    'The adult content lock is active.',
  );
  String get sharingHidden => _text(
    'sharing.hidden',
    'Community translations are hidden for this book. Change content preferences in Community translations to allow them.',
  );
  String get sharingUnclassified => _text(
    'sharing.unclassified',
    'Unknown source rating',
  );
  String get sharingNoModeration => _text(
    'sharing.noModeration',
    'The community server does not label translations for mature content.',
  );
  String get sharingSchema => _text(
    'sharing.schema',
    'Database schema',
  );
  String get sharingSchemaHint => _text(
    'sharing.schemaHint',
    'The translations table links book and chapter hashes to languages, engine, contributor, rating, download count and a storage key. Translation text is stored separately in R2.',
  );
  String get sharingTitle =>
      _text('sharing.title', 'Community translations');
  String get sharingSettingsHint =>
      _text('sharing.settingsHint', 'Choose a language, a minimum rating and when to offer sharing.');
  String get sharingBackend =>
      _text('sharing.backend', 'Community server');
  String get sharingHealth =>
      _text('sharing.health', 'Test connection');
  String sharingHealthHint(String v0) =>
      _text('sharing.healthHint', 'Contact {0} to check availability? Your books and account details stay on this device.', [v0]);
  String get sharingConnected =>
      _text('sharing.connected', 'Server responded');
  String get sharingName =>
      _text('sharing.name', 'Contributor name');
  String get sharingNameHint =>
      _text('sharing.nameHint', 'Optional. Shared publicly when you publish a translation.');
  String get sharingLanguage =>
      _text('sharing.language', 'Language code, for example en or es');
  String get sharingFirst =>
      _text('sharing.first', 'Check the community first');
  String get sharingFirstHint =>
      _text('sharing.firstHint', 'Offer a community lookup before translating a chapter. Each lookup needs your approval.');
  String get sharingOffer =>
      _text('sharing.offer', 'Offer to share translations');
  String get sharingOfferHint =>
      _text('sharing.offerHint', 'Ask after a chapter is translated in the reader. Nothing is published automatically.');
  String get sharingAiOnly =>
      _text('sharing.aiOnly', 'Only offer for chat models');
  String sharingRating(String v0) =>
      _text('sharing.rating', 'Minimum rating · {0}', [v0]);
  String get sharingOfferQuestion =>
      _text('sharing.offerQuestion', 'Share this translation with other readers?');
  String get sharingMissing =>
      _text('sharing.missing', 'No community proxy is configured. Import your IReader settings in Sync & Cloud Backup.');
  String get sharingChanged =>
      _text('sharing.changed', 'The chapter, translation or server changed. Reopen this page before continuing.');
  String get sharingExists =>
      _text('sharing.exists', 'An existing translation is protected. No copy was replaced.');
  String get sharingDenied =>
      _text('sharing.denied', 'The server declined this request.');
  String get sharingInvalid =>
      _text('sharing.invalid', 'Check the language code and make sure this chapter is available offline.');
  String get sharingUnavailable =>
      _text('sharing.unavailable', 'Community translations are unavailable. Your local copy is unchanged.');
  String get sharingPartial =>
      _text('sharing.partial', 'The file may have uploaded without a listing. Check the community before sharing it again.');
  String get sharingFind =>
      _text('sharing.find', 'Find translations');
  String get sharingPublish =>
      _text('sharing.publish', 'Publish translation');
  String get sharingPreview =>
      _text('sharing.preview', 'Preview translation');
  String get sharingSave =>
      _text('sharing.save', 'Save and read');
  String sharingPublic(String v0) =>
      _text('sharing.public', 'Publish the entire saved translation and the information below publicly on {0}? Only continue if you have the right to share it.', [v0]);
  String sharingLookupHint(String v0, String v1) =>
      _text('sharing.lookupHint', 'Send a book identifier and the language code {1} to {0}? Results are matched to this chapter on the device.', [v0, v1]);
  String sharingDownloadHint(String v0) =>
      _text('sharing.downloadHint', 'Request the translation from {0}? A preview can increase its public download count.', [v0]);
  String sharingSaveHint(String v0) =>
      _text('sharing.saveHint', 'Download the matching text again from {0} and save it offline? The original chapter will stay unchanged.', [v0]);
  String get sharingSaved =>
      _text('sharing.saved', 'Translation saved offline.');
  String get sharingPublished =>
      _text('sharing.published', 'Translation published.');
  String get sharingProvider =>
      _text('sharing.provider', 'Continue with my translator');
  String get sharingLocal =>
      _text('sharing.local', 'Your saved translation');
  String sharingNoMatch(String v0) =>
      _text('sharing.noMatch', 'No matching translation for {0} in the results returned by this server.', [v0]);
  String sharingStats(String v0, String v1) =>
      _text('sharing.stats', 'Rating {0} · Downloads {1}', [v0, v1]);
}
