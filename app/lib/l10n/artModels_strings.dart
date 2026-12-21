part of 'app_strings.dart';

extension ArtModelsStrings on AppStrings {
  String get artModelsUpload =>
      _text('artModels.upload', 'Upload Character Art');
  String get artModelsSubtitle =>
      _text('artModels.subtitle', 'Share your AI-generated art');
  String get artModelsAi =>
      _text('artModels.ai', 'Generate AI');
  String get artModelsDigital =>
      _text('artModels.digital', 'Digital art');
  String get artModelsAnime =>
      _text('artModels.anime', 'Anime');
  String get artModelsPortrait =>
      _text('artModels.portrait', 'Realistic portrait');
  String get artModelsFantasy =>
      _text('artModels.fantasy', 'Fantasy illustration');
  String get artModelsWatercolor =>
      _text('artModels.watercolor', 'Watercolor');
  String get artModelsOil =>
      _text('artModels.oil', 'Oil painting');
  String get artModelsCustom =>
      _text('artModels.custom', 'Custom server');
  String get artModelsKey =>
      _text('artModels.key', 'Requires an API key. Provider charges may apply.');
  String get artModelsFree =>
      _text('artModels.free', 'No key needed. The public Qwen server may have a queue.');
  String get artModelsStyle =>
      _text('artModels.style', 'Art Style');
  String get artModelsDescribe =>
      _text('artModels.describe', 'Describe the character');
  String get artModelsMissing =>
      _text('artModels.missing', 'Fill in Character Name and Book Title above first.');
  String artModelsGenerate(String v0) =>
      _text('artModels.generate', 'Generate with {0}', [v0]);
  String get artModelsPath =>
      _text('artModels.path', 'Pollinations includes this prompt in its request URL. It may appear in the provider’s logs.');
  String get artModelsPick =>
      _text('artModels.pick', 'Tap to select image');
  String get artModelsFormats =>
      _text('artModels.formats', 'PNG or JPEG up to 10 MiB. A square image of 1024 × 1024 works best.');
  String get artModelsCharacter =>
      _text('artModels.character', 'Character Info');
  String get artModelsDescription =>
      _text('artModels.description', 'Description for your recent posts');
  String get artModelsRecent =>
      _text('artModels.recent', 'Recent Discord posts');
  String get artModelsRecentHint =>
      _text('artModels.recentHint', 'Posts sent from this gallery. Details stay here until you leave the gallery. Removing a row keeps the public Discord post.');
  String get artModelsForget =>
      _text('artModels.forget', 'Remove from recent posts');
  String get artModelsByLink =>
      _text('artModels.byLink', 'Submit an image link to the gallery');
  String get artModelsChapter =>
      _text('artModels.chapter', 'Generate Chapter Art');
  String artModelsBook(String v0) =>
      _text('artModels.book', 'Book · {0}', [v0]);
  String artModelsChapterName(String v0) =>
      _text('artModels.chapterName', 'Chapter · {0}', [v0]);
  String get artModelsFocus =>
      _text('artModels.focus', 'What should the AI focus on?');
}
