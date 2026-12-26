part of 'app_strings.dart';

extension PlayerTransportStrings on AppStrings {
  String get playerMute => _text('playerTransport.mute', 'Mute');
  String get playerUnmute => _text('playerTransport.unmute', 'Unmute');
  String get playerVolume => _text('playerTransport.volume', 'Volume');
  String get playerPosition =>
      _text('playerTransport.position', 'Playback position');
  String get playerFullscreen =>
      _text('playerTransport.fullscreen', 'Full screen');
  String get playerSwitch =>
      _text('playerTransport.switch', 'Server and quality');
  String get playerRestartWarning => _text(
    'playerTransport.restartWarning',
    'This stream does not support seeking. Switch and start from the beginning?',
  );
}
