part of 'wasm_backend_native.dart';

SourceAccountInfo? _accountInfo(wire.SourceAccountInfo? row) => row == null
    ? null
    : (
        review: row.review,
        clientId: row.clientId,
        scopes: List<String>.unmodifiable(row.scopes),
        connected: row.connected,
        canRenew: row.canRenew,
      );

mixin _DeviceAccounts implements SourceAccounts {
  Future<String> _dir();
  Future<List<SourceRequestAccess>> requestAccess(Source source);
  int get _accessGeneration;
  void Function(String)? get onSessionChanged;

  static const _denied = SourceFailure(
    SourceIssue.permissionDenied,
    operation: SourceOperation.access,
  );

  Future<T> _accountAction<T>(
    Source source,
    SourceRequestAccess row,
    bool Function() approved,
    Future<T> Function(
      String dir,
      wire.WasmSourceSelection selection,
      String review,
    )
    run, {
    bool continuing = false,
    bool notify = false,
  }) async {
    final generation = _accessGeneration;
    bool active() => generation == _accessGeneration && approved();
    try {
      final account = row.account;
      if (account == null || !row.canUseToken || !active()) throw _denied;
      final rows = await requestAccess(source);
      if (!rows.any(
        (current) => continuing
            ? current.origin == row.origin &&
                  current.account?.review == account.review
            : sameSourceRequest(current, row),
      )) {
        throw const SourceFailure(SourceIssue.staleModule);
      }
      final dir = await _dir();
      if (!active()) throw _denied;
      final result = await run(dir, wasmSelection(source), account.review);
      if (!active()) {
        if (result is SourceAccountPrompt) {
          await cancelSignIn(source, result.attempt);
        }
        throw _denied;
      }
      if (notify) onSessionChanged?.call(source.id);
      return result;
    } catch (error, stack) {
      final failure = sourceAdapterFailure(SourceOperation.access, error);
      Error.throwWithStackTrace(
        SourceFailure(failure.issue, operation: SourceOperation.access),
        stack,
      );
    }
  }

  @override
  Future<SourceAccountPrompt> beginSignIn(
    Source source,
    SourceRequestAccess row, {
    required bool allowRenewal,
    required bool Function() approved,
  }) => _accountAction<SourceAccountPrompt>(source, row, approved, (
    dir,
    selection,
    review,
  ) async {
    final prompt = await api.wasmSourceBeginSignIn(
      dir: dir,
      selection: selection,
      origin: row.origin,
      review: review,
      allowRenewal: allowRenewal,
      consent: true,
    );
    final website = Uri.tryParse(prompt.website);
    if (website == null ||
        website.scheme != 'https' ||
        !website.hasAuthority ||
        website.origin != row.origin ||
        website.userInfo.isNotEmpty ||
        website.hasQuery ||
        website.hasFragment) {
      await cancelSignIn(source, prompt.attempt);
      throw _denied;
    }
    return (
      attempt: prompt.attempt,
      code: prompt.code,
      website: website,
      waitSeconds: prompt.waitSeconds,
      expiresSeconds: prompt.expiresSeconds,
    );
  });

  @override
  Future<SourceAccountResult> finishSignIn(
    Source source,
    SourceRequestAccess row,
    String attempt, {
    required bool Function() approved,
  }) async {
    final result = await _accountAction<SourceAccountResult>(
      source,
      row,
      approved,
      (dir, selection, review) async {
        final state = await api.wasmSourceFinishSignIn(
          dir: dir,
          selection: selection,
          origin: row.origin,
          review: review,
          attempt: attempt,
          consent: true,
        );
        return (connected: state.connected, waitSeconds: state.waitSeconds);
      },
      continuing: true,
    );
    if (result.connected) onSessionChanged?.call(source.id);
    return result;
  }

  @override
  Future<void> cancelSignIn(Source source, String attempt) async {
    try {
      await api.wasmSourceCancelSignIn(
        dir: await _dir(),
        selection: wasmSelection(source),
        attempt: attempt,
      );
    } catch (_) {
      // A late cancellation has no local output. The host expires unclaimed codes.
    }
  }

  @override
  Future<void> renewSignIn(
    Source source,
    SourceRequestAccess row, {
    required bool Function() approved,
  }) => _accountAction<void>(source, row, approved, (dir, selection, review) {
    if (row.account?.canRenew != true) throw _denied;
    return api.wasmSourceRenewSignIn(
      dir: dir,
      selection: selection,
      origin: row.origin,
      review: review,
      consent: true,
    );
  }, notify: true);

  @override
  Future<void> forgetSignIn(
    Source source,
    SourceRequestAccess row, {
    required bool Function() approved,
  }) => _accountAction<void>(
    source,
    row,
    approved,
    (dir, selection, review) => api.wasmSourceForgetSignIn(
      dir: dir,
      selection: selection,
      origin: row.origin,
      review: review,
      consent: true,
    ),
    notify: true,
  );
}
