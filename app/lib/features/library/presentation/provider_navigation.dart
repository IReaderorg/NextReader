part of 'provider_links_page.dart';

SourceLibrary? _providerService(BuildContext context, ProviderLinksPage owner) {
  final service = context
      .getInheritedWidgetOfExactType<DownloadScope>()
      ?.downloads;
  final reading = context
      .getInheritedWidgetOfExactType<ReadingScope>()
      ?.notifier;
  if (service == null ||
      !identical(service.library, owner.library) ||
      (reading != null && !identical(reading, owner.settings)) ||
      !identical(service.registry, owner.registry)) {
    return null;
  }
  return service;
}

// Aliases can resolve a saved library ID. They never authorize a remote
// request or substitute for the reviewed, installed primary origin.
BookMatch? _providerMatch(ProviderEdition item, InstalledSource? installed) {
  final raw = item.bookUrl;
  if (installed == null ||
      !installed.enabled ||
      installed.source.extractorOnly ||
      installed.source.id != item.sourceId ||
      installed.source.sha256.isEmpty ||
      raw == null) {
    return null;
  }
  final source = installed.source;
  try {
    final url = sourceUrl(raw, origin: source.base);
    if (url.toString() != raw ||
        !source.effectiveOrigins.contains(url.origin)) {
      return null;
    }
    return (source: source, book: (title: item.title, author: '', url: url));
  } on FormatException {
    return null;
  }
}

/// A book may have been restored, relinked, or saved in another window while
/// the list or confirmation was visible. Never follow a changed selection.
Future<void> _requireTarget(
  ProviderLinksPage owner,
  ProviderState state,
  ProviderEdition item,
  ProviderTarget target,
  bool Function() current,
) async {
  const stale = ProviderLinkFailure(ProviderLinkIssue.stale);
  final Object resolver = owner.repository;
  if (resolver is! ProviderTargetRepository ||
      !current() ||
      target.ambiguous ||
      target.key != item.key ||
      state.bookId != owner.book.id) {
    throw stale;
  }
  final updated = await owner.repository.load(state.bookId);
  final edition = updated.editions.where((e) => e.key == item.key).singleOrNull;
  if (!current() ||
      updated.bookId != state.bookId ||
      updated.workKey != state.workKey ||
      updated.revision != state.revision ||
      edition == null ||
      edition.sourceId != item.sourceId ||
      edition.bookUrl != item.bookUrl ||
      edition.localBookId != item.localBookId ||
      edition.kind != item.kind ||
      edition.title != item.title ||
      edition.language != item.language ||
      edition.translationGroup != item.translationGroup ||
      edition.preferred != item.preferred ||
      !listEquals(edition.aliases, item.aliases) ||
      !listEquals(edition.externalIds, item.externalIds)) {
    throw stale;
  }
  final rows = await resolver.targets(updated);
  if (!current() ||
      rows.where((row) => row.key == item.key).singleOrNull != target) {
    throw stale;
  }
}

Future<void> _visitProvider(
  BuildContext context, {
  required ProviderLinksPage owner,
  required ProviderState state,
  required ProviderEdition item,
  required ProviderTarget target,
  required Book book,
  required ActiveBookLink? link,
  required bool switchProvider,
}) async {
  final route = ModalRoute.of(context);
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  bool visible() =>
      context.mounted &&
      route?.isActive == true &&
      security?.sealed != true &&
      security?.coverSession == session &&
      identical(
        context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
        security,
      );
  bool current() => visible() && route?.isCurrent == true;
  if (!current() || target.ambiguous) return;

  final local = target.localBookId ?? item.localBookId;
  if (!switchProvider && (target.active || local == owner.book.id)) return;
  if (!switchProvider && local != null) {
    await openBookById(
      context,
      library: owner.library,
      id: local,
      current: current,
      open: (saved, active) async {
        await _requireTarget(owner, state, item, target, active);
        if (!context.mounted || !active()) return;
        await openLibraryBook(
          context,
          book: saved,
          library: owner.library,
          settings: owner.settings,
          stillCurrent: active,
        );
      },
    );
    return;
  }

  final service = _providerService(context, owner);
  final entry = owner.registry.find(item.sourceId ?? '');
  final match = _providerMatch(item, entry);
  if (service == null ||
      entry == null ||
      match == null ||
      (switchProvider &&
          (!owner.canMigrate ||
              !target.canSwitch ||
              book.id != owner.book.id ||
              state.bookId != owner.book.id))) {
    throw const ProviderLinkFailure(ProviderLinkIssue.stale);
  }
  final origins = List<String>.of(entry.source.effectiveOrigins);
  final covers = List<String>.of(entry.source.coverOrigins);
  var revoked = false;
  ModalRoute<dynamic>? child;
  bool active() {
    // The owner remains active while a confirmation, details page, or
    // migration review covers it. An authorization loss ends this visit.
    if (!revoked &&
        (!visible() ||
            owner.settings.incognito ||
            (switchProvider && security?.busy == true) ||
            !identical(_providerService(context, owner), service) ||
            !identical(owner.registry.find(entry.source.id), entry) ||
            !listEquals(entry.source.effectiveOrigins, origins) ||
            !listEquals(entry.source.coverOrigins, covers))) {
      revoked = true;
    }
    return !revoked;
  }

  void guard() {
    if (active()) return;
    final page = child;
    if (page == null) return;
    child = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (page.isActive) page.navigator?.removeRoute(page);
    });
  }

  owner.settings.addListener(guard);
  security?.addListener(guard);
  final changes = owner.registry.changes.listen((_) => guard());
  var changed = false;
  try {
    if (!active()) return;
    if (switchProvider) {
      final links = await service.library.bookLinks(book.id);
      if (!current() || !active()) return;
      final origin = links.origin;
      final now = links.active;
      if (origin == null ||
          now?.revision != link?.revision ||
          now?.sourceId != link?.sourceId ||
          now?.book.url != link?.book.url ||
          origin.sourceId != now?.sourceId ||
          origin.bookUrl != now?.book.url.toString()) {
        throw const ProviderLinkFailure(ProviderLinkIssue.stale);
      }
      await _requireTarget(owner, state, item, target, active);
      if (!context.mounted || !current() || !active()) return;
      changed = await showMigration(
        context,
        book: book,
        service: service,
        origin: origin,
        revision: now?.revision,
        target: match,
        confirmTarget: () => _requireTarget(owner, state, item, target, active),
        active: active,
      );
      if (changed && context.mounted && current() && active()) {
        notify(context, context.l10n.bookLinksUpdated);
      }
      return;
    }

    final s = context.l10n;
    final allowed = await confirmReaderAction(
      context,
      s.providerOpenOnline,
      s.providerOpenConsent(
        match.book.url.toString(),
        {...origins, ...covers}.join('\n'),
      ),
      action: s.open,
      onRoute: (dialog) => child = dialog,
    );
    child = null;
    if (!allowed || !current() || !active()) return;
    await _requireTarget(owner, state, item, target, active);
    if (!context.mounted || !current() || !active()) return;

    final page = MaterialPageRoute<void>(
      builder: (_) {
        if (!active()) {
          guard();
          return const SizedBox.shrink();
        }
        return sourceAccess(
          owner.registry,
          entry.source.adult,
          (_) => DetailsPage(
            match: match,
            onSave: (source, details, selection, {existing}) async {
              if (!active() || child?.isActive != true) {
                throw const SourceFailure(SourceIssue.changed);
              }
              await service.save(
                source,
                details,
                selection,
                existing: existing,
              );
              changed = true;
            },
          ),
        );
      },
    );
    child = page;
    await Navigator.of(context).push<void>(page);
  } finally {
    owner.settings.removeListener(guard);
    security?.removeListener(guard);
    await changes.cancel();
    if (context.mounted &&
        changed &&
        visible() &&
        (!switchProvider ||
            identical(_providerService(context, owner), service))) {
      owner.onRecovered?.call();
    }
  }
}
