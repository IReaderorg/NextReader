import '../domain/tracking.dart';
import 'tracker_http.dart';

Json object(Object? value) {
  if (value is! Json) throw TrackIssue.invalidResponse;
  return value;
}

List<Json> rows(Object? values) {
  if (values is! List) throw TrackIssue.invalidResponse;
  return values.take(20).map(object).toList(growable: false);
}

String label(Object? value) {
  if (value is! String || value.trim().isEmpty || value.length > 512) {
    throw TrackIssue.invalidResponse;
  }
  return value.trim().replaceAll(
    RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'),
    '',
  );
}

String identifier(Object? value) {
  if (value is int && value > 0) return value.toString();
  if (value is String && RegExp(r'^[a-zA-Z0-9_-]{1,96}$').hasMatch(value)) {
    return value;
  }
  throw TrackIssue.invalidResponse;
}

int numeric(Object? value) {
  final id = int.tryParse(identifier(value));
  if (id == null || id <= 0) throw TrackIssue.invalidResponse;
  return id;
}

int count(Object? value) {
  if (value == null) return 0;
  if (value is num && value >= 0 && value <= 1000000) return value.toInt();
  throw TrackIssue.invalidResponse;
}

int? score(Object? value, [int scale = 1]) {
  if (value is! num || value <= 0 || value > 10 * scale) return null;
  return (value / scale).round().clamp(1, 10);
}

extension StatusMap<T> on Map<ReadingStatus, T> {
  ReadingStatus decode(Object? value) {
    for (final entry in entries) {
      if (entry.value == value) return entry.key;
    }
    throw TrackIssue.invalidResponse;
  }
}
