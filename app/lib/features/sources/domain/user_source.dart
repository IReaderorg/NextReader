import 'source.dart';

/// An editable, declarative catalog. Built-in ports and executable extensions
/// never acquire editing capabilities from repository metadata.
final class UserSource extends Source {
  const UserSource({
    required super.id,
    required super.name,
    required super.base,
    required super.language,
    required super.version,
    required super.browse,
    required super.search,
    required super.summary,
    required super.toc,
    required super.chapters,
    required super.content,
    super.details,
    this.initiallyEnabled = true,
    this.group,
    this.comment,
    this.nextToc,
    this.nextContent,
    this.purify,
    this.detailCover,
    this.exploreCover,
    this.searchCover,
  });
  final bool initiallyEnabled;
  final String? group;
  final String? comment;
  final String? nextToc;
  final String? nextContent;
  final String? purify;
  final String? detailCover;
  final String? exploreCover;
  final String? searchCover;
}
