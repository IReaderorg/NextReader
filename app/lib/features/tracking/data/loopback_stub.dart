import '../domain/tracking.dart';

Future<Uri> listenForAuthorization(
  Uri url,
  Future<bool> Function(Uri) open,
  Future<void> stopped,
) async => throw TrackIssue.unavailable;
