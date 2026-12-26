typedef LocalOffer = ({String id, String code, String? address, int count});
typedef PeerChange = ({
  String id,
  String title,
  int currentChapter,
  double currentProgress,
  int currentTime,
  int incomingChapter,
  double incomingProgress,
  int incomingTime,
});
typedef LocalPreview = ({String id, List<PeerChange> positions, int skipped});

enum PeerIssue { invalid, denied, busy, stale, limit, empty, network, storage }

abstract interface class PeerStore {
  Future<List<String>> addresses({String? address, bool save = false});
  Future<List<String>> discover({required bool approved});
  Future<LocalOffer> start({required bool approved});
  Future<bool> active(String id, {bool stop = false});
  Future<LocalPreview> receive(
    String address,
    String code, {
    required bool approved,
  });
  Future<void> finish(String id, List<String> selected);
}

typedef PeerTransferProgress = ({int received, int total});

/// Only the result settles a receive. If cancellation races an existing
/// preview, the caller must discard its handle with an empty selection.
typedef PeerReceiveRequest = ({
  Future<LocalPreview?> result,
  Future<PeerTransferProgress?> Function() progress,
  Future<void> Function() cancel,
});

abstract interface class CancellablePeerStore implements PeerStore {
  PeerReceiveRequest receiveRequest(
    String address,
    String code, {
    required bool approved,
  });
}
