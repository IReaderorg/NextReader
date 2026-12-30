import AVFoundation
import Flutter
import MediaPlayer

/// Only an in-flight interruption can arm a single replay. A second paused
/// event (for example sleep timer expiry or a seek) invalidates that intent.
enum SpeechInterruption {
  case idle, pausing, paused, waitingForPause

  mutating func changed(phase: String?) -> Bool {
    guard phase == "paused" else {
      self = .idle
      return false
    }
    let resume = self == .waitingForPause
    self = self == .pausing ? .paused : .idle
    return resume
  }

  mutating func ended(shouldResume: Bool) -> Bool {
    let resume = shouldResume && self == .paused
    self = shouldResume && (self == .pausing || self == .waitingForPause) ? .waitingForPause : .idle
    return resume
  }
}

/// AVFoundation owns one active voice utterance or Rust-rendered audio clip.
/// No text, cover, session identifiers or server addresses go to Now Playing.
final class SpeechBridge: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
  private let channel: FlutterMethodChannel
  private let session = AVAudioSession.sharedInstance()
  private lazy var synthesizer: AVSpeechSynthesizer = {
    let value = AVSpeechSynthesizer()
    value.delegate = self
    value.usesApplicationAudioSession = true
    return value
  }()
  private var audio: AVAudioPlayer?
  private var utterance: AVSpeechUtterance?
  private var token: Int?
  private var complete: FlutterResult?
  private var active = false
  private var playing = false
  private var published = false
  private var interruption = SpeechInterruption.idle
  private var controlSession = 0
  private var release: DispatchWorkItem?
  private var controls: [(MPRemoteCommand, Any)] = []

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dev.omnira.app/ios_speech", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(false) }
      let args = call.arguments as? [String: Any] ?? [String: Any]()
      switch call.method {
      case "prepare":
        do { try self.activate(); result(nil) }
        catch { result(FlutterError(code: "speech.unavailable", message: nil, details: nil)) }
      case "voices":
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let preferred = AVSpeechSynthesisVoice(language: language)?.identifier
        let voices: [[String: Any]] = AVSpeechSynthesisVoice.speechVoices().map { voice in
          ["identifier": voice.identifier, "label": voice.name, "language": voice.language,
           "preferred": voice.identifier == preferred]
        }
        result(voices)
      case "play": self.play(args, result: result)
      case "state": self.update(args); result(nil)
      case "cancel":
        // The first cancel is the controller silencing an active utterance.
        // A later stop while paused must also revoke an outstanding replay.
        if !self.playing { self.interruption = .idle }
        self.stop()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(interrupted(_:)),
                       name: AVAudioSession.interruptionNotification, object: session)
    center.addObserver(self, selector: #selector(rerouted(_:)),
                       name: AVAudioSession.routeChangeNotification, object: session)
  }

  private func activate() throws {
    release?.cancel()
    release = nil
    if active { return }
    try session.setCategory(.playback, mode: .spokenAudio)
    try session.setActive(true)
    active = true
  }

  private func play(_ args: [String: Any], result: @escaping FlutterResult) {
    interruption = .idle
    stop()
    guard let id = args["token"] as? Int, let rate = args["rate"] as? Double,
          (0.5...2).contains(rate) else { return result(false) }
    complete = result
    token = id
    do {
      try activate()
      if let wav = args["audio"] as? FlutterStandardTypedData {
        let player = try AVAudioPlayer(data: wav.data, fileTypeHint: AVFileType.wav.rawValue)
        player.delegate = self
        player.enableRate = true
        player.rate = Float(rate)
        audio = player
        guard player.play() else { return stop() }
        channel.invokeMethod("started", arguments: id)
        return
      }
      guard let text = args["text"] as? String, !text.isEmpty,
            let identifier = args["voice"] as? String, let tag = args["language"] as? String,
            let voice = AVSpeechSynthesisVoice(identifier: identifier), voice.language == tag,
            let pitch = args["pitch"] as? Double, (0.5...2).contains(pitch)
      else { return stop() }
      let speech = AVSpeechUtterance(string: text)
      speech.voice = voice
      speech.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate,
                       AVSpeechUtteranceDefaultSpeechRate * Float(rate)))
      speech.pitchMultiplier = Float(pitch)
      utterance = speech
      synthesizer.speak(speech)
    } catch { stop() }
  }

  private func finish(_ ok: Bool) {
    let reply = complete
    complete = nil
    token = nil
    utterance = nil
    audio = nil
    reply?(ok)
    // Give the controller time to advance without repeatedly taking focus.
    release?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, self.complete == nil, self.active else { return }
      try? self.session.setActive(false, options: .notifyOthersOnDeactivation)
      self.active = false
    }
    release = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
  }

  private func silence() {
    if utterance != nil {
      utterance = nil
      synthesizer.stopSpeaking(at: .immediate)
    }
    audio?.delegate = nil
    audio?.stop()
    audio = nil
  }

  private func stop() {
    silence()
    finish(false)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart speech: AVSpeechUtterance) {
    if speech === utterance, let token = token { channel.invokeMethod("started", arguments: token) }
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish speech: AVSpeechUtterance) {
    if speech === utterance { finish(true) }
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel speech: AVSpeechUtterance) {
    if speech === utterance { finish(false) }
  }
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    if player === audio { finish(flag) }
  }
  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    if player === audio { finish(false) }
  }

  private func attach(_ command: MPRemoteCommand, _ action: String) {
    let session = controlSession
    let target = command.addTarget { [weak self, weak command] _ in
      guard self != nil, command?.isEnabled == true else { return .commandFailed }
      DispatchQueue.main.async {
        guard let self = self, self.published, self.controlSession == session,
              command?.isEnabled == true else { return }
        self.interruption = .idle
        let toggle = self.playing ? "pause" : "play"
        self.channel.invokeMethod("command", arguments: action == "toggle" ? toggle : action)
      }
      return .success
    }
    controls.append((command, target))
  }

  private func detach() {
    controlSession &+= 1
    interruption = .idle
    for (command, target) in controls { command.removeTarget(target) }
    controls.removeAll()
    if published { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    published = false
  }

  private func update(_ state: [String: Any]) {
    let phase = state["phase"] as? String
    let resume = interruption.changed(phase: phase)
    playing = phase == "preparing" || phase == "speaking"
    if !playing && phase != "paused" {
      detach()
      return
    }
    let remote = MPRemoteCommandCenter.shared()
    if !published {
      attach(remote.playCommand, "play")
      attach(remote.pauseCommand, "pause")
      attach(remote.togglePlayPauseCommand, "toggle")
      attach(remote.stopCommand, "stop")
      attach(remote.previousTrackCommand, "previous")
      attach(remote.nextTrackCommand, "next")
      published = true
    }
    remote.playCommand.isEnabled = !playing
    remote.pauseCommand.isEnabled = playing
    remote.stopCommand.isEnabled = true
    remote.togglePlayPauseCommand.isEnabled = true
    remote.previousTrackCommand.isEnabled = state["previous"] as? Bool == true
    remote.nextTrackCommand.isEnabled = state["next"] as? Bool == true
    let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
    MPNowPlayingInfoCenter.default().nowPlayingInfo = [
      MPMediaItemPropertyTitle: title ?? "",
      MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
    ]
    if resume { channel.invokeMethod("command", arguments: "play") }
  }

  @objc private func interrupted(_ notification: Notification) {
    guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
    let options = (notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
    let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
    let respond = { [weak self] in
      guard let self = self else { return }
      if type == .began {
        if self.active && self.playing && self.token != nil { self.interruption = .pausing }
        self.active = false
        self.pauseForSystem()
      } else if type == .ended && self.interruption.ended(shouldResume: shouldResume) {
        self.channel.invokeMethod("command", arguments: "play")
      }
    }
    if Thread.isMainThread { respond() } else { DispatchQueue.main.async(execute: respond) }
  }

  @objc private func rerouted(_ notification: Notification) {
    guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
          AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
    DispatchQueue.main.async { [weak self] in
      self?.interruption = .idle
      self?.pauseForSystem()
    }
  }

  private func pauseForSystem() {
    guard playing else { return stop() }
    // Mute immediately. Completing play(false) before the controller has
    // invalidated its token would turn a valid pause into a playback error.
    let interrupted = token
    silence()
    channel.invokeMethod("command", arguments: "pause") { [weak self] _ in
      guard let self = self, let id = interrupted, self.token == id else { return }
      self.finish(false)
    }
  }

  deinit {
    channel.setMethodCallHandler(nil)
    NotificationCenter.default.removeObserver(self)
    detach()
    release?.cancel()
    if utterance != nil { synthesizer.stopSpeaking(at: .immediate) }
    audio?.stop()
    if active { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
  }
}
