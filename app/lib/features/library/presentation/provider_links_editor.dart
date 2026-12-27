part of 'provider_links_page.dart';

class _EditionEditor extends StatefulWidget {
  const _EditionEditor({
    required this.owner,
    required this.state,
    required this.original,
    required this.active,
    required this.books,
  });

  final ProviderLinksPage owner;
  final ProviderState state;
  final ProviderEdition? original;
  final ActiveBookLink? active;
  final Map<int, Book> books;

  @override
  State<_EditionEditor> createState() => _EditionEditorState();
}

class _EditionEditorState extends State<_EditionEditor> {
  late final _books = Map.of(widget.books);
  late final _title = TextEditingController(
    text: widget.original?.title ?? _owner.title,
  );
  late final _url = TextEditingController(
    text: widget.original?.bookUrl ?? widget.active?.book.url.toString(),
  );
  late final _language = TextEditingController(
    text: widget.original?.language ?? _owner.sourceLanguage,
  );
  late final _group = TextEditingController(
    text: widget.original?.translationGroup,
  );
  late final _kind = TextEditingController(
    text: widget.original?.kind ?? 'novel',
  );
  late final _aliases = <String>[...?widget.original?.aliases];
  late final _ids = <ProviderIdentifier>[...?widget.original?.externalIds];
  late bool _preferred = widget.original?.preferred ?? false;
  late bool _local = widget.original == null
      ? widget.active == null
      : widget.original!.localBookId != null;
  late int _localId = widget.original?.localBookId ?? _owner.id;
  late String? _sourceId = widget.original?.sourceId ?? widget.active?.sourceId;
  bool _dirty = false;
  bool _busy = false;
  bool _stale = false;
  bool? _customKind;

  Book get _owner => _books[widget.owner.book.id] ?? widget.owner.book;
  SourceRegistry get _registry => widget.owner.registry;

  @override
  void dispose() {
    for (final field in [_title, _url, _language, _group, _kind]) {
      field.dispose();
    }
    super.dispose();
  }

  void _edit(VoidCallback change) {
    if (_busy) return;
    setState(() {
      _dirty = true;
      change();
    });
  }

  Future<void> _leave() async {
    if (_busy) return;
    if (_dirty) {
      final close = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.providerDiscard),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.providerKeepEditing),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.close),
            ),
          ],
        ),
      );
      if (close != true || !mounted) return;
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _chooseBook() async {
    if (_busy || !_local || ModalRoute.isCurrentOf(context) != true) return;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    if (security?.sealed == true) return;
    final chosen = await sheet<Book>(
      context,
      _BookPicker(
        library: widget.owner.library,
        selected: _books[_localId] ?? (_localId == _owner.id ? _owner : null),
      ),
    );
    if (chosen == null ||
        !mounted ||
        !_local ||
        _busy ||
        ModalRoute.isCurrentOf(context) != true ||
        !identical(security, SecurityScope.maybeOf(context)) ||
        security?.sealed == true ||
        security?.coverSession != session) {
      return;
    }
    if (chosen.id == _localId &&
        (_books.containsKey(_localId) || _localId == _owner.id)) {
      return;
    }
    _edit(() {
      if (_title.text == _books[_localId]?.title || _title.text.isEmpty) {
        _title.text = chosen.title;
      }
      if (_language.text.isEmpty ||
          _language.text == _books[_localId]?.sourceLanguage) {
        _language.text = chosen.sourceLanguage ?? '';
      }
      _books[chosen.id] = chosen;
      _localId = chosen.id;
    });
  }

  void _chooseSource(String? id) {
    if (id == null || id == _sourceId || _registry.find(id)?.enabled != true) {
      return;
    }
    _edit(() {
      if (_language.text.isEmpty ||
          _language.text == _registry.find(_sourceId ?? '')?.source.language) {
        _language.text = _registry.find(id)?.source.language ?? '';
      }
      _sourceId = id;
      _aliases.clear();
      if (id == widget.original?.sourceId) {
        _url.text = widget.original!.bookUrl ?? '';
        _aliases.addAll(widget.original!.aliases);
      } else {
        _url.text = id == widget.active?.sourceId
            ? widget.active!.book.url.toString()
            : '';
      }
    });
  }

  Widget _hintChoices(BuildContext context, ProviderIdentity details) {
    final s = context.l10n;
    final kinds = _kinds(s);
    final language = details.language;
    final alias = details.alias;
    final choices = <Widget>[
      if (_kind.text != details.kind)
        _HintChoice(
          label: s.providerKind,
          value: kinds[details.kind] ?? details.kind,
          apply: () => _edit(() {
            _kind.text = details.kind;
            _customKind = !kinds.containsKey(details.kind);
          }),
        ),
      if (language != null &&
          _language.text.toLowerCase() != language.toLowerCase())
        _HintChoice(
          label: s.language,
          value: language,
          apply: () => _edit(() => _language.text = language),
        ),
      for (final title in details.titles)
        if (_title.text.trim() != title)
          _HintChoice(
            label: s.title,
            value: title,
            apply: () => _edit(() => _title.text = title),
          ),
      if (alias != null && _aliases.length < 8 && !_aliases.contains(alias))
        _HintChoice(
          label: s.providerAliases,
          value: alias,
          apply: () => _edit(() => _aliases.add(alias)),
        ),
      if (_ids.length < 8)
        for (final item in details.externalIds)
          if (!_ids.contains(item))
            _HintChoice(
              label: _schemes(s)[item.scheme] ?? item.scheme,
              value: item.value,
              apply: () => _edit(() => _ids.add(item)),
            ),
    ];
    if (choices.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      leading: const Icon(Icons.lightbulb_outline_rounded),
      title: Text(s.providerSuggestions),
      subtitle: Text(s.providerSuggestionsHint),
      tilePadding: EdgeInsets.zero,
      children: choices,
    );
  }

  Future<void> _alias([int? index]) async {
    var url = index == null ? '' : _aliases[index];
    final next = await showDialog<String>(
      context: context,
      builder: (context) {
        final s = context.l10n;
        return AlertDialog(
          scrollable: true,
          title: Text(s.providerAliases),
          content: TextFormField(
            initialValue: url,
            autofocus: true,
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            maxLength: 4096,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: s.providerBookUrl,
              helperText: s.providerAliasHint,
              helperMaxLines: 5,
              counterText: '',
            ),
            onChanged: (value) => url = value,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, url.trim()),
              child: Text(s.done),
            ),
          ],
        );
      },
    );
    if (!mounted || next == null || next.isEmpty) return;
    _edit(() {
      if (index == null) {
        _aliases.add(next);
      } else {
        _aliases[index] = next;
      }
    });
  }

  Future<void> _external([int? index]) async {
    final id = await _askIdentifier(
      context,
      initial: index == null ? null : _ids[index],
    );
    if (!mounted || id == null) return;
    _edit(() {
      if (index == null) {
        _ids.add(id);
      } else {
        _ids[index] = id;
      }
    });
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_stale) return _leave();
    if (_title.text.trim().isEmpty ||
        _kind.text.trim().isEmpty ||
        (!_local && (_sourceId == null || _url.text.trim().isEmpty))) {
      notify(context, context.l10n.providerInvalid);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final draft = ProviderEdition(
        key: widget.original?.key ?? '',
        kind: _kind.text.trim(),
        title: _title.text.trim(),
        language: _language.text.trim(),
        translationGroup: _group.text.trim(),
        preferred: _preferred,
        sourceId: _local ? null : _sourceId,
        bookUrl: _local ? null : _url.text.trim(),
        localBookId: _local ? _localId : null,
        aliases: _local ? const [] : List.unmodifiable(_aliases),
        externalIds: List.unmodifiable(_ids),
      );
      final saved = await _review(
        context,
        widget.owner,
        widget.state,
        widget.original,
        draft,
        _books,
      );
      if (mounted && saved != null) Navigator.pop(context, saved);
    } catch (error) {
      if (!mounted) return;
      _stale = ProviderLinkFailure.reason(error) == ProviderLinkIssue.stale;
      notify(context, _issue(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(
    TextEditingController field,
    String label,
    int limit, {
    String? hint,
    bool url = false,
  }) => Padding(
    padding: const EdgeInsets.only(top: Space.md),
    child: TextField(
      key: ObjectKey(field),
      controller: field,
      maxLength: limit,
      keyboardType: url ? TextInputType.url : TextInputType.text,
      textDirection: url ? TextDirection.ltr : null,
      textInputAction: TextInputAction.next,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: label,
        helperText: hint,
        helperMaxLines: 5,
        counterText: '',
      ),
      onChanged: (_) {
        if (!_dirty) setState(() => _dirty = true);
      },
    ),
  );

  Widget _source(BuildContext context) => StreamBuilder<void>(
    stream: _registry.changes,
    builder: (context, _) {
      final s = context.l10n;
      final installed = _registry.entries
          .where((row) => row.enabled && !row.source.extractorOnly)
          .toList();
      final selected = installed.where((row) => row.source.id == _sourceId);
      return DropdownButtonFormField<String>(
        key: ValueKey((_sourceId, selected.isNotEmpty)),
        initialValue: selected.isEmpty ? null : _sourceId,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: s.source,
          helperText: selected.isEmpty && _sourceId != null
              ? s.providerMissing
              : installed.isEmpty
              ? s.noSources
              : null,
          helperMaxLines: 3,
        ),
        items: [
          for (final row in installed)
            DropdownMenuItem(
              value: row.source.id,
              child: Text(
                [row.source.name, row.source.base.host].join(' · '),
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: _chooseSource,
      );
    },
  );

  Widget _list(
    String title,
    List<String> values,
    Future<void> Function([int?]) edit,
    void Function(int) remove,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        trailing: values.length < 8
            ? IconButton(
                tooltip: context.l10n.add,
                icon: const Icon(Icons.add_rounded),
                onPressed: () => edit(),
              )
            : null,
      ),
      for (final (index, value) in values.indexed)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(value, maxLines: 3, overflow: TextOverflow.ellipsis),
          onTap: () => edit(index),
          trailing: IconButton(
            tooltip: context.l10n.remove,
            icon: const Icon(Icons.close_rounded),
            onPressed: () => _edit(() => remove(index)),
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final kinds = _kinds(s);
    final custom = _customKind ?? !kinds.containsKey(_kind.text);
    return PopScope<ProviderState>(
      canPop: !_busy && !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.original == null
                ? s.providerAddEdition
                : s.providerEditEdition,
          ),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: AbsorbPointer(
                absorbing: _busy,
                child: ListView(
                  padding: Space.sheet,
                  children: [
                    SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(
                          value: true,
                          label: Text(s.providerLocalBook),
                        ),
                        ButtonSegment(value: false, label: Text(s.source)),
                      ],
                      selected: {_local},
                      onSelectionChanged: (values) =>
                          _edit(() => _local = values.single),
                    ),
                    const SizedBox(height: Space.md),
                    if (_local)
                      ActionTile(
                        icon: Icons.library_books_outlined,
                        title:
                            _books[_localId]?.title ??
                            s.shelfBookMissing(_localId),
                        subtitle: [
                          '#${s.formatNumber(_localId)}',
                          if (_books[_localId]?.author case final author?
                              when author.isNotEmpty)
                            author,
                        ].join(' · '),
                        onTap: _chooseBook,
                      )
                    else ...[
                      _source(context),
                      _field(
                        _url,
                        s.providerBookUrl,
                        4096,
                        hint: s.providerAliasHint,
                        url: true,
                      ),
                      if (widget.owner.repository
                          case final ProviderIdentityRepository hints)
                        _ProviderHints(
                          repository: hints,
                          registry: _registry,
                          url: _url,
                          sourceId: _sourceId,
                          builder: _hintChoices,
                        ),
                      _list(
                        s.providerAliases,
                        _aliases,
                        _alias,
                        _aliases.removeAt,
                      ),
                    ],
                    _field(_title, s.title, 512),
                    const SizedBox(height: Space.md),
                    DropdownButtonFormField<String>(
                      key: ValueKey(custom ? '' : _kind.text),
                      initialValue: custom ? '' : _kind.text,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: s.providerKind),
                      items: [
                        for (final entry in kinds.entries)
                          DropdownMenuItem(
                            value: entry.key,
                            child: Text(entry.value),
                          ),
                        DropdownMenuItem(
                          value: '',
                          child: Text(s.readingRuleCustom),
                        ),
                      ],
                      onChanged: (kind) {
                        if (kind == null) return;
                        _edit(() {
                          _customKind = kind.isEmpty;
                          _kind.text = kind;
                        });
                      },
                    ),
                    if (custom)
                      _field(
                        _kind,
                        s.providerKind,
                        32,
                        hint: s.providerKindHint,
                      ),
                    _field(_language, s.language, 35),
                    _field(_group, s.providerGroup, 128),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.providerPreferred),
                      subtitle: Text(s.providerPreferredHint),
                      value: _preferred,
                      onChanged: (value) => _edit(() => _preferred = value),
                    ),
                    _list(
                      s.providerIdentifiers,
                      _ids.map((id) => _identifier(s, id)).toList(),
                      _external,
                      _ids.removeAt,
                    ),
                    const SizedBox(height: Space.md),
                    if (_busy) const LinearProgressIndicator(),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: Text(_stale ? s.refresh : s.providerReview),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<ProviderIdentifier?> _askIdentifier(
  BuildContext context, {
  ProviderIdentifier? initial,
  bool lookup = false,
}) {
  var scheme = initial?.scheme ?? 'isbn';
  var value = initial?.value ?? '';
  return showDialog<ProviderIdentifier>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        void confirm() {
          if (value.trim().isEmpty) return;
          Navigator.pop(context, (scheme: scheme, value: value.trim()));
        }

        return AlertDialog(
          scrollable: true,
          title: Text(lookup ? s.providerLookup : s.providerIdentifier),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: scheme,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: s.providerIdentifierScheme,
                ),
                items: [
                  for (final entry in _schemes(s).entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    ),
                ],
                onChanged: (next) {
                  if (next != null) update(() => scheme = next);
                },
              ),
              const SizedBox(height: Space.md),
              TextFormField(
                autofocus: true,
                initialValue: initial?.value ?? '',
                maxLength: 64,
                autocorrect: false,
                enableSuggestions: false,
                textDirection: TextDirection.ltr,
                textInputAction: lookup
                    ? TextInputAction.search
                    : TextInputAction.done,
                decoration: InputDecoration(
                  labelText: s.providerIdentifier,
                  counterText: '',
                ),
                onChanged: (next) => update(() => value = next),
                onFieldSubmitted: (_) => confirm(),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: value.trim().isEmpty ? null : confirm,
              child: Text(lookup ? s.search : s.done),
            ),
          ],
        );
      },
    ),
  );
}

typedef _Window = ({List<int> ids, List<Book> rows, int offset});

class _BookPicker extends StatefulWidget {
  const _BookPicker({required this.library, required this.selected});
  final ShelfQueries library;
  final Book? selected;

  @override
  State<_BookPicker> createState() => _BookPickerState();
}

class _BookPickerState extends State<_BookPicker> {
  static const _pageSize = 32;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  late bool _archived = widget.selected?.archived ?? false;
  String _submitted = '';
  Timer? _typing;
  late Future<_Window> _window = _search();
  List<int>? _pageIds;
  int _offset = 0;

  Future<_Window> _search() async {
    final view = ShelfView();
    final snapshot = await widget.library.queryShelf(
      _archived ? view.archive : view,
      search: _submitted,
      limit: _pageSize,
    );
    final first = snapshot.ids.take(_pageSize);
    if (!listEquals(first.toList(), snapshot.items.map((b) => b.id).toList())) {
      throw const StaleShelf();
    }
    return (ids: snapshot.ids, rows: snapshot.items, offset: 0);
  }

  Future<_Window> _page(List<int> ids, int start) async {
    final page = ids.sublist(
      start,
      (start + _pageSize).clamp(start, ids.length),
    );
    final books = await widget.library.shelfPage(page);
    if (!listEquals(page, books.map((b) => b.id).toList())) {
      throw const StaleShelf();
    }
    return (ids: ids, rows: books, offset: start);
  }

  bool _current(Future<_Window> window) =>
      mounted &&
      identical(window, _window) &&
      _query.text.trim() == _submitted &&
      ModalRoute.isCurrentOf(context) == true;

  void _load([List<int>? ids, int start = 0, bool typing = false]) {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    _typing?.cancel();
    _submitted = _query.text.trim();
    _pageIds = ids;
    _offset = start;
    if (!typing) FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _window = ids == null ? _search() : _page(ids, start));
  }

  void _changed(String value) {
    _typing?.cancel();
    setState(() {});
    if (value.trim() == _submitted) return;
    _typing = Timer(const Duration(milliseconds: 300), () {
      _load(null, 0, true);
    });
  }

  Future<void> _jump(Future<_Window> window, _Window data, int pages) async {
    if (!_current(window)) return;
    final s = context.l10n;
    int? page;
    final input = await showInputPrompt(
      context,
      title: s.imageReaderJump,
      action: s.imageReaderJump,
      hint: s.imageReaderRange(pages),
      fields: [
        PromptField(
          'library-page',
          s.imageReaderNumber,
          keyboardType: TextInputType.number,
        ),
      ],
      submit: (values) async {
        final number = positiveInteger(values.single);
        if (number == null || number > pages) throw const FormatException();
        page = number;
      },
      errorText: (strings, _) => strings.imageReaderRange(pages),
    );
    if (input == null || page == null || !_current(window)) return;
    final offset = (page! - 1) * _pageSize;
    if (offset != data.offset) _load(data.ids, offset);
  }

  @override
  void dispose() {
    _typing?.cancel();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Window>(
    future: _window,
    builder: (context, snapshot) {
      final s = context.l10n;
      final pending = _submitted != _query.text.trim();
      final window = _window;
      final data = !pending && snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      final rows = data?.rows ?? const <Book>[];
      final selected = widget.selected;
      final failed =
          !pending &&
          snapshot.connectionState == ConnectionState.done &&
          snapshot.hasError;
      final pages = ((data?.ids.length ?? 0) + _pageSize - 1) ~/ _pageSize;
      return ListView.builder(
        controller: _scroll,
        padding: Space.sheet,
        itemCount: rows.length + 2,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (selected != null) ...[
                  Text(
                    s.bookFlowPickerSelected(
                      s.bookFlowLibraryBook(selected.id, selected.title),
                    ),
                    style: Theme.of(context).textTheme.labelLarge,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: Space.sm),
                ],
                TextField(
                  controller: _query,
                  maxLength: 128,
                  textInputAction: TextInputAction.search,
                  onChanged: _changed,
                  onSubmitted: (_) => _load(),
                  decoration: InputDecoration(
                    labelText: s.shelfSearch,
                    counterText: '',
                    suffixIcon: _query.text.isEmpty
                        ? IconButton(
                            tooltip: s.search,
                            icon: const Icon(Icons.search_rounded),
                            onPressed: () => _load(),
                          )
                        : IconButton(
                            tooltip: s.clearSearch,
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () {
                              _query.clear();
                              _load();
                            },
                          ),
                  ),
                ),
                FilterChip(
                  selected: _archived,
                  label: Text(s.organizeArchived),
                  onSelected: (value) {
                    _archived = value;
                    _load();
                  },
                ),
                if (failed) ...[
                  Semantics(liveRegion: true, child: Text(s.shelfLoadFailed)),
                  TextButton(
                    onPressed: () {
                      if (!_current(window)) return;
                      if (snapshot.error is StaleShelf) {
                        _load();
                      } else {
                        _load(_pageIds, _offset);
                      }
                    },
                    child: Text(s.retry),
                  ),
                ] else if (data == null)
                  const LinearProgressIndicator()
                else if (rows.isEmpty)
                  Text(s.noResultsFound)
                else if (pages > 1)
                  TextButton.icon(
                    onPressed: () => _jump(window, data, pages),
                    icon: const Icon(Icons.find_in_page_outlined),
                    label: Text(
                      s.imageReaderPage(data.offset ~/ _pageSize + 1, pages),
                    ),
                  ),
              ],
            );
          }
          if (index > rows.length) {
            if (data == null) return const SizedBox.shrink();
            final start = data.offset;
            return Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                if (start > 0)
                  TextButton(
                    onPressed: () {
                      if (_current(window)) _load(data.ids, start - _pageSize);
                    },
                    child: Text(s.migrationPickerPrevious),
                  ),
                if (start + _pageSize < data.ids.length)
                  TextButton(
                    onPressed: () {
                      if (_current(window)) _load(data.ids, start + _pageSize);
                    },
                    child: Text(s.nextPage),
                  ),
              ],
            );
          }
          final book = rows[index - 1];
          return ListTile(
            key: ValueKey(book.id),
            selected: selected?.id == book.id,
            trailing: selected?.id == book.id
                ? const Icon(Icons.check_circle_rounded)
                : null,
            title: Text(book.title),
            subtitle: Text(
              [
                if (book.author.isNotEmpty) book.author,
                '#${s.formatNumber(book.id)}',
                if (book.sourceLanguage case final language?
                    when language.isNotEmpty)
                  language,
                if (book.downloaded case final downloaded?)
                  s.shelfBadge(
                    s.downloadedChapters,
                    s.formatNumber(downloaded),
                  ),
              ].join(' · '),
            ),
            onTap: () {
              if (!_current(window)) return;
              Navigator.pop(context, book);
            },
          );
        },
      );
    },
  );
}
