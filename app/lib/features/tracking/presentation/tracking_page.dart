import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/manage_tracking.dart';
import '../domain/tracking.dart';

part 'account_sheet.dart';
part 'book_sheet.dart';
part 'tracking_controls.dart';

final class TrackingBook {
  const TrackingBook({
    required this.id,
    required this.title,
    required this.chapter,
    required this.chapterCount,
  });
  final int id;
  final String title;
  final int chapter;
  final int chapterCount;
}

class TrackingPage extends StatefulWidget {
  const TrackingPage({
    super.key,
    required this.manage,
    required this.createSignIn,
    this.book,
  });
  final ManageTracking manage;
  final SignIn Function() createSignIn;
  final TrackingBook? book;
  @override
  State<TrackingPage> createState() => _TrackingPageState();
}

class _TrackingPageState extends State<TrackingPage> {
  late Future<Map<Tracker, TrackerInfo>> _accounts = widget.manage.accounts(
    widget.book?.id,
  );

  void _reload() {
    final accounts = widget.manage.accounts(widget.book?.id);
    setState(() {
      _accounts = accounts;
    });
  }

  Future<void> _open(Tracker tracker, TrackerInfo? info) async {
    final book = widget.book;
    final manage = widget.manage;
    final Widget panel;
    if (info == null) {
      panel = _Connect(tracker, manage, widget.createSignIn());
    } else if (book == null || info.unreadable) {
      panel = _ManageAccount(tracker, manage, info, widget.createSignIn());
    } else if (info.link == null) {
      panel = _LinkTitle(tracker, manage, book, info);
    } else {
      panel = _EditTracking(tracker, manage, book, info);
    }
    await sheet<bool>(context, panel);
    if (mounted) _reload();
  }

  String _description(Tracker tracker, TrackerInfo? info) {
    if (info == null) return 'Connect an account';
    if (info.issue case final problem?) return _message(problem);
    if (widget.book == null) {
      return '${info.name} · ${info.count} linked ${info.count == 1 ? 'book' : 'books'}';
    }
    final link = info.link;
    if (link == null) {
      return 'Find this book on ${info.host ?? tracker.display}';
    }
    final last = link.last;
    final detail = last == null
        ? 'Linked locally'
        : '${last.status.label(context)} · ${last.chapter}';
    return '${link.title.title}\n$detail${link.automatic ? ' · Auto' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.tracking)),
      body: SafeArea(
        child: FutureBuilder<Map<Tracker, TrackerInfo>>(
          future: _accounts,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return EmptyPanel(
                title: 'Unable to open tracking',
                message: _message(TrackIssue.storage),
                action: FilledButton(
                  onPressed: _reload,
                  child: Text(context.l10n.retry),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final accounts = snapshot.requireData;
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: Space.rail),
                child: ListView(
                  padding: const EdgeInsets.all(Space.page),
                  children: [
                    if (book != null) ...[
                      Text(book.title, style: theme.textTheme.titleLarge),
                      const SizedBox(height: Space.sm),
                    ],
                    Text(
                      book == null
                          ? 'Connect a reading list, then link a title from its book page. You decide which books share progress.'
                          : 'Search shares your query with one service. Linking checks its current entry. Updates are manual until you enable them.',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: Space.xl),
                    SettingsGroup(
                      children: [
                        for (final tracker in Tracker.values)
                          ActionTile(
                            icon: accounts[tracker]?.link != null
                                ? Icons.link_rounded
                                : accounts.containsKey(tracker)
                                ? Icons.check_circle_outline_rounded
                                : Icons.add_circle_outline_rounded,
                            title: tracker.display,
                            subtitle: _description(tracker, accounts[tracker]),
                            onTap: () => _open(tracker, accounts[tracker]),
                          ),
                      ],
                    ),
                    const SizedBox(height: Space.lg),
                    Text(
                      'Tokens and book links stay in encrypted storage on this device. Tracking never sends chapter text.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
