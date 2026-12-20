import 'dart:typed_data';

enum BackdropAccess { unavailable, native, localServer }

enum BackdropIssue { tooLarge, invalidImage, conflict, unavailable, failed }

enum BackdropOperation { pick, prepare, selection, read, replace, remove }

final class BackdropFailure implements Exception {
  const BackdropFailure(this.issue, this.operation, [this.cause]);
  final BackdropIssue issue;
  final BackdropOperation operation;
  final Object? cause;
}

/// One private decorative image for the open library. The adapter owns the
/// picker, input limits, platform transport and mapping to [BackdropIssue].
abstract interface class ReaderBackdropStore {
  static const maxBytes = 4 << 20;
  static const maxSide = 4096;
  static const maxPixels = 4194304;

  BackdropAccess get access;

  /// Null means no active copy. Reads and changes fail on a stale revision.
  Future<String?> revision();
  Future<Uint8List> read(String revision);

  /// Return bounded canonical PNG bytes or null on cancellation. The adapter
  /// transfers ownership and must leave the approved bytes unchanged. Check
  /// [canPrepare] on picker return and again just before transferring bytes.
  Future<Uint8List?> pickAndPrepare({
    required Future<bool> Function() canPrepare,
  });

  /// Publish exactly the approved preview, or fail without overwriting a
  /// newer choice. Null [expectedRevision] requires an empty library slot.
  Future<String> replace(String? expectedRevision, Uint8List canonicalPng);
  Future<void> remove(String expectedRevision);
}
