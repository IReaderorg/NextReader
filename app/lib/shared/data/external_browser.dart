import 'package:url_launcher/url_launcher.dart';

/// Handoff for account authorization in the user's system browser.
Future<bool> openExternalBrowser(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);
