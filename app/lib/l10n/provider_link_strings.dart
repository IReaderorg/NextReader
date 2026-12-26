part of 'app_strings.dart';

extension ProviderStrings on AppStrings {
  String get providerTargetsFailed => _text(
    'provider.targetsFailed',
    'Refresh to open or switch editions. You can still edit or unlink them.',
  );
  String get providerAmbiguous => _text(
    'provider.ambiguous',
    'Several library books match. Edit this edition and review its other URLs.',
  );
  String get providerOpenOnline => _text('provider.openOnline', 'Open online');
  String get providerSwitch => _text('provider.switch', 'Switch provider');
  String providerOpenConsent(String url, String origins) => _text(
    'provider.openConsent',
    'Load this edition from the source?\n\n{0}\n\nThe source may contact these sites for book details and covers.\n{1}',
    [url, origins],
  );
  String get providerLinks => _text('provider.links', 'Provider links');
  String get providerLinksHint => _text(
    'provider.linksHint',
    'Link editions of this book. Switching the active source or changing chapters requires a separate migration review.',
  );
  String get providerLinksEmpty =>
      _text('provider.linksEmpty', 'No editions linked yet.');
  String get providerAddEdition =>
      _text('provider.addEdition', 'Link an edition');
  String get providerEditEdition =>
      _text('provider.editEdition', 'Edit edition');
  String get providerRemoveEdition =>
      _text('provider.removeEdition', 'Unlink edition');
  String get providerRemoveHint => _text(
    'provider.removeHint',
    'Only this link will be removed. The book, downloads and reading progress stay in your library.',
  );
  String get providerLocalBook => _text('provider.localBook', 'Library book');
  String get providerBookUrl => _text('provider.bookUrl', 'Book URL');
  String get providerAliases => _text('provider.aliases', 'Other URLs');
  String get providerKind => _text('provider.kind', 'Edition type');
  String get providerGroup => _text('provider.group', 'Translation group');
  String get providerPreferred =>
      _text('provider.preferred', 'Preferred edition');
  String get providerPreferredHint => _text(
    'provider.preferredHint',
    'Prefer this edition for the same type, language and translation group.',
  );
  String get providerIdentifiers =>
      _text('provider.identifiers', 'External identifiers');
  String get providerIdentifier => _text('provider.identifier', 'Identifier');
  String get providerReview => _text('provider.review', 'Review changes');
  String get providerMatches =>
      _text('provider.matches', 'Possible duplicates');
  String get providerMatchesHint => _text(
    'provider.matchesHint',
    'These books share an identifier or URL. Saving these links leaves their reading progress separate.',
  );
  String get providerInvalid => _text(
    'provider.invalid',
    'Check the edition details, URLs and identifiers.',
  );
  String get providerLimit => _text(
    'provider.limit',
    'This change exceeds the limit for provider links.',
  );
  String get providerStale => _text(
    'provider.stale',
    'These links changed. Refresh before editing them again.',
  );
  String get providerFailed =>
      _text('provider.failed', 'Could not load or update provider links.');
  String get providerMissing =>
      _text('provider.missing', 'This provider is no longer available.');
  String get providerSaved => _text('provider.saved', 'Provider links saved.');
  String get providerLookup => _text('provider.lookup', 'Find by identifier');
  String get providerCurrent => _text('provider.current', 'Active source');
  String get providerKindHint =>
      _text('provider.kindHint', 'Use a lowercase code for other formats.');
  String get providerAliasHint => _text(
    'provider.aliasHint',
    'Use public HTTPS links only. Leave out access tokens and private URLs.',
  );
  String get providerMovie => _text('provider.movie', 'Movie');
  String get providerSeries => _text('provider.series', 'Series');
  String get providerManhwa => _text('provider.manhwa', 'Manhwa');
  String get providerManhua => _text('provider.manhua', 'Manhua');
  String get providerIdentifierScheme =>
      _text('provider.identifierScheme', 'Identifier type');
  String get providerKeepEditing =>
      _text('provider.keepEditing', 'Keep editing');
  String get providerDiscard =>
      _text('provider.discard', 'Discard these changes?');
  String get providerPreferredReplace => _text(
    'provider.preferredReplace',
    'The current preference for this type, language and group will be replaced.',
  );
  String providerRestore(String v0) =>
      _text('provider.restore', 'Provider links in this backup · {0}', [v0]);
  String get providerDamaged => _text(
    'provider.damaged',
    'The saved provider links could not be read. Restore a known good backup before changing them.',
  );
  String get providerIsbn => _text('provider.isbn', 'ISBN');
  String get providerTmdb => _text('provider.tmdb', 'TMDB');
  String get providerImdb => _text('provider.imdb', 'IMDb');
  String get providerRecover =>
      _text('provider.recover', 'Recover missing chapters');
  String get providerRecoverHint => _text(
    'provider.recoverHint',
    'Review each match. Only missing chapters will be copied from this library edition. Your source and reading progress stay the same.',
  );
  String get providerRecoverUnavailable => _text(
    'provider.recoverUnavailable',
    'Choose another edition saved in your library. If this book has several formats, link this book itself with the matching format first.',
  );
  String get providerRecoverEmpty =>
      _text('provider.recoverEmpty', 'No missing chapters to review.');
  String get providerRecoverStale => _text(
    'provider.recoverStale',
    'The books or their chapters changed. Review the matches again.',
  );
  String get providerRecoverLimit => _text(
    'provider.recoverLimit',
    'This chapter batch is too large to recover.',
  );
  String get providerRecoverSkip =>
      _text('provider.recoverSkip', 'Skip this batch');
  String get providerRecoverProtected => _text(
    'provider.recoverProtected',
    'Protected by edits, saved positions or a pending task',
  );
  String get providerRecoverMissing =>
      _text('provider.recoverMissing', 'Not downloaded in this edition');
  String get providerRecoverAmbiguous =>
      _text('provider.recoverAmbiguous', 'Several chapters could match');
  String get providerRecoverManual =>
      _text('provider.recoverManual', 'Selected manually');
  String get providerRecoverUrl =>
      _text('provider.recoverUrl', 'Matched by URL');
  String get providerRecoverTitle =>
      _text('provider.recoverTitle', 'Matched by title');
  String get providerRecoverSkipped =>
      _text('provider.recoverSkipped', 'Skipped');
  String providerRecoverCount(int v0, int v1) => _text(
    'provider.recoverCount',
    'Ready to copy · {0}    Left unchanged · {1}',
    [formatNumber(v0), formatNumber(v1)],
  );
  String providerRecoverDone(int v0) => _text(
    'provider.recoverDone',
    'Chapters recovered · {0}',
    [formatNumber(v0)],
  );
  String get providerRecoverMixed => _text(
    'provider.recoverMixed',
    'Restore any original archive chapters first. Copying from another edition marks this book as a mixed edition. Tap a chapter to change or skip a match.',
  );
  String get providerSuggestions =>
      _text('provider.suggestions', 'Suggestions from this source');
  String get providerSuggestionsHint => _text(
    'provider.suggestionsHint',
    'Choose values to add to your draft. You can review them before saving.',
  );
}
