part of 'app_strings.dart';

extension ArtGalleryStrings on AppStrings {
  String get artGalleryDiscord =>
      _text('artGallery.discord', 'Character art on Discord');
  String get artGalleryDescription => _text(
    'artGallery.description',
    'Share a character or see what other readers have made. Reactions and moderation happen in Discord.',
  );
  String get artGalleryOpen => _text('artGallery.open', 'View in Discord');
  String get artGalleryEmpty =>
      _text('artGallery.empty', 'Your recent posts will appear here.');
  String get artGalleryApproved =>
      _text('artGallery.approved', 'Approved artwork');
  String get artGalleryTitleSearch =>
      _text('artGallery.titleSearch', 'Find art for this book');
  String artGalleryTitleConsent(String v0) => _text(
    'artGallery.titleConsent',
    'Search for “{0}” in the configured Supabase gallery? This sends the book title. The gallery can return up to 50 approved images.',
    [v0],
  );
  String get artGalleryDetail => _text('artGallery.detail', 'View artwork');
  String get artGallerySession => _text(
    'artGallery.session',
    'Only details of your last 50 posts are kept while the app stays unlocked. Removing an entry leaves the public Discord post in place.',
  );
  String artGalleryFound(String v0) =>
      _text('artGallery.found', 'Image models available · {0}', [v0]);
  String get artGalleryRefreshFailed => _text(
    'artGallery.refreshFailed',
    'Could not refresh image models. You can still use the current list.',
  );
}
