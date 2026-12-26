part of 'app_strings.dart';

extension SourceAccountStrings on AppStrings {
  String get sourceAccountTitle =>
      _text('sourceAccount.title', 'Website sign-in');
  String get sourceAccountConnected =>
      _text('sourceAccount.connected', 'Signed in on this device');
  String get sourceAccountExpired =>
      _text('sourceAccount.expired', 'Session expired. You can renew access.');
  String get sourceAccountReview => _text(
    'sourceAccount.review',
    'Review the website and permissions before signing in.',
  );
  String get sourceAccountClient => _text('sourceAccount.client', 'Client ID');
  String get sourceAccountScopes =>
      _text('sourceAccount.scopes', 'Requested permissions');
  String get sourceAccountNoScopes => _text(
    'sourceAccount.noScopes',
    'No permissions were listed. Check the website before approving.',
  );
  String get sourceAccountRenewal =>
      _text('sourceAccount.renewal', 'Allow manual renewal');
  String get sourceAccountRenewalHint => _text(
    'sourceAccount.renewalHint',
    'If the website allows renewal, keep that permission in memory. Renewal only happens when you ask.',
  );
  String get sourceAccountRenew => _text('sourceAccount.renew', 'Renew access');
  String get sourceAccountRenewConfirm => _text(
    'sourceAccount.renewConfirm',
    'Contact this website to renew access for the current source?',
  );
  String get sourceAccountRenewed =>
      _text('sourceAccount.renewed', 'Website access renewed.');
  String get sourceAccountDisconnectHint => _text(
    'sourceAccount.disconnectHint',
    'Omnira will forget this sign-in on this device. To revoke access on the website, use its account settings.',
  );
  String get sourceAccountDisconnected =>
      _text('sourceAccount.disconnected', 'Sign-in removed from this device.');
  String get sourceAccountReplace => _text(
    'sourceAccount.replace',
    'Signing in replaces the manual token only after the website approves your request.',
  );
  String get sourceAccountCodeHint => _text(
    'sourceAccount.codeHint',
    'Enter this temporary code only on the website shown below. Return here after approving access.',
  );
  String get sourceAccountCodeExpired => _text(
    'sourceAccount.codeExpired',
    'This code expired. Sign in again to get a new code.',
  );
  String get sourceAccountApproved =>
      _text('sourceAccount.approved', 'I approved');
  String get sourceAccountPending => _text(
    'sourceAccount.pending',
    'Approval is still pending. After approving on the website, tap again.',
  );
  String sourceAccountExpires(int seconds) => _text(
    'sourceAccount.expires',
    'Code expires in {0} s',
    [formatNumber(seconds)],
  );
  String sourceAccountWait(int seconds) => _text(
    'sourceAccount.wait',
    'You can check again in {0} s',
    [formatNumber(seconds)],
  );
  String get sourceAccountDenied => _text(
    'sourceAccount.denied',
    'The website did not approve sign-in. Review the permissions and try again.',
  );
  String get sourceAccountNative => _text(
    'sourceAccount.native',
    'You can enter a token manually in the installed app.',
  );
  String get sourceAccountUnsaved => _text(
    'sourceAccount.unsaved',
    'Apply or undo your permission changes before managing sign-in.',
  );
  String get sourceAccountPreference => _text(
    'sourceAccount.preference',
    'Manage website permissions and sign in when supported.',
  );
}
