import 'package:nextreader/features/sources/domain/source.dart';

final Source testSource = Source(
  id: 'shelf',
  name: 'Online shelf',
  base: Uri.parse('https://novels.example.org/'),
  language: 'en',
  version: 1,
  origins: const ['https://novels.example.org'],
  coverOrigins: const ['https://cdn.example.org'],
  sha256: 'a' * 64,
);
