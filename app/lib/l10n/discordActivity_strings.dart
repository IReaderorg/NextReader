part of 'app_strings.dart';

extension DiscordActivityStrings on AppStrings {
  String get discordActivityPreview => _text(
    'discordActivity.preview',
    'Preview message',
  );
  String get discordActivityAlias => _text(
    'discordActivity.alias',
    'Enter a public username without spaces or an email address. It appears in the post. No account lookup is needed.',
  );
  String get discordActivityInvalid => _text(
    'discordActivity.invalid',
    'Could not prepare this post. Use a public username without spaces or an email address and check the content.',
  );
  String get discordActivityAudience => _text(
    'discordActivity.audience',
    'This server forwards the exact text below to its public community Discord channel for quotes and shares. NextReader cannot verify the channel name or who can read it. Only post what you have permission to publish.',
  );
  String get discordActivityFavorites => _text(
    'discordActivity.favorites',
    'Share up to five favorites on Discord',
  );
  String get discordActivityLevel => _text(
    'discordActivity.level',
    'Share level on Discord',
  );
  String get discordActivityStreak => _text(
    'discordActivity.streak',
    'Share streak on Discord',
  );
  String get discordActivityAchievement => _text(
    'discordActivity.achievement',
    'Share achievement on Discord',
  );
  String get discordActivityReview => _text(
    'discordActivity.review',
    'Share saved review on Discord',
  );
  String get discordActivitySavedOnly => _text(
    'discordActivity.savedOnly',
    'Preview the saved star rating and up to 280 characters of your review. Spoilers and unsaved edits are excluded.',
  );
}
