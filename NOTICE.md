# Attribution

Omnira (formerly NextReader) adapts IReader for Flutter and Rust. IReader is distributed under the [Apache License 2.0](LICENSE). The independent app keeps its own package ID, storage and branding.

- IReader's library, tab controls, chapter typography, navigation, empty screen and missing cover artwork were translated from Compose to Flutter. [Reference revision](https://github.com/IReaderorg/IReader/tree/1773288d520e6e45fbd0f71abe347c12f1f5a4a8).
- The grouped lists and navigation adapt IReader's use of Iris UI Kit, copyright 2026 Markus-Q. [Notice](app/assets/licenses/iris/NOTICE.txt) and [license](app/assets/licenses/iris/LICENSE.txt).
- The user interface bundles [Roboto](app/assets/fonts/roboto_license.txt) from the Flutter SDK. The reader bundles [Lora](app/assets/fonts/OFL.txt). Both use the unmodified [Noto Naskh Arabic](app/assets/fonts/NotoNaskhArabic-OFL.txt) regular face, version 1.07 from the Flutter SDK, for missing Arabic and Persian glyphs offline.
- [NextReader UI](app/assets/fonts/NOTICE.txt) includes renamed Regular 400 subsets of Noto Sans Bengali, Devanagari, Malayalam, Tamil, Sinhala, Thai, JP, KR, SC and TC. The accompanying OFL files retain the original copyrights and the SIL Open Font License 1.1 terms.
- The license viewer reads [Rust engine notices](app/assets/licenses/native/Rust.txt) offline. Android also displays [Android runtime notices](app/assets/licenses/native/Android.txt) and [Google library notices](app/assets/licenses/native/Google.txt). Refresh these inventories when changing locked runtime dependencies or release targets. Use the normal dependency trees for the shipping Rust targets, the Android release runtime classpath and each archive’s embedded licenses and notices. Preserve different texts with the same package name.
- The [source compatibility guide](docs/engineering/source-compatibility.md) records the checked guests and limitations of each test.
