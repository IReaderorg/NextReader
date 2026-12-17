import 'library.dart';

Library createLibrary() => const PreviewLibrary();

/// Keeps web design sessions and widget tests independent of native services.
class PreviewLibrary implements Library {
  const PreviewLibrary();

  @override
  Future<List<Book>> books() async => const [
    Book('ferry', 'The Night Ferry', 'Nora Vale'),
    Book('orchard', 'Wild Orchard', 'Inez Rowe'),
    Book('atlas', 'An Atlas of Rain', 'Ellis Park'),
  ];

  @override
  Future<String?> chapter(String id) async => switch (id) {
    'ferry' => 'The last ferry left the island at eleven. At eleven fifteen, with the pier lights already out, Mara heard a bicycle bell halfway across the water.\n\nShe set her mug on the ticket counter. A single lamp was coming towards her, bobbing with the slow, uneven rhythm of somebody pedalling uphill.',
    'orchard' => 'On the first warm day in March we carried the kitchen table into the orchard. It took three of us to get it past the pear tree, and another half hour to convince our mother that it could stay there.',
    'atlas' => 'At the weather station, the maps were stored in a chest of shallow drawers. The bottom drawer stuck in damp weather, which meant I had been there nearly six months before I saw what it contained.',
    _ => null,
  };
}
