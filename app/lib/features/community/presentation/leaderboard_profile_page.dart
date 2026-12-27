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

class _CloudProfilePageState extends State<CloudProfilePage> {
  var _discussion = _ProfileDiscussion();
  Object? _privacyScope;
  int _loadRevision = 0;
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();

  CloudProfile? _profile;
  List<RemoteAchievementItem> _achievements = const [];
  SyncConfig _syncConfig = const SyncConfig();
  bool _loading = true;
  bool _busy = false;
  bool _createAccountMode = false;
  CommunityIssue? _error;
  CommunityIssue? _achievementsIssue;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
    bool current() =>
        mounted &&
        revision == _loadRevision &&
        identical(repository, widget.repository);
    setState(() {
      _loading = true;
      _error = null;
      _achievementsIssue = null;
    });
    try {
      final services = context
          .getInheritedWidgetOfExactType<AppServicesScope>()
          ?.services;
      final sync = await (services?.syncConfig ?? syncConfigStore).load();
      if (!current()) return;
      if (_syncConfig.revision != sync.revision || !sync.configured) {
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
                issue == CommunityIssue.stale) {
              rethrow;
            }
            _achievementsIssue = issue;
          }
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
        _clearAccount();
        _loading = false;
      });
    }
  }

  Future<void> _submitAuth() async {
    if (_busy) return;
    final repository = widget.repository;
    bool sameRepository() => identical(repository, widget.repository);
    setState(() {
      _discussion = _ProfileDiscussion();
      _busy = true;
      _error = null;
    });
    try {
      if (_createAccountMode) {
        final created = await repository.signUp(
          email: _emailCtrl.text,
          password: _passwordCtrl.text,
          username: _usernameCtrl.text,
        );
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
          email: _emailCtrl.text,
          password: _passwordCtrl.text,
        );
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
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.repository.sendPasswordReset(_emailCtrl.text);
      if (mounted) {
        notify(context, context.l10n.communityResetSent);
      }
    } on CommunityBackendException catch (err) {
      if (mounted) setState(() => _error = err.issue);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _checkIn() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await claimCommunityReward(
        context,
        widget.repository,
        () => _load(forceRefresh: true),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _evaluateAchievements() async {
    final profile = _profile;
    if (_busy || profile == null) return;
    final repository = widget.repository;
    final discussion = _discussion;
    // A concurrent social request can invalidate the account during review.
    bool current() =>
        mounted &&
        identical(repository, widget.repository) &&
        identical(profile, _profile) &&
        identical(discussion, _discussion);
    setState(() => _busy = true);
    try {
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.communityEvaluateAchievements,
        s.communityEvaluateHint,
        action: s.communityEvaluateAchievements,
      );
      if (!approved || !current()) return;
      final unlocked = await repository.evaluateAchievements();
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
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted && identical(repository, widget.repository)) {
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
    final security = SecurityScope.maybeOf(context);
    final private =
        security?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: profile == null ? Text(l10n.profile) : null,
        leading: profile != null && Navigator.canPop(context)
            ? Center(
                child: IconButton.filledTonal(
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: () => Navigator.maybePop(context),
                ),
              )
            : null,
        scrolledUnderElevation: profile == null ? null : 0,
        backgroundColor: profile == null ? null : colors.primary,
        foregroundColor: profile == null ? null : colors.onPrimary,
        actions: [
          if (profile != null)
            PopupMenuButton<_ProfileAction>(
              enabled: !_loading && !_busy,
              tooltip: l10n.moreOptions,
              style: IconButton.styleFrom(
                backgroundColor: colors.secondaryContainer,
                foregroundColor: colors.onSecondaryContainer,
              ),
              icon: const Icon(Icons.more_vert),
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
                  child: !_syncConfig.configured && _error != null
                      ? SingleChildScrollView(
                          child: CommunityErrorPanel(
                            title: l10n.profile,
                            issue: _error!,
                            retry: _load,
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
                                      const SizedBox(height: 4),
                                      Text(
                                        _syncConfig.authUrl ?? '',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: colors.onSurfaceVariant,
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
                                        activity: activity,
                                        profile: profile,
                                        enabled: !_busy,
                                        current: () =>
                                            mounted &&
                                            !_loading &&
                                            identical(
                                              discussion,
                                              _discussion,
                                            ) &&
                                            identical(profile, _profile) &&
                                            identical(
                                              activity,
                                              widget.repository,
                                            ),
                                        onChanged: () => setState(() {}),
                                        post: (text) async {
                                          if (_busy ||
                                              _loading ||
                                              !identical(profile, _profile) ||
                                              !identical(
                                                discussion,
                                                _discussion,
                                              )) {
                                            throw const CommunityBackendException(
                                              CommunityIssue.busy,
                                              operation: 'post_profile_comment',
                                            );
                                          }
                                          setState(() => _busy = true);
                                          try {
                                            await activity.postComment(
                                              profile.id,
                                              text,
                                              approved: true,
                                            );
                                          } finally {
                                            if (mounted &&
                                                identical(
                                                  widget.repository,
                                                  activity,
                                                )) {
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
  1 => const Color(0xfff5c542),
  2 => const Color(0xffbdc4cd),
  3 => const Color(0xffc68648),
  _ => colors.outlineVariant,
};

class _RankAvatar extends StatelessWidget {
  const _RankAvatar(this.username, this.rank, {this.size = 40});
  final String username;
  final int rank;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final edge = _medal(colors, rank);
    final name = username.trim();
    return Container(
      alignment: Alignment.center,
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: edge, width: 2),
        color: Color.alphaBlend(edge.withValues(alpha: .16), colors.surface),
      ),
      child: ExcludeSemantics(
        child: Text(
          name.isEmpty
              ? context.l10n.communityReader.characters.first
              : name.characters.first.toUpperCase(),
          maxLines: 1,
          style: TextStyle(
            color: colors.onSurface,
            fontSize: size * .39,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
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
    final s = context.l10n;
    Widget position(int rank) {
      final reader = readers.where((entry) => entry.rank == rank).firstOrNull;
      final donor = donors.where((entry) => entry.rank == rank).firstOrNull;
      if (reader == null && donor == null) return const SizedBox.shrink();
      final username = reader?.username ?? donor!.username;
      final isCurrentUser =
          ReadingScope.maybeOf(context)?.incognito != true &&
          (reader?.isCurrentUser ?? donor!.isCurrentUser);
      final label = reader != null
          ? s.communityLevelShort(s.formatNumber(reader.level))
          : s.communityDollars(donor!.totalDonationAmount.toStringAsFixed(2));
      final medal = _medal(colors, rank);
      final place = Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.sm),
        child: Column(
          children: [
            if (rank == 1) Icon(Icons.emoji_events, color: medal),
            _RankAvatar(username, rank, size: rank == 1 ? 64 : 48),
            const SizedBox(height: Space.sm),
            Text(
              _rankName(s, username, isCurrentUser),
              style: theme.textTheme.titleSmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: Space.sm),
            Container(
              height: switch (rank) {
                1 => 124,
                2 => 94,
                _ => 75,
              },
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(14),
                ),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    medal,
                    Color.alphaBlend(
                      medal.withValues(alpha: .44),
                      colors.surface,
                    ),
                  ],
                ),
              ),
              child: Text(
                s.communityRank(rank),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: Colors.black87,
                ),
              ),
            ),
          ],
        ),
      );
      return Expanded(
        child: reader == null
            ? place
            : _HallTarget(entry: reader, placement: 'podium', child: place),
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (final rank in const [2, 1, 3]) position(rank),
      ],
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
    final colors = Theme.of(context).colorScheme;
    final current =
        entry.isCurrentUser && ReadingScope.maybeOf(context)?.incognito != true;
    final highlight = pinned || current;
    final background = pinned
        ? colors.primary
        : highlight
        ? colors.tertiaryContainer
        : colors.surfaceContainerLow;
    final foreground = pinned
        ? colors.onPrimary
        : highlight
        ? colors.onTertiaryContainer
        : colors.onSurface;
    final level = s.communityLevelShort(s.formatNumber(entry.level));
    final compact =
        MediaQuery.sizeOf(context).width <
        MediaQuery.textScalerOf(context).scale(390);
    final minutes = Text(
      s.communityMinutes(entry.totalReadingTimeMinutes),
      style: const TextStyle(fontWeight: FontWeight.w600),
    );
    return Material(
      color: background,
      borderRadius: pinned ? null : Space.card,
      child: _HallTarget(
        entry: entry,
        placement: pinned ? 'pinned' : 'rank',
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.md,
            vertical: Space.sm,
          ),
          child: DefaultTextStyle(
            style: Theme.of(context).textTheme.bodyMedium!
                .copyWith(color: foreground),
            child: Row(
              children: [
                Text(
                  s.communityRank(entry.rank),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(width: Space.sm),
                if (!compact) ...[
                  _RankAvatar(entry.username, entry.rank),
                  const SizedBox(width: Space.sm),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _rankName(s, entry.username, current),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      if (compact) minutes,
                      if (!compact || !pinned)
                        Text(
                          s.communityPair(level, _hallTitle(s, entry)),
                          maxLines: pinned ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (_hallTier(s, entry.tier) case final tier?
                          when pinned && !compact)
                        Text(
                          tier,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (!compact || !pinned)
                        Text(
                          _readingSummary(s, entry),
                          maxLines: pinned ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                    ],
                  ),
                ),
                if (!compact) ...[
                  const SizedBox(width: Space.sm),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 88),
                    child: minutes,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CommunityLeaderboardPageState extends State<CommunityLeaderboardPage>
    with WidgetsBindingObserver {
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
    if (_private != hidden ||
        !identical(security, _security) ||
        _session != security?.coverSession) {
      _security = security;
      _private = hidden;
      _invalidateRankings();
    }
    _session = security?.coverSession;
    _readPreference();
    _resumeLoad();
    _schedule();
  }

  void _invalidateRankings() {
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
    if (!_foreground) _standingRevision++;
    _resumeLoad();
    _schedule();
  }

  @override
  void dispose() {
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
    final security = SecurityScope.maybeOf(context);
    final revision = _standingRevision;
    final kind = _kind;
    bool active() =>
        mounted &&
        _foreground &&
        _visible &&
        kind == _kind &&
        revision == _standingRevision &&
        _profile?.id == profile.id &&
        security?.sealed != true &&
        security?.coverSession == _session &&
        identical(repository, widget.repository);
    if (!active()) return;
    try {
      if (kind == LeaderboardKind.donations) {
        final donor = await repository.ownDonation(profile.id);
        if (active() &&
            donor != null &&
            donor.userId == profile.id &&
            donor.isCurrentUser) {
          setState(() => _personalDonation = donor);
        }
        return;
      }
      final rank = await repository.ownRank(profile.id);
      if (active() &&
          rank != null &&
          rank.userId == profile.id &&
          rank.rank > 0) {
        setState(() => _standing = rank);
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
    final request = ++_request;
    final kind = _kind;
    final visibility = _visibilityRevision;
    bool current() =>
        mounted &&
        request == _request &&
        (!automatic || visibility == _visibilityRevision);
    if (automatic) {
      _refreshing = true;
    } else {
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
      if (!automatic && !_private) {
        try {
          profile = await widget.repository.getCurrentProfile();
        } on CommunityBackendException {
          // Public rankings remain available when secure storage is locked.
        }
      }
      if (!current()) return;
      if (!_foreground || !_visible) {
        _pendingLoad = !automatic;
        return;
      }
      if (kind == LeaderboardKind.reading) {
        final entries = await widget.repository.fetchReadingLeaderboard(
          limit: 100,
        );
        if (!current()) return;
        setState(() {
          _profile = profile;
          _readingEntries = entries;
          _loading = false;
        });
      } else {
        final entries = await widget.repository.fetchDonationLeaderboard(
          limit: 100,
        );
        if (!current()) return;
        setState(() {
          _profile = profile;
          _donationEntries = entries;
          _loading = false;
        });
      }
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
      if (!current()) return;
      if (automatic) {
        setState(() => _paused = true);
        return;
      }
      setState(() {
        _profile = null;
        _error = communityIssue(error);
        _loading = false;
      });
    } finally {
      if (request == _request) _fetching = null;
      if (automatic) _refreshing = false;
      _schedule();
    }
  }

  Future<void> _syncMyStats() async {
    final profile = _profile;
    final epoch = _positionEpoch;
    final repository = widget.repository;
    bool current() =>
        mounted &&
        identical(repository, widget.repository) &&
        _foreground &&
        !_private &&
        epoch == _positionEpoch &&
        _kind == LeaderboardKind.reading &&
        profile != null &&
        _profile?.id == profile.id &&
        _security?.sealed != true &&
        _security?.coverSession == _session &&
        ReadingScope.maybeOf(context)?.incognito != true &&
        ModalRoute.isCurrentOf(context) == true;
    if (_syncing || !current()) return;
    final s = context.l10n;
    setState(() => _syncing = true);
    _schedule();
    try {
      var includeSpeed = false;
      final approved =
          await showDialog<bool>(
            context: context,
            builder: (dialog) => StatefulBuilder(
              builder: (context, update) => AlertDialog(
                title: Text(s.communitySyncStats),
                scrollable: true,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(s.communityShareStats),
                    if (repository is ReadingSpeedSharing)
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
          ) ??
          false;
      if (!approved || !current()) return;
      final today = readingDay(DateTime.now());
      if (repository case final ReadingSpeedSharing speed when includeSpeed) {
        await speed.syncReadingStatsWithSpeed(
          today: today,
          approved: approved,
          speedApproved: includeSpeed,
        );
      } else {
        await repository.syncReadingStats(today: today, approved: approved);
      }

      if (!mounted || !current()) return;
      notify(context, context.l10n.communityStatsSynced);
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted && current()) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted) {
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
              color: colors.primary,
              child: SafeArea(
                top: false,
                child: _ReadingRankRow(own, pinned: true),
              ),
            ),
      appBar: AppBar(
        title: Text(
          _kind == LeaderboardKind.reading
              ? s.communityHall
              : s.communityDonations,
        ),
        centerTitle: true,
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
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
              padding: const EdgeInsets.all(Space.md),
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
            )
          else if (_kind == LeaderboardKind.reading)
            ColoredBox(
              color: colors.primary,
              child: SafeArea(
                top: false,
                bottom: false,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    Space.md,
                    0,
                    Space.md,
                    Space.sm,
                  ),
                  child: Text(
                    s.communityRankBasis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onPrimary,
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: SafeArea(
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
                        padding: const EdgeInsets.all(Space.page),
                        sliver: SliverList.list(
                          children: [
                            if (!_searching) ...[
                              SegmentedButton<LeaderboardKind>(
                                direction:
                                    MediaQuery.textScalerOf(context).scale(16) >
                                            21 ||
                                        MediaQuery.sizeOf(context).width < 380
                                    ? Axis.vertical
                                    : Axis.horizontal,
                                segments: [
                                  for (final k in LeaderboardKind.values)
                                    ButtonSegment(
                                      value: k,
                                      label: Text(
                                        k == LeaderboardKind.reading
                                            ? s.reading
                                            : s.communityDonations,
                                      ),
                                    ),
                                ],
                                selected: {_kind},
                                onSelectionChanged: (next) {
                                  if (next.first == _kind) return;
                                  setState(() => _kind = next.first);
                                  _readPreference();
                                  _load();
                                },
                              ),
                              if (ownDonor != null) ...[
                                const SizedBox(height: Space.md),
                                _DonationStanding(ownDonor),
                              ],
                              if (ReadingScope.maybeOf(context)
                                  case final settings?)
                                LeaderboardRefreshTile(
                                  settings: settings,
                                  donations: _kind == LeaderboardKind.donations,
                                ),
                            ],
                            if (_paused)
                              ListTile(
                                leading: const Icon(Icons.cloud_off_outlined),
                                title: Text(s.leaderboardRefreshPaused),
                                trailing: TextButton(
                                  onPressed: _load,
                                  child: Text(s.retry),
                                ),
                              ),
                            const SizedBox(height: Space.lg),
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
                                ),
                              ),
                              if (count == 0) Text(s.noMatchesFound),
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
                            Space.page,
                          ),
                          sliver: _kind == LeaderboardKind.reading
                              ? SliverList.builder(
                                  itemCount: readers.length,
                                  itemBuilder: (_, index) => Padding(
                                    padding: const EdgeInsets.only(
                                      bottom: Space.sm,
                                    ),
                                    child: _ReadingRankRow(readers[index]),
                                  ),
                                )
                              : SliverSettingsGroup(
                                  itemCount: donors.length,
                                  itemBuilder: (_, index) {
                                    final donor = donors[index];
                                    final current =
                                        donor.isCurrentUser && !_private;
                                    final amount = Text(
                                      s.communityDollars(
                                        donor.totalDonationAmount
                                            .toStringAsFixed(2),
                                      ),
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(
                                            color: colors.primary,
                                            fontWeight: FontWeight.w700,
                                          ),
                                    );
                                    final compact =
                                        MediaQuery.sizeOf(context).width <
                                        MediaQuery.textScalerOf(context)
                                            .scale(440);
                                    return ListTile(
                                      tileColor: current
                                          ? colors.primaryContainer.withValues(
                                              alpha: .42,
                                            )
                                          : null,
                                      leading: Text(
                                        s.communityRank(donor.rank),
                                      ),
                                      title: Text(
                                        _rankName(s, donor.username, current),
                                      ),
                                      subtitle: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            donor.highestBadgeRarity.isEmpty
                                                ? s.communityBadges(
                                                    donor.badgeCount,
                                                  )
                                                : s.communityPair(
                                                    s.communityBadges(
                                                      donor.badgeCount,
                                                    ),
                                                    donor.highestBadgeRarity,
                                                  ),
                                          ),
                                          if (compact) amount,
                                        ],
                                      ),
                                      trailing: compact ? null : amount,
                                    );
                                  },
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
