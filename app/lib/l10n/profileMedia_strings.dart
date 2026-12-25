part of 'app_strings.dart';

extension ProfileMediaStrings on AppStrings {
  String get profileMediaEditHint => _text(
    'profileMedia.editHint',
    'Only changed fields are sent to your profile. Use public HTTPS image links without a login, query or fragment. Clear a link to remove the image. Some projects only allow username and wallet changes.',
  );
  String get profileMediaAvatarUrl =>
      _text('profileMedia.avatarUrl', 'Profile photo URL');
  String get profileMediaCoverUrl =>
      _text('profileMedia.coverUrl', 'Cover image URL');
  String get profileMediaLoadCover =>
      _text('profileMedia.loadCover', 'Load profile cover');
  String get profileMediaAddBio =>
      _text('profileMedia.addBio', 'Edit profile to add a bio');
  String get profileMediaSocial =>
      _text('profileMedia.social', 'Followers, activity and comments');
  String get profileMediaSocialRequest => _text(
    'profileMedia.socialRequest',
    'Load follow counts, recent activity and up to 20 comments from Supabase',
  );
  String get profileMediaComments => _text('profileMedia.comments', 'Comments');
  String get profileMediaRecent =>
      _text('profileMedia.recent', 'Recent activity');
  String get profileMediaUnlocked =>
      _text('profileMedia.unlocked', 'Achievement unlocked');
  String get profileMediaReviewed => _text('profileMedia.reviewed', 'Reviewed');
  String get profileMediaVoted => _text('profileMedia.voted', 'Voted');
  String profileMediaChapter(String value) =>
      _text('profileMedia.chapter', 'Chapter {0}', [value]);
}
