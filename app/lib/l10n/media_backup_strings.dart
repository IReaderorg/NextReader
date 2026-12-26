part of 'app_strings.dart';

extension MediaBackupStrings on AppStrings {
  String mediaBackupTitles(String v0) => _text(
    'mediaBackup.titles',
    'Saved media titles to add · {0}. Opening them may require a separate installation and permission.',
    [v0],
  );
  String mediaBackupLocal(String v0) => _text(
    'mediaBackup.local',
    'Local titles or editions to keep · {0}',
    [v0],
  );
  String mediaBackupResumes(String v0) => _text(
    'mediaBackup.resumes',
    'Illustrated reading positions to restore · {0}',
    [v0],
  );
  String mediaBackupMarks(String v0) => _text(
    'mediaBackup.marks',
    'Missing illustrated bookmarks to add · {0}',
    [v0],
  );
  String get mediaBackupIncluded => _text(
    'mediaBackup.included',
    'Saved media titles and illustrated reading positions are included. Video files and sign-in details stay on this device.',
  );
}
