import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/linked_library.dart';
import '../../library/domain/library.dart';
import '../../library/domain/shelf/shelf_queries.dart' show StaleShelf;
import '../../library/domain/shelf/shelf_view.dart';
import '../../library/presentation/book_cover.dart';
import '../../library/presentation/book_lookup.dart';
import '../../library/presentation/book_page.dart';
import '../../preferences/presentation/leaderboard_refresh_tile.dart';
import '../../security/security_controller.dart';
import '../../statistics/domain/statistics.dart';
import '../../statistics/presentation/draft_guard.dart'
    show StatisticsDraftGuard;
import '../../storage/presentation/sync_backup_page.dart';
import '../../storage/storage_scope.dart';
import '../community_services.dart';
import '../project_links.dart';
import 'feature_store_page.dart' show SpiritStonesWalletPage;
import 'community_controls.dart';
import 'discord_share.dart' show shareDiscordActivity;

part 'profile_activity.dart';
part 'profile_header.dart';
part 'hall_reader_detail.dart';
part 'donation_standing.dart';

enum _ProfileAction { social, edit, refresh, password, signOut }

const _changedReader = CommunityBackendException(
  CommunityIssue.stale,
  operation: 'profile',
);

bool _matchesReader(
  CommunityReviewApproval review,
  CloudProfile profile,
  SyncConfig project,
) =>
    review.destination == project.authUrl &&
    (review.account == profile.id || review.account == profile.email);

// The same repository can outlive a project or account change. Check the
// redacted local configuration before asking for a private identity again.
Future<void> _requireProject(SyncConfigStore store, SyncConfig expected) async {
  final SyncConfig config;
  try {
    config = await store.load();
  } catch (_) {
    throw const CommunityBackendException(
      CommunityIssue.storage,
      operation: 'profile',
    );
  }
  if (config.revision != expected.revision ||
      config.configured != expected.configured ||
      config.requiresReview != expected.requiresReview ||
      config.authUrl != expected.authUrl ||
      config.readingUrl != expected.readingUrl) {
    throw _changedReader;
  }
}

Future<void> _requireReader({
  required SyncConfigStore store,
  required SyncConfig project,
  required CommunityRepository repository,
  required CloudProfile profile,
  required bool Function() current,
}) async {
  await _requireProject(store, project);
  if (!current()) throw _changedReader;
  final owner = await repository.getCurrentProfile();
  if (!current() || owner?.id != profile.id) throw _changedReader;
  await _requireProject(store, project);
  if (!current()) throw _changedReader;
}

// Keep the shared prompt open with its original draft when review is declined.
class _ResumeProfileDraft implements Exception {
  const _ResumeProfileDraft();
}

Future<bool?> _showProfileEditor(
  BuildContext context, {
  required String title,
  required String hint,
  required String action,
  required List<PromptField> fields,
  required Future<void> Function(List<String>) submit,
}) {
  final values = [for (final field in fields) field.initial];
  var busy = false;
  var saved = false;
  Object? failure;
  return showDialog<bool>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (dialog, update) {
        final s = dialog.l10n;
        Future<void> review() async {
          if (busy) return;
          update(() {
            busy = true;
            failure = null;
          });
          try {
            await submit(List.unmodifiable(values));
            if (dialog.mounted) update(() => saved = true);
          } catch (error) {
            if (!dialog.mounted) return;
            update(() {
              busy = false;
              if (error is! _ResumeProfileDraft) failure = error;
            });
          }
        }

        return StatisticsDraftGuard<bool>(
          dirty: fields.indexed.any(
            (item) => values[item.$1] != item.$2.initial,
          ),
          busy: busy,
          savedResult: saved ? true : null,
          child: AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.all(Space.md),
            title: Text(title),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(hint),
                for (final (index, field) in fields.indexed)
                  Padding(
                    padding: const EdgeInsets.only(top: Space.md),
                    child: TextFormField(
                      key: ValueKey(field.key),
                      initialValue: field.initial,
                      readOnly: busy,
                      maxLines: field.lines,
                      obscureText: field.secret,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: field.keyboardType,
                      textDirection:
                          field.secret ||
                              field.keyboardType == TextInputType.url
                          ? TextDirection.ltr
                          : null,
                      textInputAction: field.lines > 1
                          ? TextInputAction.newline
                          : index == fields.length - 1
                          ? TextInputAction.done
                          : TextInputAction.next,
                      onChanged: (value) => update(() {
                        values[index] = value;
                        failure = null;
                      }),
                      decoration: InputDecoration(labelText: field.label),
                    ),
                  ),
                if (failure case final error?)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      communityErrorText(s, error),
                      style: TextStyle(
                        color: Theme.of(dialog).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.maybePop(dialog),
                child: Text(s.cancel),
              ),
              FilledButton(
                onPressed: busy ? null : review,
                child: Text(busy ? s.loading : action),
              ),
            ],
          ),
        );
      },
    ),
  );
}

enum _PasswordError { different, confirmation }

Future<void> showCloudProfilePage(
  BuildContext context, {
  CommunityRepository? repository,
  LibraryRepository? library,
}) => openCommunityPage(
  context,
  repository,
  ({required CommunityRepository repository}) =>
      CloudProfilePage(repository: repository, library: library),
);

Future<void> showCommunityLeaderboardPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, CommunityLeaderboardPage.new);

Future<void> showSpiritStonesPage(
  BuildContext context, {
  CommunityRepository? repository,
  LibraryRepository? library,
}) => openCommunityPage(
  context,
  repository,
  ({required CommunityRepository repository}) => SpiritStonesWalletPage(
    repository: repository,
    onSignIn: (context) =>
        showCloudProfilePage(context, repository: repository, library: library),
  ),
);

class CloudProfilePage extends StatefulWidget {
  const CloudProfilePage({super.key, required this.repository, this.library});

  final CommunityRepository repository;
  final LibraryRepository? library;

  @override
  State<CloudProfilePage> createState() => _CloudProfilePageState();
}

class _CloudProfilePageState extends State<CloudProfilePage>
    with CommunitySubmissionPrompt<CloudProfilePage> {
  var _discussion = _ProfileDiscussion();
  Object? _privacyScope;
  int _loadRevision = 0;
  int _accountConnection = 0;
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();

  CloudProfile? _profile;
  List<RemoteAchievementItem> _achievements = const [];
  SyncConfig _syncConfig = const SyncConfig();
  SyncConfigStore? _store;
  bool _loading = true;
  bool _readFailed = false;
  bool _busy = false;
  bool _createAccountMode = false;
  CommunityIssue? _error;
  CommunityIssue? _achievementsIssue;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final store =
        AppServicesScope.maybeOf(context)?.syncConfig ?? syncConfigStore;
    if (!identical(store, _store)) {
      _store = store;
      _replaceAccountOwner();
    }
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final scope = (
      security,
      security?.coverSession,
      security?.sealed,
      reading,
      reading?.incognito,
    );
    if (_privacyScope != scope) {
      _privacyScope = scope;
      _discussion = _ProfileDiscussion()..owner = _profile?.id;
    }
  }

  void _clearAccount() {
    _discussion = _ProfileDiscussion();
    _profile = null;
    _achievements = const [];
    _achievementsIssue = null;
    _passwordCtrl.clear();
    _emailCtrl.clear();
    _usernameCtrl.clear();
    _createAccountMode = false;
  }

  @override
  void didUpdateWidget(CloudProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.repository, oldWidget.repository)) return;
    _replaceAccountOwner();
  }

  void _replaceAccountOwner() {
    ++_accountConnection;
    invalidateCommunityPrompt();
    _clearAccount();
    _busy = false;
    _syncConfig = const SyncConfig();
    unawaited(_load());
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _usernameCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool forceRefresh = false}) async {
    final revision = ++_loadRevision;
    final repository = widget.repository;
    final store = _store!;
    bool current() =>
        mounted &&
        revision == _loadRevision &&
        identical(store, _store) &&
        identical(repository, widget.repository);
    setState(() {
      _loading = true;
      _readFailed = false;
      _error = null;
      _achievementsIssue = null;
    });
    try {
      final sync = await store.load();
      if (!current()) return;
      if (!sync.configured || _syncConfig.authUrl != sync.authUrl) {
        // Never offer credentials typed for the previous project to the new
        // one. An unrelated backup preference change keeps the draft intact.
        _clearAccount();
        _syncConfig = sync;
      } else if (_syncConfig.revision != sync.revision) {
        _discussion = _ProfileDiscussion();
      }
      CloudProfile? profile;
      List<RemoteAchievementItem> achievements = const [];
      if (sync.configured) {
        profile = await repository.getCurrentProfile(
          forceRefresh: forceRefresh,
        );
        if (!current()) return;
        if (profile != null) {
          try {
            achievements = await repository.fetchAchievements();
          } catch (error) {
            if (!current()) return;
            final issue = communityIssue(error);
            if (issue == CommunityIssue.signedOut ||
                issue == CommunityIssue.credentials ||
                issue == CommunityIssue.stale) {
              rethrow;
            }
            _achievementsIssue = issue;
          }
          if (!current()) return;
          await _requireReader(
            store: store,
            project: sync,
            repository: repository,
            profile: profile,
            current: current,
          );
        } else {
          await _requireProject(store, sync);
        }
      }
      if (!current()) return;
      setState(() {
        if (profile == null || _discussion.owner != profile.id) {
          _discussion = _ProfileDiscussion();
        }
        _discussion.owner = profile?.id;
        _syncConfig = sync;
        _profile = profile;
        _achievements = achievements;
        _loading = false;
      });
    } on CommunityBackendException catch (err) {
      if (!current()) return;
      setState(() {
        _error = err.issue;
        _readFailed =
            err.issue != CommunityIssue.signedOut &&
            err.issue != CommunityIssue.credentials;
        if (err.issue != CommunityIssue.timeout &&
            err.issue != CommunityIssue.busy &&
            err.issue != CommunityIssue.unavailable) {
          _clearAccount();
        }
        _profile = null;
        _achievements = const [];
        _loading = false;
      });
    } catch (_) {
      if (!current()) return;
      setState(() {
        _error = CommunityIssue.storage;
        _readFailed = true;
        _clearAccount();
        _loading = false;
      });
    }
  }

  CommunityAuthTarget? get _authTarget {
    final url = _syncConfig.authUrl;
    if (!_syncConfig.configured || url == null || url.isEmpty) return null;
    return (revision: _syncConfig.revision, url: url);
  }

  Future<void> _requireProfile(CloudProfile profile, bool Function() current) =>
      _requireReader(
        store: _store!,
        project: _syncConfig,
        repository: widget.repository,
        profile: profile,
        current: current,
      );

  Future<void> _submitAuth() async {
    final target = _authTarget;
    if (_busy || _loading || target == null) return;
    final repository = widget.repository;
    final connection = _accountConnection;
    final store = _store!;
    final project = _syncConfig;
    bool sameRepository() =>
        connection == _accountConnection &&
        identical(repository, widget.repository);
    setState(() {
      _discussion = _ProfileDiscussion();
      _busy = true;
      _error = null;
    });
    try {
      if (_createAccountMode) {
        final created = await repository.signUp(
          target: target,
          email: _emailCtrl.text,
          password: _passwordCtrl.text,
          username: _usernameCtrl.text,
        );
        if (!mounted || !sameRepository()) return;
        await _requireProject(store, project);
        if (!mounted || !sameRepository()) return;
        _passwordCtrl.clear();
        if (created == null) {
          notify(context, context.l10n.communityAccountCreated);
          setState(() => _createAccountMode = false);
        } else {
          setState(() => _profile = created);
          notify(
            context,
            context.l10n.communitySignedUp(context.l10n.accountName(created)),
          );
        }
      } else {
        final signed = await repository.signIn(
          target: target,
          email: _emailCtrl.text,
          password: _passwordCtrl.text,
        );
        if (!mounted || !sameRepository()) return;
        await _requireProject(store, project);
        if (!mounted || !sameRepository()) return;
        _passwordCtrl.clear();
        setState(() => _profile = signed);
        notify(
          context,
          context.l10n.communitySignedIn(context.l10n.accountName(signed)),
        );
      }
      if (_profile != null) await _load();
    } on CommunityBackendException catch (err) {
      if (mounted && sameRepository()) setState(() => _error = err.issue);
    } finally {
      if (mounted && sameRepository()) setState(() => _busy = false);
    }
  }

  Future<void> _sendReset() async {
    final target = _authTarget;
    if (_busy || _loading || target == null) return;
    final connection = _accountConnection;
    final repository = widget.repository;
    bool current() =>
        mounted &&
        connection == _accountConnection &&
        identical(repository, widget.repository) &&
        _authTarget == target;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await repository.sendPasswordReset(_emailCtrl.text, target: target);
      if (!current()) return;
      await _requireProject(_store!, _syncConfig);
      if (mounted && current() && ModalRoute.isCurrentOf(context) == true) {
        notify(context, context.l10n.communityResetSent);
      }
    } on CommunityBackendException catch (err) {
      if (current()) setState(() => _error = err.issue);
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _checkIn() async {
    final profile = _profile;
    if (_busy || _loading || profile == null) return;
    final revision = _loadRevision;
    final repository = widget.repository;
    await claimCommunityReward(
      repository: repository,
      current: () =>
          revision == _loadRevision &&
          identical(repository, widget.repository) &&
          identical(profile, _profile),
      busy: (value) => _busy = value,
      invalidate: (issue) {
        _clearAccount();
        _error = issue;
      },
      reload: () => _load(forceRefresh: true),
    );
  }

  Future<ProfileSocial> _readActivity(
    ProfileActivity activity,
    CloudProfile profile,
    bool Function() current,
  ) async {
    final store = _store!;
    final project = _syncConfig;
    await _requireProject(store, project);
    if (!current()) throw _changedReader;
    final ProfileSocial data;
    try {
      data = await activity.social(profile.id);
    } catch (_) {
      // Keep an offline page only while the local project is unchanged.
      if (current()) await _requireProject(store, project);
      rethrow;
    }
    if (!current()) throw _changedReader;
    await _requireProfile(profile, current);
    return data;
  }

  Future<void> _evaluateAchievements() async {
    final profile = _profile;
    if (_busy || _loading || profile == null) return;
    final connection = _accountConnection;
    final repository = widget.repository;
    final project = _syncConfig;
    final discussion = _discussion;
    // A concurrent social request can invalidate the account during review.
    bool current() =>
        mounted &&
        connection == _accountConnection &&
        identical(repository, widget.repository) &&
        identical(profile, _profile) &&
        identical(discussion, _discussion);
    setState(() => _busy = true);
    try {
      final s = context.l10n;
      final approval = await reviewCommunitySubmission(
        repository: repository,
        kind: 'achievements',
        current: current,
        matchesReview: (review) => _matchesReader(review, profile, project),
        title: s.communityEvaluateAchievements,
        hint: s.communityEvaluateHint,
        action: s.communityEvaluateAchievements,
      );
      if (approval == null || !current()) return;
      await _requireProfile(profile, current);
      if (!mounted ||
          !current() ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final unlocked = await repository.evaluateAchievements(
        approval: approval,
      );
      if (!mounted || !current()) return;
      notify(
        context,
        unlocked.isEmpty
            ? context.l10n.communityNoUnlocks
            : context.l10n.communityUnlocked(unlocked.length),
      );
      await _load(forceRefresh: true);
    } on CommunityBackendException catch (err) {
      if (mounted && current()) {
        if (err.issue == CommunityIssue.stale ||
            err.issue == CommunityIssue.signedOut) {
          setState(() {
            _clearAccount();
            _error = err.issue;
          });
          return;
        }
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted && connection == _accountConnection) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _signOut() async {
    if (_busy) return;
    final repository = widget.repository;
    final discussion = _discussion;
    if (discussion.draft.isNotEmpty) {
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.signOut,
        s.libraryCareDiscardComment,
        action: s.signOut,
      );
      if (!mounted ||
          !approved ||
          _busy ||
          _loading ||
          !identical(repository, widget.repository) ||
          !identical(discussion, _discussion) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
    }
    final revision = ++_loadRevision;
    bool current() =>
        mounted &&
        revision == _loadRevision &&
        identical(repository, widget.repository);
    setState(() => _busy = true);
    try {
      await repository.signOut();
      if (!mounted || !current()) return;
      setState(() {
        _clearAccount();
        _error = null;
      });
      notify(context, context.l10n.communitySignedOut);
    } on CommunityBackendException catch (err) {
      if (mounted && current()) {
        if (err.issue == CommunityIssue.signedOut ||
            err.issue == CommunityIssue.stale) {
          setState(_clearAccount);
        }
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _changePassword(
    CloudProfile profile,
    AccountPassword account,
  ) async {
    if (_busy) return;
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool active() =>
        mounted &&
        identical(_profile, profile) &&
        identical(account, widget.repository) &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!active()) return;
    final changed = await showInputPrompt(
      context,
      title: s.accountPasswordChange,
      hint: s.accountPasswordPrompt(
        profile.email.isEmpty ? s.accountName(profile) : profile.email,
      ),
      action: s.accountPasswordChange,
      fields: [
        PromptField(
          'profile-password-current',
          s.accountPasswordCurrent,
          secret: true,
        ),
        PromptField(
          'profile-password-next',
          s.accountPasswordNext,
          secret: true,
        ),
        PromptField('profile-password-repeat', s.confirmPassword, secret: true),
      ],
      submit: (values) async {
        if (!active()) {
          throw const CommunityBackendException(
            CommunityIssue.stale,
            operation: 'change_password',
          );
        }
        if (values[1] != values[2]) throw _PasswordError.confirmation;
        if (values[1] == values[0]) throw _PasswordError.different;
        await _requireProfile(profile, active);
        if (!active()) throw _changedReader;
        await account.changePassword(
          profileId: profile.id,
          currentPassword: values[0],
          newPassword: values[1],
        );
      },
      errorText: (strings, error) => switch (error) {
        _PasswordError.confirmation => strings.passwordsDoNotMatch,
        _PasswordError.different => strings.accountPasswordDifferent,
        _ => communityErrorText(strings, error),
      },
    );
    if (changed != null && mounted && active()) {
      notify(context, context.l10n.accountPasswordChanged);
    }
  }

  Future<void> _editProfile(CloudProfile profile) async {
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final revision = _loadRevision;
    final session = security?.coverSession;
    final repository = widget.repository;
    bool active() =>
        mounted &&
        !_busy &&
        !_loading &&
        revision == _loadRevision &&
        identical(SecurityScope.maybeOf(context), security) &&
        identical(ReadingScope.maybeOf(context), reading) &&
        reading?.incognito != true &&
        identical(_profile, profile) &&
        identical(widget.repository, repository) &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!active()) return;
    CloudProfile? updated;
    final result = await _showProfileEditor(
      context,
      title: s.communityEditProfile,
      hint: [s.profileMediaEditHint, s.profileFieldVisibility].join('\n\n'),
      action: s.profileReviewChanges,
      fields: [
        PromptField(
          'profile-username',
          s.communityUsername,
          initial: profile.username,
        ),
        PromptField(
          'profile-display-name',
          s.communityDisplayName,
          initial: profile.displayName,
        ),
        PromptField(
          'profile-bio',
          s.communityBio,
          initial: profile.bio,
          lines: 2,
        ),
        PromptField(
          'profile-eth-wallet',
          s.communityEthWallet,
          initial: profile.ethWalletAddress,
          secret: true,
        ),
        PromptField(
          'profile-avatar-url',
          s.profileMediaAvatarUrl,
          initial: profile.avatarUrl,
          keyboardType: TextInputType.url,
        ),
        PromptField(
          'profile-cover-url',
          s.profileMediaCoverUrl,
          initial: profile.coverUrl,
          keyboardType: TextInputType.url,
        ),
      ],
      submit: (values) async {
        if (!active()) {
          throw const CommunityBackendException(
            CommunityIssue.stale,
            operation: 'update_profile',
          );
        }
        // Some deployments permit only username and wallet edits. Send
        // untouched columns as absent and explicit image removals as empty.
        String? changed(int index, String saved) =>
            values[index].trim() == saved.trim() ? null : values[index];
        final username = changed(0, profile.username);
        final displayName = changed(1, profile.displayName);
        final bio = changed(2, profile.bio);
        final wallet = changed(3, profile.ethWalletAddress);
        final avatar = changed(4, profile.avatarUrl)?.trim();
        final cover = changed(5, profile.coverUrl)?.trim();
        if (username == null &&
            displayName == null &&
            bio == null &&
            wallet == null &&
            avatar == null &&
            cover == null) {
          return;
        }
        final approved = await confirmReaderAction(
          context,
          s.profileReviewChanges,
          [
            s.profileFieldVisibility,
            for (final (label, value) in [
              (s.communityUsername, username),
              (s.communityDisplayName, displayName),
              (s.communityBio, bio),
              (s.communityEthWallet, wallet),
              (s.profileMediaAvatarUrl, avatar),
              (s.profileMediaCoverUrl, cover),
            ])
              if (value != null)
                [label, value.trim().isEmpty ? s.remove : value].join('\n'),
          ].join('\n\n'),
          action: s.save,
        );
        if (!approved) throw const _ResumeProfileDraft();
        if (!active()) {
          throw const CommunityBackendException(
            CommunityIssue.stale,
            operation: 'update_profile',
          );
        }
        await _requireProfile(profile, active);
        if (!active()) throw _changedReader;
        updated = await repository.updateProfile(
          expectedProfileId: profile.id,
          avatarUrl: avatar,
          coverUrl: cover,
          username: username,
          displayName: displayName,
          bio: bio,
          ethWalletAddress: wallet,
        );
      },
    );
    if (!mounted || !active() || result != true || updated?.id != profile.id) {
      return;
    }
    setState(() => _profile = updated);
    notify(context, context.l10n.communityProfileSaved);
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    final discussion = _discussion;
    final repository = widget.repository;
    final connection = _accountConnection;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    bool currentDiscussion() =>
        mounted &&
        !_loading &&
        security?.sealed != true &&
        security?.coverSession == session &&
        reading?.incognito != true &&
        connection == _accountConnection &&
        identical(repository, widget.repository) &&
        identical(discussion, _discussion) &&
        identical(profile, _profile);
    final private = security?.sealed == true || reading?.incognito == true;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.profile),
        leading: profile != null && Navigator.canPop(context)
            ? IconButton(
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => Navigator.maybePop(context),
              )
            : null,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        actions: [
          if (profile != null)
            PopupMenuButton<_ProfileAction>(
              enabled: !_loading && !_busy,
              tooltip: l10n.moreOptions,
              icon: const Icon(Icons.more_vert_rounded),
              onSelected: (action) {
                if (!mounted ||
                    _busy ||
                    _loading ||
                    !identical(profile, _profile) ||
                    SecurityScope.maybeOf(context)?.sealed == true) {
                  return;
                }
                switch (action) {
                  case _ProfileAction.social:
                    final target = discussion.anchor.currentContext;
                    if (target != null && identical(discussion, _discussion)) {
                      Scrollable.ensureVisible(target);
                    }
                  case _ProfileAction.edit:
                    _editProfile(profile);
                  case _ProfileAction.refresh:
                    _load(forceRefresh: true);
                  case _ProfileAction.password:
                    if (widget.repository case final AccountPassword account) {
                      _changePassword(profile, account);
                    }
                  case _ProfileAction.signOut:
                    _signOut();
                }
              },
              itemBuilder: (context) => [
                if (!private && widget.repository is ProfileActivity)
                  PopupMenuItem(
                    value: _ProfileAction.social,
                    child: Text(l10n.profileMediaSocial),
                  ),
                PopupMenuItem(
                  value: _ProfileAction.edit,
                  enabled: !private,
                  child: Text(l10n.communityEditProfile),
                ),
                PopupMenuItem(
                  value: _ProfileAction.refresh,
                  child: Text(l10n.refresh),
                ),
                if (widget.repository is AccountPassword)
                  PopupMenuItem(
                    value: _ProfileAction.password,
                    child: Text(l10n.accountPasswordChange),
                  ),
                PopupMenuItem(
                  value: _ProfileAction.signOut,
                  child: Text(l10n.signOut),
                ),
              ],
            )
          else if (_syncConfig.configured)
            IconButton(
              tooltip: l10n.refresh,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _loading || _busy
                  ? null
                  : () => _load(forceRefresh: true),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child:
                      _error != null &&
                          (!_syncConfig.configured ||
                              _readFailed ||
                              _error == CommunityIssue.stale)
                      ? SingleChildScrollView(
                          child: Semantics(
                            liveRegion: true,
                            child: CommunityErrorPanel(
                              title: l10n.profile,
                              issue: _error!,
                              retry: _load,
                            ),
                          ),
                        )
                      : !_syncConfig.configured
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.all(Space.page),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              EmptyPanel(
                                icon: Icons.cloud_off_rounded,
                                title: l10n.communityBackendMissing,
                                message: l10n.communityProfileHint,
                              ),
                              const SizedBox(height: Space.md),
                              FilledButton.icon(
                                onPressed: () async {
                                  await showSyncAndBackupConfig(context);
                                  if (mounted) await _load();
                                },
                                icon: const Icon(Icons.tune_rounded),
                                label: Text(l10n.communityConfigure),
                              ),
                            ],
                          ),
                        )
                      : profile == null
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.all(Space.page),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Material(
                                color: colors.surfaceContainerLow,
                                borderRadius: Space.card,
                                child: Padding(
                                  padding: const EdgeInsets.all(Space.lg),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        _createAccountMode
                                            ? l10n.communityNewAccount
                                            : l10n.communitySignIn,
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      const SizedBox(height: Space.md),
                                      TextField(
                                        key: const ValueKey('auth-email'),
                                        controller: _emailCtrl,
                                        readOnly: _busy,
                                        autocorrect: false,
                                        keyboardType:
                                            TextInputType.emailAddress,
                                        decoration: InputDecoration(
                                          labelText: l10n.communityEmail,
                                        ),
                                      ),
                                      const SizedBox(height: Space.sm),
                                      TextField(
                                        key: const ValueKey('auth-password'),
                                        controller: _passwordCtrl,
                                        obscureText: true,
                                        autocorrect: false,
                                        enableSuggestions: false,
                                        readOnly: _busy,
                                        decoration: InputDecoration(
                                          labelText: l10n.password,
                                        ),
                                      ),
                                      if (_createAccountMode) ...[
                                        const SizedBox(height: Space.sm),
                                        TextField(
                                          key: const ValueKey('auth-username'),
                                          controller: _usernameCtrl,
                                          readOnly: _busy,
                                          decoration: InputDecoration(
                                            labelText:
                                                l10n.communityOptionalUsername,
                                          ),
                                        ),
                                      ],
                                      if (_error != null) ...[
                                        const SizedBox(height: Space.sm),
                                        Semantics(
                                          liveRegion: true,
                                          child: Text(
                                            l10n.communityFailure(_error!),

                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(color: colors.error),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: Space.md),
                                      FilledButton(
                                        key: const ValueKey('auth-submit'),
                                        onPressed: _busy ? null : _submitAuth,
                                        child: Text(
                                          _createAccountMode
                                              ? l10n.communityCreate
                                              : l10n.signIn,
                                        ),
                                      ),
                                      const SizedBox(height: Space.xs),
                                      Wrap(
                                        spacing: Space.sm,
                                        children: [
                                          TextButton(
                                            onPressed: _busy
                                                ? null
                                                : () => setState(() {
                                                    _createAccountMode =
                                                        !_createAccountMode;
                                                    _error = null;
                                                  }),
                                            child: Text(
                                              _createAccountMode
                                                  ? l10n.communityExistingAccount
                                                  : l10n.communityNeedAccount,
                                            ),
                                          ),
                                          if (!_createAccountMode)
                                            TextButton(
                                              onPressed: _busy
                                                  ? null
                                                  : _sendReset,
                                              child: Text(
                                                l10n.communityResetPassword,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      : SingleChildScrollView(
                          key: PageStorageKey(discussion.scrollKey),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _ProfileHeader(
                                key: ObjectKey(profile),
                                social: private ? null : discussion.data,
                                profile: profile,
                                repository: widget.repository,
                                verify: (current) =>
                                    _requireProfile(profile, current),
                                edit: _busy
                                    ? null
                                    : () => _editProfile(profile),
                                claim: _busy ? null : _checkIn,
                                wallet: _busy
                                    ? null
                                    : () async {
                                        await showSpiritStonesPage(
                                          context,
                                          repository: widget.repository,
                                          library: widget.library,
                                        );
                                        if (mounted) {
                                          await _load(forceRefresh: true);
                                        }
                                      },
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: Space.md,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    SectionHeader(
                                      l10n.badges,
                                      icon: Icons.workspace_premium_outlined,
                                      count: profile.badges.length,
                                    ),
                                    SettingsGroup(
                                      children: [
                                        if (profile.badges.isEmpty)
                                          ListTile(
                                            title: Text(l10n.communityNoBadges),
                                            subtitle: Text(
                                              l10n.communityNoBadgesHint,
                                            ),
                                          )
                                        else
                                          for (final badge in profile.badges)
                                            ListTile(
                                              leading: const Icon(
                                                Icons.military_tech_outlined,
                                              ),
                                              title: Text(badge.name),
                                              subtitle: Text(
                                                l10n.communityPair(
                                                  badge.rarity,
                                                  badge.description,
                                                ),
                                              ),
                                              trailing: badge.isPrimary
                                                  ? Chip(
                                                      label: Text(
                                                        l10n.communityPrimary,
                                                      ),
                                                    )
                                                  : null,
                                            ),
                                      ],
                                    ),
                                    const SizedBox(height: Space.lg),
                                    SectionHeader(
                                      l10n.achievements,
                                      icon: Icons.emoji_events_outlined,
                                      count: _achievements.length,
                                    ),
                                    SettingsGroup(
                                      children: [
                                        if (_achievementsIssue != null)
                                          ListTile(
                                            title: Text(
                                              l10n.communityFailure(
                                                _achievementsIssue!,
                                              ),
                                            ),
                                            trailing: IconButton(
                                              tooltip: l10n.retry,
                                              icon: const Icon(
                                                Icons.refresh_rounded,
                                              ),
                                              onPressed: _busy ? null : _load,
                                            ),
                                          )
                                        else if (_achievements.isEmpty)
                                          ListTile(
                                            title: Text(
                                              l10n.communityNoAchievements,
                                            ),
                                            subtitle: Text(
                                              l10n.communityNoAchievementsHint,
                                            ),
                                          )
                                        else
                                          _AchievementsStrip(
                                            items: _achievements,
                                            username: profile.username,
                                            repository: widget.repository,
                                          ),
                                        ListTile(
                                          leading: const Icon(
                                            Icons.sync_rounded,
                                          ),
                                          title: Text(
                                            l10n.communityEvaluateAchievements,
                                          ),
                                          subtitle: Text(
                                            l10n.communityEvaluateHint,
                                          ),
                                          onTap: _busy
                                              ? null
                                              : _evaluateAchievements,
                                          trailing: const Icon(
                                            Icons.chevron_right_rounded,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: Space.lg),
                                    if (widget.library case final library?
                                        when !private)
                                      _ProfileFavorites(
                                        key: ValueKey((
                                          library,
                                          profile.id,
                                          security?.coverSession,
                                        )),
                                        library: library,
                                        username: profile.username,
                                        repository: widget.repository,
                                      ),
                                    if (widget.repository
                                        case final ProfileActivity activity
                                        when !private)
                                      _ProfileSocial(
                                        key: discussion.anchor,
                                        discussion: discussion,
                                        profile: profile,
                                        enabled: !_busy,
                                        current: currentDiscussion,
                                        read: () => _readActivity(
                                          activity,
                                          profile,
                                          currentDiscussion,
                                        ),
                                        onChanged: () => setState(() {}),
                                        post: (text) async {
                                          if (_busy || !currentDiscussion()) {
                                            throw const CommunityBackendException(
                                              CommunityIssue.busy,
                                              operation: 'post_profile_comment',
                                            );
                                          }
                                          setState(() => _busy = true);
                                          try {
                                            await _requireProfile(
                                              profile,
                                              currentDiscussion,
                                            );
                                            if (!context.mounted ||
                                                !currentDiscussion() ||
                                                discussion.draft != text ||
                                                ModalRoute.isCurrentOf(
                                                      context,
                                                    ) !=
                                                    true) {
                                              throw _changedReader;
                                            }
                                            await activity.postComment(
                                              profile.id,
                                              text,
                                              approved: true,
                                            );
                                          } finally {
                                            if (mounted &&
                                                connection ==
                                                    _accountConnection) {
                                              setState(() => _busy = false);
                                            }
                                          }
                                        },
                                        onInvalid: (issue) {
                                          setState(() {
                                            _clearAccount();
                                            _error = issue;
                                          });
                                        },
                                      ),
                                    Card.filled(
                                      color: colors.primaryContainer,
                                      child: ListTile(
                                        leading: const Icon(
                                          Icons.forum_rounded,
                                        ),
                                        title: Text(l10n.profileConversation),
                                        subtitle: Text(l10n.communityDiscord),
                                        trailing: const Icon(Icons.open_in_new),
                                        onTap: () => showProjectLink(
                                          context,
                                          ProjectLink.discord,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: Space.md),
                                    if (widget.repository
                                        case final AccountPassword account) ...[
                                      OutlinedButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : () => _changePassword(
                                                profile,
                                                account,
                                              ),
                                        icon: const Icon(
                                          Icons.password_outlined,
                                        ),
                                        label: Text(l10n.accountPasswordChange),
                                      ),
                                      const SizedBox(height: Space.sm),
                                    ],
                                    OutlinedButton.icon(
                                      onPressed: _busy ? null : _signOut,
                                      icon: const Icon(Icons.logout_rounded),
                                      label: Text(l10n.signOut),
                                    ),
                                    const SizedBox(height: Space.md),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
              ),
            ),
    );
  }
}

String _calendarDate(BuildContext context, String value) {
  final date = DateTime.tryParse(value);
  if (date == null) return value;
  return MaterialLocalizations.of(context).formatMediumDate(date.toLocal());
}

class CommunityLeaderboardPage extends StatefulWidget {
  const CommunityLeaderboardPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<CommunityLeaderboardPage> createState() =>
      _CommunityLeaderboardPageState();
}

String _rankName(AppStrings s, String username, bool current) {
  final name = username.isEmpty ? s.communityReader : username;
  return current ? s.communityYou(name) : name;
}

String _readingSummary(AppStrings s, LeaderboardEntry entry) {
  final summary = s.communityReadingStats(
    entry.totalChaptersRead,
    entry.booksCompleted,
    entry.readingStreak,
  );
  return entry.badgeType.isEmpty
      ? summary
      : s.communityPair(summary, entry.badgeType);
}

Color _medal(ColorScheme colors, int rank) => switch (rank) {
  1 => const Color(0xfff5b942),
  2 => const Color(0xffa8b3c4),
  3 => const Color(0xffcd8b5b),
  _ => colors.outlineVariant,
};

Color _medalInk(ColorScheme colors, int rank, bool dark) => switch (rank) {
  1 => dark ? const Color(0xffffd67a) : const Color(0xff8c5d00),
  2 => dark ? const Color(0xffd0dae8) : const Color(0xff475569),
  3 => dark ? const Color(0xffe6ad81) : const Color(0xff854a1f),
  _ => colors.onSurfaceVariant,
};

class _RankAvatar extends StatelessWidget {
  const _RankAvatar(this.username, this.rank, {this.size = 40});
  final String username;
  final int rank;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final top = rank >= 1 && rank <= 3;
    final edge = top ? _medal(colors, rank) : colors.outlineVariant;
    final name = username.trim();
    return Container(
      alignment: Alignment.center,
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: top ? edge : colors.outlineVariant.withValues(alpha: .65),
          width: rank == 1 ? 2.5 : 1.75,
        ),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: top
              ? [
                  Color.alphaBlend(
                    edge.withValues(alpha: dark ? .28 : .22),
                    colors.surfaceContainerHigh,
                  ),
                  Color.alphaBlend(
                    edge.withValues(alpha: dark ? .10 : .08),
                    colors.surfaceContainer,
                  ),
                ]
              : [colors.surfaceContainerHighest, colors.surfaceContainerHigh],
        ),
      ),
      child: ExcludeSemantics(
        child: Text(
          name.isEmpty
              ? context.l10n.communityReader.characters.first
              : name.characters.first.toUpperCase(),
          maxLines: 1,
          style: TextStyle(
            color: top ? _medalInk(colors, rank, dark) : colors.onSurface,
            fontSize: size * .40,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _RankNumberBadge extends StatelessWidget {
  const _RankNumberBadge(this.rank);
  final int rank;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final s = context.l10n;
    final top = rank >= 1 && rank <= 3;
    final accent = _medal(colors, rank);
    final ink = _medalInk(colors, rank, dark);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 38),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: top
              ? accent.withValues(alpha: dark ? .18 : .16)
              : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
          border: top
              ? Border.all(color: accent.withValues(alpha: .42), width: 1)
              : null,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Text(
            s.communityRank(rank),
            maxLines: 1,
            textAlign: TextAlign.center,
            style: theme.textTheme.labelMedium?.copyWith(
              color: ink,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill(this.text, {this.accent = false, this.compact = false});
  final String text;
  final bool accent;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final bg = accent
        ? colors.primaryContainer.withValues(alpha: dark ? .55 : .85)
        : colors.surfaceContainerHigh;
    final fg = accent ? colors.onPrimaryContainer : colors.onSurface;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style:
            (compact ? theme.textTheme.labelMedium : theme.textTheme.labelLarge)
                ?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
      ),
    );
  }
}

class _LeaderboardTabs extends StatelessWidget {
  const _LeaderboardTabs({required this.selected, required this.onChanged});

  final LeaderboardKind selected;
  final ValueChanged<LeaderboardKind> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    final highContrast = MediaQuery.highContrastOf(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);

    return LayoutBuilder(
      builder: (context, constraints) {
        final vertical =
            MediaQuery.textScalerOf(context).scale(16) > 21 ||
            constraints.maxWidth < 340;
        Widget tab(LeaderboardKind kind) {
          final active = kind == selected;
          final label = kind == LeaderboardKind.reading
              ? s.reading
              : s.communityDonations;
          final icon = kind == LeaderboardKind.reading
              ? Icons.auto_stories_rounded
              : Icons.volunteer_activism_rounded;
          final bg = active
              ? (highContrast ? colors.primary : colors.primaryContainer)
              : Colors.transparent;
          final fg = active
              ? (highContrast ? colors.onPrimary : colors.onPrimaryContainer)
              : colors.onSurfaceVariant;
          final button = Semantics(
            button: true,
            selected: active,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: active ? null : () => onChanged(kind),
                child: AnimatedContainer(
                  duration: duration,
                  curve: Curves.easeOutCubic,
                  constraints: const BoxConstraints(
                    minHeight: Space.target - 4,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.md,
                    vertical: Space.sm,
                  ),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(12),
                    border: active && highContrast
                        ? Border.all(color: colors.onPrimary, width: 1.5)
                        : null,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 18, color: fg),
                      const SizedBox(width: Space.sm),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: fg,
                            fontWeight: active
                                ? FontWeight.w700
                                : FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          return vertical ? button : Expanded(child: button);
        }

        return Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: colors.outlineVariant.withValues(alpha: .45),
            ),
          ),
          child: vertical
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    tab(LeaderboardKind.reading),
                    const SizedBox(height: Space.xs),
                    tab(LeaderboardKind.donations),
                  ],
                )
              : Row(
                  children: [
                    tab(LeaderboardKind.reading),
                    const SizedBox(width: Space.xs),
                    tab(LeaderboardKind.donations),
                  ],
                ),
        );
      },
    );
  }
}

class _Podium extends StatelessWidget {
  const _Podium(this.readers) : donors = const [];
  const _Podium.donations(this.donors) : readers = const [];
  final List<LeaderboardEntry> readers;
  final List<DonationLeaderboardEntry> donors;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final s = context.l10n;
    final compact =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 20;

    final presentRanks = [
      for (final rank in const [2, 1, 3])
        if (readers.any((e) => e.rank == rank) ||
            donors.any((e) => e.rank == rank))
          rank,
    ];
    if (presentRanks.isEmpty) return const SizedBox.shrink();

    Widget slot(int rank) {
      final reader = readers.where((entry) => entry.rank == rank).firstOrNull;
      final donor = donors.where((entry) => entry.rank == rank).firstOrNull;
      if (reader == null && donor == null) return const SizedBox.shrink();
      final username = reader?.username ?? donor!.username;
      final isCurrentUser =
          ReadingScope.maybeOf(context)?.incognito != true &&
          (reader?.isCurrentUser ?? donor!.isCurrentUser);
      final primaryMetric = reader != null
          ? s.communityMinutes(reader.totalReadingTimeMinutes)
          : s.communityDollars(donor!.totalDonationAmount.toStringAsFixed(2));
      final secondaryLabel = reader != null
          ? s.communityLevelShort(s.formatNumber(reader.level))
          : s.communityBadges(donor!.badgeCount);
      final medal = _medal(colors, rank);
      final ink = _medalInk(colors, rank, dark);
      final first = rank == 1;
      final topOffset = presentRanks.length == 1
          ? 0.0
          : switch (rank) {
              1 => 0.0,
              2 => compact ? 10.0 : 18.0,
              _ => compact ? 18.0 : 28.0,
            };

      final card = Container(
        margin: EdgeInsets.only(top: topOffset),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: highContrast
                ? [colors.surfaceContainerHigh, colors.surfaceContainerLow]
                : [
                    Color.alphaBlend(
                      medal.withValues(
                        alpha: first ? (dark ? .18 : .20) : (dark ? .10 : .12),
                      ),
                      colors.surfaceContainerLow,
                    ),
                    colors.surfaceContainerLow,
                  ],
          ),
          border: Border.all(
            color: highContrast
                ? colors.outline
                : medal.withValues(alpha: first ? .65 : .32),
            width: first ? 1.5 : 1,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? Space.sm : Space.md,
            first ? Space.md : Space.sm + 4,
            compact ? Space.sm : Space.md,
            Space.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: medal.withValues(alpha: dark ? .20 : .22),
                  borderRadius: Space.pill,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (first) ...[
                      Icon(Icons.emoji_events_rounded, size: 14, color: ink),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      s.communityRank(rank),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: compact ? Space.sm : Space.md),
              _RankAvatar(
                username,
                rank,
                size: first ? (compact ? 52 : 64) : (compact ? 42 : 50),
              ),
              const SizedBox(height: Space.sm),
              Text(
                _rankName(s, username, isCurrentUser),
                style:
                    (first
                            ? theme.textTheme.titleMedium
                            : theme.textTheme.titleSmall)
                        ?.copyWith(fontWeight: FontWeight.w700),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 2),
              Text(
                secondaryLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: Space.sm),
              _MetricPill(primaryMetric, accent: first, compact: compact),
            ],
          ),
        ),
      );

      final child = reader == null
          ? card
          : _HallTarget(entry: reader, placement: 'podium', child: card);
      return Expanded(child: child);
    }

    return Padding(
      padding: const EdgeInsets.only(top: Space.xs, bottom: Space.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < presentRanks.length; i++) ...[
            if (i > 0) SizedBox(width: compact ? Space.xs : Space.sm + 2),
            slot(presentRanks[i]),
          ],
        ],
      ),
    );
  }
}

class _ReadingRankRow extends StatelessWidget {
  const _ReadingRankRow(this.entry, {this.pinned = false});
  final LeaderboardEntry entry;
  final bool pinned;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final current =
        entry.isCurrentUser && ReadingScope.maybeOf(context)?.incognito != true;
    final highlight = pinned || current;
    final background = pinned
        ? Color.alphaBlend(
            colors.primaryContainer.withValues(alpha: dark ? .28 : .45),
            colors.surfaceContainerHigh,
          )
        : highlight
        ? Color.alphaBlend(
            colors.primaryContainer.withValues(alpha: dark ? .22 : .35),
            colors.surfaceContainerLow,
          )
        : colors.surfaceContainerLow;
    final borderColor = highlight
        ? colors.primary.withValues(alpha: .55)
        : colors.outlineVariant.withValues(alpha: .32);
    final level = s.communityLevelShort(s.formatNumber(entry.level));
    final shape = pinned
        ? Border(
            top: BorderSide(
              color: colors.primary.withValues(alpha: .40),
              width: 1,
            ),
          )
        : Border.all(color: borderColor, width: highlight ? 1.25 : 1);

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            constraints.maxWidth < MediaQuery.textScalerOf(context).scale(390);
        final metric = _MetricPill(
          s.communityMinutes(entry.totalReadingTimeMinutes),
          accent: highlight || entry.rank <= 3,
          compact: compact,
        );
        return DecoratedBox(
          decoration: BoxDecoration(
            color: background,
            borderRadius: pinned ? null : BorderRadius.circular(18),
            border: shape,
          ),
          child: Material(
            type: MaterialType.transparency,
            borderRadius: pinned ? null : BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: _HallTarget(
              entry: entry,
              placement: pinned ? 'pinned' : 'rank',
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.md,
                  vertical: Space.md,
                ),
                child: Row(
                  children: [
                    _RankNumberBadge(entry.rank),
                    const SizedBox(width: Space.sm + 2),
                    if (!compact) ...[
                      _RankAvatar(entry.username, entry.rank, size: 42),
                      const SizedBox(width: Space.md),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  _rankName(s, entry.username, current),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: colors.onSurface,
                                  ),
                                ),
                              ),
                              if (!compact) ...[
                                const SizedBox(width: Space.sm),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.secondaryContainer.withValues(
                                      alpha: dark ? .55 : .75,
                                    ),
                                    borderRadius: Space.pill,
                                  ),
                                  child: Text(
                                    level,
                                    maxLines: 1,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.onSecondaryContainer,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          if (compact) ...[const SizedBox(height: 4), metric],
                          if (!compact || !pinned) ...[
                            const SizedBox(height: 2),
                            Text(
                              compact
                                  ? s.communityPair(level, _hallTitle(s, entry))
                                  : _hallTitle(s, entry),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                          if (_hallTier(s, entry.tier) case final tier?
                              when pinned && !compact)
                            Text(
                              tier,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          if (!compact || !pinned)
                            Text(
                              _readingSummary(s, entry),
                              maxLines: pinned ? 1 : 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant.withValues(
                                  alpha: .85,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (!compact) ...[
                      const SizedBox(width: Space.sm),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 108),
                        child: metric,
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: colors.onSurfaceVariant.withValues(alpha: .65),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DonationRankRow extends StatelessWidget {
  const _DonationRankRow(this.donor, {required this.current});

  final DonationLeaderboardEntry donor;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final background = current
        ? Color.alphaBlend(
            colors.primaryContainer.withValues(alpha: dark ? .22 : .35),
            colors.surfaceContainerLow,
          )
        : colors.surfaceContainerLow;
    final borderColor = current
        ? colors.primary.withValues(alpha: .55)
        : colors.outlineVariant.withValues(alpha: .32);
    final detail = donor.highestBadgeRarity.isEmpty
        ? s.communityBadges(donor.badgeCount)
        : s.communityPair(
            s.communityBadges(donor.badgeCount),
            donor.highestBadgeRarity,
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            constraints.maxWidth < MediaQuery.textScalerOf(context).scale(440);
        final amount = _MetricPill(
          s.communityDollars(donor.totalDonationAmount.toStringAsFixed(2)),
          accent: current || donor.rank <= 3,
          compact: compact,
        );
        return DecoratedBox(
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: borderColor, width: current ? 1.25 : 1),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.md,
              vertical: Space.md,
            ),
            child: Row(
              children: [
                _RankNumberBadge(donor.rank),
                const SizedBox(width: Space.sm + 2),
                if (!compact) ...[
                  _RankAvatar(donor.username, donor.rank, size: 42),
                  const SizedBox(width: Space.md),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _rankName(s, donor.username, current),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (compact) ...[const SizedBox(height: 6), amount],
                    ],
                  ),
                ),
                if (!compact) ...[const SizedBox(width: Space.sm), amount],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CommunityLeaderboardPageState extends State<CommunityLeaderboardPage>
    with WidgetsBindingObserver {
  SyncConfigStore? _store;
  SyncConfig? _project;
  DialogRoute<bool>? _statsReview;
  int _foregroundRevision = 0;
  LeaderboardEntry? _standing;
  DonationLeaderboardEntry? _personalDonation;
  int _standingRevision = 0;
  int? _session;
  LeaderboardKind _kind = LeaderboardKind.reading;
  List<LeaderboardEntry> _readingEntries = const [];
  List<DonationLeaderboardEntry> _donationEntries = const [];
  CloudProfile? _profile;
  bool _loading = true;
  bool _syncing = false;
  CommunityIssue? _error;
  int _request = 0;
  Timer? _timer;
  bool _visible = false;
  bool _foreground = false;
  bool _automatic = false;
  bool _paused = false;
  bool _refreshing = false;
  int _visibilityRevision = 0;
  bool _private = false;
  bool _sealed = false;
  bool _pendingLoad = true;
  LeaderboardKind? _fetching;
  int _positionEpoch = 0;
  final _query = TextEditingController();
  bool _searching = false;
  SecurityController? _security;

  void _toggleSearch() {
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = !_searching;
      _query.clear();
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible =
        ModalRoute.isCurrentOf(context) == true &&
        TickerMode.valuesOf(context).enabled;
    final security = SecurityScope.maybeOf(context);
    if (!_visible) _standingRevision++;
    _sealed = security?.sealed == true;
    final hidden = _sealed || ReadingScope.maybeOf(context)?.incognito == true;
    final store =
        AppServicesScope.maybeOf(context)?.syncConfig ?? syncConfigStore;
    if (!identical(store, _store) ||
        _private != hidden ||
        !identical(security, _security) ||
        _session != security?.coverSession) {
      _store = store;
      _security = security;
      _private = hidden;
      _invalidateRankings();
    }
    _session = security?.coverSession;
    _readPreference();
    _resumeLoad();
    _schedule();
  }

  void _dismissStatsReview() {
    final review = _statsReview;
    if (review == null) return;
    _statsReview = null;
    // Leave any in-progress build before removing this route. Backgrounding
    // may not produce another frame to run a post-frame callback.
    scheduleMicrotask(() {
      if (review.isActive) review.navigator?.removeRoute(review);
    });
  }

  void _invalidateRankings() {
    _dismissStatsReview();
    _timer?.cancel();
    _timer = null;
    _syncing = false;
    _refreshing = false;
    _paused = false;
    _error = null;
    _project = null;
    _searching = false;
    _query.clear();
    _request++;
    _standingRevision++;
    _positionEpoch++;
    _fetching = null;
    _profile = null;
    _standing = null;
    _personalDonation = null;
    _readingEntries = const [];
    _donationEntries = const [];
    _loading = _pendingLoad = true;
  }

  void _resumeLoad() {
    if (_pendingLoad && _foreground && _visible && !_sealed) {
      unawaited(_load());
    }
  }

  void _readPreference() {
    final settings = ReadingScope.maybeOf(context);
    _automatic = _kind == LeaderboardKind.reading
        ? settings?.leaderboardRefresh == true
        : settings?.donationLeaderboardRefresh == true;
    if (!_automatic) _paused = false;
  }

  @override
  void didUpdateWidget(CommunityLeaderboardPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.repository, oldWidget.repository)) {
      _invalidateRankings();
      _resumeLoad();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _standingRevision++;
      _foregroundRevision++;
      _dismissStatsReview();
    }
    _resumeLoad();
    _schedule();
  }

  @override
  void dispose() {
    _dismissStatsReview();
    _query.dispose();
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _schedule() {
    if (!mounted) return;
    if (!_foreground ||
        !_visible ||
        _private ||
        !_automatic ||
        _syncing ||
        _loading ||
        _error != null ||
        _paused) {
      _visibilityRevision++;
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_refreshing) return;
    // IReader's REST fallback waits between reads, never overlapping them.
    _timer ??= Timer(const Duration(seconds: 30), () {
      _timer = null;
      unawaited(_load(automatic: true));
    });
  }

  Future<void> _loadStanding(
    CloudProfile profile,
    ProfileStanding repository,
  ) async {
    final store = _store;
    final project = _project;
    if (store == null || project == null) return;
    final security = SecurityScope.maybeOf(context);
    final revision = _standingRevision;
    final kind = _kind;
    bool active() =>
        mounted &&
        _foreground &&
        _visible &&
        kind == _kind &&
        revision == _standingRevision &&
        identical(_profile, profile) &&
        identical(_project, project) &&
        identical(_store, store) &&
        security?.sealed != true &&
        security?.coverSession == _session &&
        identical(repository, widget.repository);
    if (!active()) return;
    try {
      if (kind == LeaderboardKind.donations) {
        final donor = await repository.ownDonation(profile.id);
        if (!active()) return;
        await _requireProject(store, project);
        if (active() &&
            donor != null &&
            donor.userId == profile.id &&
            donor.isCurrentUser) {
          setState(() => _personalDonation = donor);
        }
        return;
      }
      final rank = await repository.ownRank(profile.id);
      if (!active()) return;
      await _requireProject(store, project);
      if (active() &&
          rank != null &&
          rank.userId == profile.id &&
          rank.rank > 0) {
        setState(() => _standing = rank);
      }
    } on CommunityBackendException catch (error) {
      if (active() && error.issue == CommunityIssue.stale) {
        _rankingFailure(error.issue);
      }
    } catch (_) {
      // The public row remains usable when private standing is unavailable.
    }
  }

  Future<void> _load({bool automatic = false}) async {
    if (!_foreground || !_visible || _sealed) {
      if (!automatic) _pendingLoad = true;
      return;
    }
    if (_fetching == _kind && (!_refreshing || _loading)) return;
    if (automatic && (_private || _fetching != null)) return;
    _pendingLoad = false;
    _fetching = _kind;
    _refreshing = automatic;
    final request = ++_request;
    final kind = _kind;
    final repository = widget.repository;
    final store = _store!;
    final visibility = _visibilityRevision;
    bool current() =>
        mounted &&
        identical(store, _store) &&
        identical(repository, widget.repository) &&
        kind == _kind &&
        request == _request &&
        (!automatic || visibility == _visibilityRevision);
    bool visible() {
      if (!current()) return false;
      if (_foreground && _visible && !_sealed) return true;
      if (!automatic) _pendingLoad = true;
      return false;
    }

    if (!automatic) {
      _standingRevision++;
      _standing = null;
      _personalDonation = null;
      setState(() {
        _loading = true;
        _error = null;
        _paused = false;
      });
      _schedule();
    }
    try {
      CloudProfile? profile = automatic ? _profile : null;
      SyncConfig? project = automatic ? _project : null;
      if (!automatic && !_private) {
        try {
          project = await store.load();
          if (!visible()) return;
          if (project.configured &&
              !project.requiresReview &&
              project.authUrl?.isNotEmpty == true) {
            profile = await repository.getCurrentProfile();
          }
        } on CommunityBackendException catch (error) {
          if (error.issue == CommunityIssue.stale) rethrow;
          // Public rankings remain available when secure storage is locked.
        } on SyncConfigFailure {
          project = null;
        }
      } else if (project != null) {
        // Never refresh credentials on a public leaderboard timer.
        await _requireProject(store, project);
      }
      if (!visible()) return;
      final readers = kind == LeaderboardKind.reading
          ? await repository.fetchReadingLeaderboard(limit: 100)
          : null;
      final donors = kind == LeaderboardKind.donations
          ? await repository.fetchDonationLeaderboard(limit: 100)
          : null;
      if (!visible()) return;
      if (project != null && profile != null && !automatic) {
        try {
          await _requireReader(
            store: store,
            project: project,
            repository: repository,
            profile: profile,
            current: current,
          );
        } on CommunityBackendException catch (error) {
          if (error.issue == CommunityIssue.stale) rethrow;
          if (!visible()) return;
          // A vault can lock after the initial profile read. Retain the
          // public list without its private standing or approval controls.
          profile = null;
          await _requireProject(store, project);
        }
      } else if (project != null) {
        await _requireProject(store, project);
      }
      if (!visible()) return;
      final owner = profile?.id;
      if (owner != null &&
          (readers?.any((row) => row.isCurrentUser && row.userId != owner) ==
                  true ||
              donors?.any((row) => row.isCurrentUser && row.userId != owner) ==
                  true)) {
        throw _changedReader;
      }
      setState(() {
        _project = project;
        _profile = profile;
        if (readers != null) _readingEntries = readers;
        if (donors != null) _donationEntries = donors;
        _loading = false;
      });
      final signed = profile;
      if (!automatic && signed != null && !_private) {
        // The same verified public row already supplies the pinned standing.
        // Only ask for a private lookup when outside the displayed window.
        final listed = kind == LeaderboardKind.reading
            ? _readingEntries.any(
                (entry) => entry.isCurrentUser && entry.userId == signed.id,
              )
            : _donationEntries.any(
                (entry) => entry.isCurrentUser && entry.userId == signed.id,
              );
        if (listed) return;
        if (widget.repository case final ProfileStanding repository) {
          unawaited(_loadStanding(signed, repository));
        }
      }
    } catch (error) {
      if (!visible()) return;
      final issue = communityIssue(error);
      if (automatic && issue != CommunityIssue.stale) {
        setState(() => _paused = true);
        return;
      }
      _rankingFailure(issue);
    } finally {
      if (request == _request) {
        _fetching = null;
        _refreshing = false;
      }
      _schedule();
    }
  }

  void _rankingFailure(CommunityIssue issue) {
    setState(() {
      if (issue == CommunityIssue.stale ||
          issue == CommunityIssue.signedOut ||
          issue == CommunityIssue.credentials) {
        _invalidateRankings();
        _pendingLoad = false;
      } else {
        _standingRevision++;
        _project = null;
        _profile = null;
        _standing = null;
        _personalDonation = null;
      }
      _error = issue;
      _loading = false;
    });
    _schedule();
  }

  Future<void> _syncMyStats() async {
    final profile = _profile;
    final project = _project;
    final store = _store;
    final url = project?.authUrl;
    if (_syncing ||
        _loading ||
        profile == null ||
        store == null ||
        project == null ||
        url == null ||
        url.isEmpty) {
      return;
    }
    final epoch = _positionEpoch;
    final foreground = _foregroundRevision;
    final repository = widget.repository;
    bool current() =>
        mounted &&
        identical(repository, widget.repository) &&
        identical(store, _store) &&
        identical(project, _project) &&
        foreground == _foregroundRevision &&
        _foreground &&
        !_private &&
        epoch == _positionEpoch &&
        _kind == LeaderboardKind.reading &&
        identical(profile, _profile) &&
        _security?.sealed != true &&
        _security?.coverSession == _session &&
        ReadingScope.maybeOf(context)?.incognito != true &&
        ModalRoute.isCurrentOf(context) == true;
    if (!current()) return;
    final s = context.l10n;
    setState(() => _syncing = true);
    _schedule();
    try {
      Future<CommunityReviewApproval> preview(String kind) async {
        final review = await repository.reviewSubmission(kind);
        if (!current()) throw _changedReader;
        if (review == null ||
            review.account.trim().isEmpty ||
            review.destination.trim().isEmpty ||
            review.approval.trim().isEmpty) {
          throw const CommunityBackendException(
            CommunityIssue.invalidResponse,
            operation: 'review_submission',
          );
        }
        if (!_matchesReader(review, profile, project)) throw _changedReader;
        return review;
      }

      // Resolve both choices locally before asking. Never replace the
      // selected review with a fresh one after the dialog closes.
      final totals = await preview('reading_stats');
      final speed = switch (repository) {
        final ReadingSpeedSharing sharing => sharing,
        _ => null,
      };
      final withSpeed = speed == null
          ? null
          : await preview('reading_stats_speed');
      if (withSpeed != null && withSpeed.account != totals.account) {
        throw _changedReader;
      }
      if (!mounted || !current()) return;
      var includeSpeed = false;
      final account = profile.effectiveName.trim().isNotEmpty
          ? profile.effectiveName
          : profile.username.trim().isEmpty
          ? s.communityReader
          : profile.username;
      final review = DialogRoute<bool>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: Text(s.communitySyncStats),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.communityShareStats),
                const SizedBox(height: Space.md),
                Text(s.communitySignedIn('\u2068$account\u2069')),
                if (totals.account != account)
                  Text(totals.account, textDirection: TextDirection.ltr),
                if (withSpeed != null)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(s.communityShareSpeed),
                    value: includeSpeed,
                    onChanged: (value) =>
                        update(() => includeSpeed = value == true),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(s.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(s.communitySyncStats),
              ),
            ],
          ),
        ),
      );
      _statsReview = review;
      final approved =
          await Navigator.of(context, rootNavigator: true).push(review) ??
          false;
      if (identical(review, _statsReview)) _statsReview = null;
      if (!approved || !current()) return;
      await _requireReader(
        store: store,
        project: project,
        repository: repository,
        profile: profile,
        current: current,
      );
      if (!current()) return;
      final today = readingDay(DateTime.now());
      if (includeSpeed) {
        if (speed == null || withSpeed == null) throw _changedReader;
        await speed.syncReadingStatsWithSpeed(
          today: today,
          approved: approved,
          speedApproved: includeSpeed,
          approval: withSpeed.approval,
        );
      } else {
        await repository.syncReadingStats(
          today: today,
          approved: approved,
          approval: totals.approval,
        );
      }

      if (!current()) return;
      await _requireReader(
        store: store,
        project: project,
        repository: repository,
        profile: profile,
        current: current,
      );
      if (!mounted || !current()) return;
      notify(context, context.l10n.communityStatsSynced);
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted && current()) {
        if (err.issue == CommunityIssue.stale ||
            err.issue == CommunityIssue.signedOut ||
            err.issue == CommunityIssue.credentials) {
          _rankingFailure(err.issue);
        } else {
          notify(context, context.l10n.communityFailure(err.issue));
        }
      }
    } finally {
      if (mounted && epoch == _positionEpoch) {
        setState(() => _syncing = false);
        _schedule();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    final query = _query.text.trim().toLowerCase();
    bool matches(String username, int rank) =>
        username.toLowerCase().contains(query) ||
        query == rank.toString() ||
        query == s.formatNumber(rank) ||
        query == s.communityRank(rank) ||
        query == '#$rank';
    final reading = _kind == LeaderboardKind.reading;
    final readers = !reading || query.isEmpty
        ? _readingEntries
        : _readingEntries
              .where((row) => matches(row.username, row.rank))
              .toList(growable: false);
    final donors = reading || query.isEmpty
        ? _donationEntries
        : _donationEntries
              .where((row) => matches(row.username, row.rank))
              .toList(growable: false);
    final total = reading ? _readingEntries.length : _donationEntries.length;
    final count = reading ? readers.length : donors.length;
    final ownDonor =
        !_loading && _error == null && _kind == LeaderboardKind.donations
        ? _donationEntries
                  .where(
                    (entry) =>
                        entry.isCurrentUser && entry.userId == _profile?.id,
                  )
                  .firstOrNull ??
              _personalDonation
        : null;
    final own = !_loading && _error == null && _kind == LeaderboardKind.reading
        ? _readingEntries
                  .where(
                    (entry) =>
                        entry.isCurrentUser && entry.userId == _profile?.id,
                  )
                  .firstOrNull ??
              _standing
        : null;
    return Scaffold(
      bottomNavigationBar: own == null || _searching || _private
          ? null
          : Material(
              color: colors.surfaceContainerHigh,
              child: SafeArea(
                top: false,
                child: _ReadingRankRow(own, pinned: true),
              ),
            ),
      appBar: AppBar(
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _kind == LeaderboardKind.reading
                  ? s.communityHall
                  : s.communityDonations,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (!_searching && _kind == LeaderboardKind.reading)
              Text(
                s.communityRankBasis,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
          ],
        ),
        centerTitle: true,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        actions: [
          if (_searching || (!_loading && _error == null && total > 1))
            IconButton(
              tooltip: _searching ? s.close : s.search,
              icon: Icon(
                _searching ? Icons.close_rounded : Icons.search_rounded,
              ),
              onPressed: _toggleSearch,
            ),
          if (!_searching &&
              !_private &&
              !_loading &&
              _profile != null &&
              reading)
            IconButton(
              tooltip: s.communitySyncStats,
              icon: const Icon(Icons.cloud_upload_outlined),
              onPressed: _syncing ? null : _syncMyStats,
            ),
          IconButton(
            tooltip: s.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading || _syncing ? null : _load,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.page,
                Space.sm,
                Space.page,
                Space.sm,
              ),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: TextField(
                    controller: _query,
                    autofocus: true,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    autocorrect: false,
                    textInputAction: TextInputAction.search,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: s.libraryCareRankingSearch,
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _query.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: s.clearSearch,
                              icon: const Icon(Icons.clear_rounded),
                              onPressed: () => setState(_query.clear),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: SafeArea(
              top: false,
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: CustomScrollView(
                    // A short loading panel must not clamp and overwrite the
                    // saved position of a long ranking in either category.
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    key: _searching
                        ? ValueKey((_kind, _positionEpoch, query))
                        : _loading || _error != null
                        ? ValueKey((_kind, _positionEpoch))
                        : PageStorageKey((_kind, _positionEpoch)),
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.page,
                          Space.sm,
                          Space.page,
                          Space.sm,
                        ),
                        sliver: SliverList.list(
                          children: [
                            if (!_searching) ...[
                              _LeaderboardTabs(
                                selected: _kind,
                                onChanged: (next) {
                                  if (next == _kind) return;
                                  setState(() => _kind = next);
                                  _readPreference();
                                  _load();
                                },
                              ),
                              if (ownDonor != null) ...[
                                const SizedBox(height: Space.md),
                                _DonationStanding(ownDonor),
                              ],
                              if (ReadingScope.maybeOf(context)
                                  case final settings?) ...[
                                const SizedBox(height: Space.md),
                                LeaderboardRefreshTile(
                                  settings: settings,
                                  donations: _kind == LeaderboardKind.donations,
                                ),
                              ],
                            ],
                            if (_paused) ...[
                              const SizedBox(height: Space.sm),
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.surfaceContainerLow,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: colors.outlineVariant.withValues(
                                      alpha: .35,
                                    ),
                                  ),
                                ),
                                child: ListTile(
                                  leading: const Icon(Icons.cloud_off_outlined),
                                  title: Text(s.leaderboardRefreshPaused),
                                  trailing: TextButton(
                                    onPressed: _load,
                                    child: Text(s.retry),
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(height: Space.md),
                            if (_loading)
                              const Padding(
                                padding: EdgeInsets.all(Space.xl),
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            else if (_error != null)
                              CommunityErrorPanel(
                                title: s.communityRankingFailed,
                                issue: _error!,
                                retry: _load,
                              )
                            else if (_searching) ...[
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  s.libraryCareRankingMatches(
                                    s.formatNumber(count),
                                    s.formatNumber(total),
                                  ),
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              if (count == 0) ...[
                                const SizedBox(height: Space.sm),
                                Text(s.noMatchesFound),
                              ],
                            ] else if (_kind == LeaderboardKind.reading)
                              if (_readingEntries.isEmpty)
                                EmptyPanel(
                                  icon: Icons.leaderboard_outlined,
                                  title: s.communityNoRanking,
                                  message: s.communityNoRankingHint,
                                )
                              else ...[
                                if (_readingEntries.first.rank <= 3)
                                  _Podium(_readingEntries),
                                SectionHeader(
                                  s.communityAllReaders,
                                  count: _readingEntries.length,
                                  icon: Icons.leaderboard_outlined,
                                ),
                              ]
                            else if (_donationEntries.isEmpty)
                              EmptyPanel(
                                icon: Icons.volunteer_activism_outlined,
                                title: s.communityNoDonors,
                                message: s.communityNoDonorsHint,
                              )
                            else ...[
                              if (_donationEntries.length >= 3)
                                _Podium.donations(_donationEntries),
                              SectionHeader(
                                s.leaderboardExtraDonors,
                                count: _donationEntries.length,
                                icon: Icons.volunteer_activism_outlined,
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (!_loading && _error == null && count > 0)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(
                            Space.page,
                            0,
                            Space.page,
                            Space.xl,
                          ),
                          sliver: SliverList.builder(
                            itemCount: count,
                            itemBuilder: (_, index) => Padding(
                              padding: const EdgeInsets.only(bottom: Space.sm),
                              child: _kind == LeaderboardKind.reading
                                  ? _ReadingRankRow(readers[index])
                                  : _DonationRankRow(
                                      donors[index],
                                      current:
                                          donors[index].isCurrentUser &&
                                          !_private,
                                    ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
