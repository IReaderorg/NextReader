import '../../../bridge/api_client.dart' as api;

Future<String> prepareDiscordMessage({
  required String kind,
  required String username,
  String title = '',
  String detail = '',
  int number = 0,
  List<String> titles = const [],
}) => api.communityDiscordMessage(
  kind: kind,
  username: username,
  title: title,
  detail: detail,
  number: number,
  titles: titles,
);
