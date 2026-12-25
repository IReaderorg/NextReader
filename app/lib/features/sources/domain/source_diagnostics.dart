import 'source.dart';

/// Safe-to-display installation metadata. The engine omits private paths,
/// request parameters, credentials and free-form source text.
final class SourceDiagnostics {
  const SourceDiagnostics({
    required this.id,
    required this.version,
    required this.language,
    required this.enabled,
    required this.sha256,
    this.baseOrigin,
    this.repositoryOrigin,
    required this.localInstall,
    required this.approvedOrigins,
    required this.coverOrigins,
  });

  final String id;
  final int version;
  final String language;
  final bool enabled;
  final String sha256;
  final String? baseOrigin;
  final String? repositoryOrigin;
  final bool localInstall;
  final List<String> approvedOrigins;
  final List<String> coverOrigins;
}

abstract interface class SourceDiagnosticsReader {
  Future<SourceDiagnostics> sourceDiagnostics(String sourceId);
}

/// Local observations for the selected module. These are separate from the
/// installation metadata that may be copied into an external issue report.
typedef SourceHealth = ({
  String operation,
  String state,
  int attempts,
  int failures,
  int lastMs,
  DateTime updatedAt,
});

abstract interface class SourceHealthReader {
  Future<List<SourceHealth>> sourceHealth(Source source);
}
