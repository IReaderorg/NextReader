import 'package:material_ui/material_ui.dart';

import 'data/rule_documents.dart';
import 'domain/author_sources.dart';
import 'presentation/user_sources/list.dart';
import 'source_services.dart';

Future<void> showUserSources(BuildContext context) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UserSourcesPage(
          editor: AuthorSources(sourceRegistry, const RuleDocuments()),
        ),
      ),
    );
