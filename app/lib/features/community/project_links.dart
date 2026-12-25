import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../l10n/app_strings.dart';
import '../../shared/data/external_browser.dart';
import 'domain/community_models.dart';

const _project = 'https://github.com/IReaderorg/NextReader';

enum ProjectLink {
  discord('https://discord.gg/HBU6zD8c5v'),
  repository(_project),
  releases('$_project/releases'),
  issues('$_project/issues'),
  donations(communityDonationUrl);

  const ProjectLink(this.url);
  final String url;
}

// Accept only a bare Discord invite from the live guild widget. Do not pass
// through redirect parameters, credentials, lookalike domains or custom ports.
final _invite = RegExp(
  r'^https://(?:discord\.gg/|discord\.com/invite/)[a-zA-Z0-9_-]{1,64}$',
);

Future<void> showProjectLink(
  BuildContext context,
  ProjectLink link, {
  String invite = '',
}) async {
  final url =
      link == ProjectLink.discord &&
          invite.length <= 96 &&
          _invite.hasMatch(invite)
      ? invite
      : link.url;
  final s = context.l10n;
  bool opening = false;
  bool failed = false;
  await showDialog<void>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        scrollable: true,
        title: Text(failed ? s.aboutCannotOpen : s.aboutExternal),
        content: SelectableText(url, textDirection: TextDirection.ltr),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(s.cancel),
          ),
          TextButton(
            onPressed: opening ? null : () => copyText(context, url),
            child: Text(s.communityCopyLink),
          ),
          FilledButton(
            onPressed: opening
                ? null
                : () async {
                    if (opening) return;
                    update(() => opening = true);
                    bool opened;
                    try {
                      opened = await openExternalBrowser(Uri.parse(url));
                    } catch (_) {
                      opened = false;
                    }
                    if (!dialog.mounted ||
                        !context.mounted ||
                        ModalRoute.of(dialog)?.isCurrent != true) {
                      return;
                    }
                    if (opened) {
                      Navigator.pop(dialog);
                    } else {
                      update(() {
                        opening = false;
                        failed = true;
                      });
                    }
                  },
            child: Text(s.open),
          ),
        ],
      ),
    ),
  );
}
