part of 'reader_page.dart';

/// Keep the launching route current for shelf and resume ownership checks.
/// Only a slow catalog needs a focusable surface and a local Back action.
class _ChapterOpening {
  _ChapterOpening(this.route, this.gate, this.settings, this.owns) {
    _pending[route] = this;
    gate?.addListener(_check);
    settings.addListener(_check);
    route.animation?.addStatusListener(_routeChanged);
    route.secondaryAnimation?.addStatusListener(_routeChanged);
    FocusManager.instance.addListener(_check);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state != AppLifecycleState.resumed) cancel();
      },
    );
    _delay = Timer(const Duration(milliseconds: 350), _show);
  }

  static final _pending = Expando<_ChapterOpening>();
  static void cancelOn(ModalRoute<dynamic> route) => _pending[route]?.cancel();

  final ModalRoute<dynamic> route;
  final SecurityController? gate;
  final ReadingPreferences settings;
  final bool Function() owns;
  final _cancelled = Completer<void>();
  late final AppLifecycleListener _lifecycle;
  late final Timer _delay;
  LocalHistoryEntry? _back;
  OverlayEntry? _entry;
  FocusNode? _previous;
  FocusNode? _cancelFocus;
  bool _disposed = false;

  bool current() {
    if (_cancelled.isCompleted) return false;
    if (owns()) return true;
    cancel();
    return false;
  }

  // Legacy contents and linked-book reads have no interruptible operation.
  // Release the caller immediately while still handling their late errors.
  Future<T?> waitFor<T>(Future<T> read) =>
      Future.any<T?>([read, _cancelled.future.then<T?>((_) => null)]);

  void _routeChanged(AnimationStatus _) => _check();

  void _check() {
    if (!_disposed) current();
  }

  void cancel() {
    if (_disposed) return;
    _cancelled.complete();
    dispose();
  }

  void _show() {
    if (!current()) return;
    final overlay = route.navigator?.overlay;
    if (overlay == null || !overlay.mounted || route.overlayEntries.isEmpty) {
      cancel();
      return;
    }
    _previous = FocusManager.instance.primaryFocus;
    final focus = _cancelFocus = FocusNode();
    final back = _back = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: cancel,
    );
    route.addLocalHistoryEntry(back);
    final entry = _entry = OverlayEntry(builder: _progress);
    overlay.insert(entry, above: route.overlayEntries.last);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed && entry.mounted && current()) focus.requestFocus();
    });
  }

  Widget _progress(BuildContext context) {
    final s = context.l10n;
    return BlockSemantics(
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): cancel},
        child: FocusScope(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ModalBarrier(
                color: Theme.of(context).colorScheme.scrim
                    .withValues(alpha: .32),
                onDismiss: cancel,
                semanticsLabel: s.cancel,
              ),
              AlertDialog(
                scrollable: true,
                icon: const Center(child: LoadingSpinner()),
                content: Semantics(
                  liveRegion: true,
                  child: Text(
                    s.imageReaderLoadingChapters,
                    textAlign: TextAlign.center,
                  ),
                ),
                actions: [
                  TextButton(
                    focusNode: _cancelFocus,
                    onPressed: cancel,
                    child: Text(s.cancel),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void dispose({bool restoreFocus = true}) {
    if (_disposed) return;
    _disposed = true;
    _pending[route] = null;
    _delay.cancel();
    _lifecycle.dispose();
    FocusManager.instance.removeListener(_check);
    route.animation?.removeStatusListener(_routeChanged);
    route.secondaryAnimation?.removeStatusListener(_routeChanged);
    gate?.removeListener(_check);
    settings.removeListener(_check);
    _back?.remove();
    _entry?.remove();
    _entry?.dispose();
    _cancelFocus?.dispose();
    final previous = _previous;
    if (restoreFocus &&
        previous != null &&
        previous.context?.mounted == true &&
        owns() &&
        previous.canRequestFocus &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      previous.requestFocus();
    }
  }
}
