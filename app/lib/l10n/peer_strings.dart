part of 'app_strings.dart';

extension PeerStrings on AppStrings {
  String get peerTitle => _text('peer.title', 'Transfer reading progress');
  String get peerNative => _text(
    'peer.native',
    'Pairing is available in the installed app on both devices.',
  );
  String get peerEnable => _text(
    'peer.enable',
    'Connect two installed Omnira apps on a trusted local network. Sharing starts only when you choose Send and tap Start.',
  );
  String get peerSend => _text('peer.send', 'Send');
  String get peerReceive => _text('peer.receive', 'Receive');
  String get peerPrivate => _text(
    'peer.private',
    'Leave private reading and unlock protected content before pairing.',
  );
  String get peerKnown => _text('peer.known', 'Saved devices');
  String get peerNearby => _text('peer.nearby', 'Nearby devices');
  String get peerNoSaved => _text(
    'peer.noSaved',
    'Bookmark an address to reuse it. Each transfer needs a new code.',
  );
  String get peerNone => _text(
    'peer.none',
    'No devices found. Start sending on the other device or enter its address.',
  );
  String get peerDiscover => _text('peer.discover', 'Device discovery');
  String get peerBroadcast => _text(
    'peer.broadcast',
    'Send one discovery request to this local network? Nearby devices will see your network address. No book data or pairing code is sent.',
  );
  String get peerAddress => _text('peer.address', 'Private IPv4 address');
  String get peerCode => _text('peer.code', 'Pairing code');
  String get peerBookmark => _text('peer.bookmark', 'Save this address');
  String get peerForget => _text('peer.forget', 'Forget this address');
  String peerHint(String v0) => _text(
    'peer.hint',
    'Use port {0} on both devices. Enter the address and code from the sending device.',
    [v0],
  );
  String peerRequest(String v0, String v1) => _text(
    'peer.request',
    'Connect to {0} on port {1} and preview reading positions? You choose which changes to apply.',
    [v0, v1],
  );
  String get peerSendHint => _text(
    'peer.sendHint',
    'Start here, then select Receive on the other device. Stay on this screen while pairing.',
  );
  String get peerConsent => _text(
    'peer.consent',
    'For two minutes, devices on your private network can discover this address. Anyone with the code can receive an encrypted copy of up to 500 recent reading positions, including book and chapter identifiers and reading times. Book text and account details stay here.',
  );
  String peerSharing(String v0, String v1) => _text(
    'peer.sharing',
    'Ready to send · {0} positions · Port {1}',
    [v0, v1],
  );
  String get peerInvitation => _text(
    'peer.invitation',
    'Enter this code on your other device within two minutes. Keep it private.',
  );
  String get peerEnded => _text(
    'peer.ended',
    'Sharing ended. Check the receiving device for the preview.',
  );
  String get peerReview => _text('peer.review', 'Review reading positions');
  String peerCompare(String v0, String v1, String v2, String v3) => _text(
    'peer.compare',
    'This device · {0} · {1}    Other device · {2} · {3}',
    [v0, v1, v2, v3],
  );
  String get peerUnread => _text('peer.unread', 'Not started');
  String peerSkipped(String v0) => _text(
    'peer.skipped',
    'Skipped {0} unchanged, unavailable or queued positions. Choose which local positions to replace.',
    [v0],
  );
  String get peerNoMatch =>
      _text('peer.noMatch', 'No matching changes to apply.');
  String get peerSelectLatest =>
      _text('peer.selectLatest', 'Select by last read');
  String get peerLatestHint => _text(
    'peer.latestHint',
    'For visible books, select only positions read more recently on the other device. If the times match, keep this device’s position.',
  );
  String peerSelectedRewinds(int count) => _text(
    'peer.selectedRewinds',
    'Selected books that will move backward · {0}',
    [formatNumber(count)],
  );
  String peerSelected(String v0) => _text('peer.selected', 'Apply ({0})', [v0]);
  String peerApply(String v0) => _text(
    'peer.apply',
    'Replace the selected reading positions ({0}) with the other device’s positions? This can move you backwards.',
    [v0],
  );
  String get peerSaved => _text('peer.saved', 'Selected positions updated.');
  String get peerInvalid => _text(
    'peer.invalid',
    'Enter a private IPv4 address and the exact code from the other device.',
  );
  String get peerDenied => _text(
    'peer.denied',
    'Could not pair. Start sharing again and enter the new code.',
  );
  String get peerNetwork => _text(
    'peer.network',
    'Could not connect. Check the local network, port and device address.',
  );
  String get peerBusy =>
      _text('peer.busy', 'Another transfer is active or this port is in use.');
  String get peerLimit =>
      _text('peer.limit', 'The transfer or saved device list is full.');
  String get peerEmpty =>
      _text('peer.empty', 'Read a downloaded chapter before sending progress.');
  String get peerStale => _text(
    'peer.stale',
    'The preview expired or a reading position changed. Pair again to review the latest positions.',
  );
  String get peerReceiving => _text(
    'peer.receiving',
    'Receiving reading positions…',
  );
  String get peerStopping => _text(
    'peer.stopping',
    'Stopping transfer…',
  );
  String get peerCancelFailed => _text(
    'peer.cancelFailed',
    'Could not confirm cancellation. Any incoming positions will be discarded.',
  );
}
