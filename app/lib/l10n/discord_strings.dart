part of 'app_strings.dart';

extension DiscordStrings on AppStrings {
  String get discordRestricted => _text(
    'discord.restricted',
    'Discord sharing is unavailable while locked or in incognito mode.',
  );
  String get discordReview => _text('discord.review', 'Review Discord post');
  String get discordAudience => _text(
    'discord.audience',
    'This image and the details below will be posted publicly in the community Discord through this server. Only share content you have permission to publish.',
  );
  String get discordPost => _text('discord.post', 'Post to Discord');
  String get discordExcerpt => _text(
    'discord.excerpt',
    'The text caption uses the first 2,000 characters.',
  );
  String get discordSent => _text('discord.sent', 'Posted to Discord.');
  String get discordUncertain => _text(
    'discord.uncertain',
    'Delivery is uncertain. Check Discord before trying again.',
  );
  String get discordArt => _text('discord.art', 'Share character art');
  String get discordDraft => _text(
    'discord.draft',
    'Pick a PNG or JPEG up to 4 MiB, or generate an image. You can save the preview without posting.',
  );
  String get discordPick => _text('discord.pick', 'Pick image');
  String get discordPrompt =>
      _text('discord.prompt', 'Include the generation prompt');
}
