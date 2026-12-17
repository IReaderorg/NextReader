import 'package:material_ui/material_ui.dart';

import 'data/repositories/preferences.dart';
import 'domain/repositories/directory.dart';
import 'presentation/add_source_page.dart';
import 'presentation/repositories/repositories_page.dart';
import 'source_services.dart';

final _directory = RepositoryDirectory(
  const RepositoryPreferences(),
  preview: previewSource,
);

Future<void> showRepositories(BuildContext context) => Navigator.of(context)
    .push<void>(
      MaterialPageRoute(
        builder: (_) => RepositoriesPage(
          directory: _directory,
          registry: sourceRegistry,
          presets: repositoryPresets,
          review: (context, url, batch) => Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => AddSourcePage(
                repository: url,
                initialPreview: batch == null
                    ? null
                    : (origin: url, batch: batch),
              ),
            ),
          ),
        ),
      ),
    );
