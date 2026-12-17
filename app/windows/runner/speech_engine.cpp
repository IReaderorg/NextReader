#include "speech_engine.h"

#include <SystemMediaTransportControlsInterop.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Media.Core.h>
#include <winrt/Windows.Media.Playback.h>
#include <winrt/Windows.Media.SpeechSynthesis.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Storage.Streams.h>

#include <cmath>
#include <stdexcept>
#include <utility>

#include "speech_session.h"

namespace nextreader {
namespace {
using namespace winrt::Windows::Media;
using namespace winrt::Windows::Media::SpeechSynthesis;
using winrt::Windows::Foundation::IAsyncOperation;
using winrt::Windows::Media::Playback::MediaPlayer;

constexpr UINT kSpeechMessage = WM_APP + 0x4e1;
constexpr UINT_PTR kSleepTimer = 0x4e5101;
constexpr UINT_PTR kWatchdog = 0x4e5102;
enum Notice : WPARAM { synthesized, ended, failed, previous, next, play, pause, stop };

bool Valid(double option) {
  return std::isfinite(option) && option >= .5 && option <= 2.0;
}
}  // namespace

class SpeechEngine::Impl {
 public:
  Impl(HWND window, Observer observer, bool muted)
      : window_(window), observer_(std::move(observer)), muted_(muted) {}

  ~Impl() {
    CancelAudio();
    KillTimer(window_, kSleepTimer);
    CloseControls();
  }

  void Listen() {
    try {
      EnsureVoice();
      Publish();
    } catch (const winrt::hresult_error&) {
      Finish("Install a speech voice in Windows language settings.");
    }
  }

  void Start(std::string id, std::string title, const std::string& text) {
    const auto content = winrt::to_hstring(text);
    if (id.empty() || content.size() > 2000000) {
      throw std::invalid_argument("Choose a chapter under two million characters.");
    }
    auto chapter = SpeechSession(std::wstring(content));
    if (chapter.Finished()) throw std::invalid_argument("This chapter is empty.");
    EnsureVoice();
    CancelAudio();
    session_ = std::move(chapter);
    state_.chapter_id = std::move(id);
    state_.title = std::move(title);
    state_.error.clear();
    paused_ = false;
    StartTimer();
    AttachControls();
    Synthesize();
  }

  void Configure(std::optional<double> rate, std::optional<double> pitch,
                 std::optional<std::string> voice, std::optional<int> minutes) {
    if ((rate && !Valid(*rate)) || (pitch && !Valid(*pitch)) ||
        (minutes && (*minutes < 0 || *minutes > 120))) {
      throw std::invalid_argument("Invalid speech setting.");
    }
    EnsureVoice();
    if (voice) {
      if (!state_.voices.count(*voice)) {
        throw std::invalid_argument("This voice is unavailable.");
      }
      for (const auto& option : SpeechSynthesizer::AllVoices()) {
        if (winrt::to_string(option.Id()) == *voice) {
          synth_.Voice(option);
          state_.voice = *voice;
          break;
        }
      }
    }
    if (rate) state_.rate = *rate;
    if (pitch) state_.pitch = *pitch;
    if (minutes) {
      state_.minutes = *minutes;
      StartTimer();
    }
    if (session_ && (voice || rate || pitch)) {
      CancelAudio();
      if (!paused_) {
        Synthesize();
        return;
      }
    }
    Publish();
  }

  void Control(SpeechCommand command) {
    if (command == SpeechCommand::stop) {
      Finish();
      return;
    }
    if (!session_) return;
    switch (command) {
      case SpeechCommand::pause:
        paused_ = true;
        KillTimer(window_, kWatchdog);
        if (player_) player_.Pause();
        break;
      case SpeechCommand::resume:
        if (!paused_) return;
        paused_ = false;
        if (player_) {
          player_.Play();
        } else if (!pending_) {
          Synthesize();
          return;
        }
        ArmWatchdog();
        break;
      case SpeechCommand::previous:
      case SpeechCommand::next:
        if (!session_->Seek(command == SpeechCommand::next)) return;
        CancelAudio();
        if (!paused_) {
          Synthesize();
          return;
        }
        break;
      case SpeechCommand::stop:
        break;
    }
    Publish();
  }

  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == WM_TIMER) {
      if (wparam == kSleepTimer) {
        KillTimer(window_, kSleepTimer);
        state_.minutes = 0;
        Control(SpeechCommand::pause);
        return true;
      }
      if (wparam == kWatchdog) {
        Finish("Speech stopped responding. Try another voice.");
        return true;
      }
    }
    if (message != kSpeechMessage) return false;
    if (lparam != generation_ || !session_) return true;
    switch (wparam) {
      case synthesized:
        if (pending_) PlayStream();
        break;
      case ended:
        CancelAudio();
        session_->Advance();
        if (session_->Finished()) {
          Finish();
        } else if (!paused_) {
          Synthesize();
        } else {
          Publish();
        }
        break;
      case failed:
        Finish("Windows could not play this chapter. Try another voice.");
        break;
      case play:
        Control(SpeechCommand::resume);
        break;
      case pause:
        Control(SpeechCommand::pause);
        break;
      case previous:
        Control(SpeechCommand::previous);
        break;
      case next:
        Control(SpeechCommand::next);
        break;
      case stop:
        Control(SpeechCommand::stop);
        break;
    }
    return true;
  }

  void Finish(std::string error = {}) {
    CancelAudio();
    CloseControls();
    KillTimer(window_, kSleepTimer);
    state_.minutes = 0;
    state_.chapter_id.clear();
    state_.title.clear();
    state_.error = std::move(error);
    session_.reset();
    Publish();
  }

 private:
  void EnsureVoice() {
    if (synth_) return;
    SpeechSynthesizer synth;
    const auto voice = synth.Voice();
    if (!voice) throw winrt::hresult_error(E_FAIL);
    state_.voice = winrt::to_string(voice.Id());
    state_.voices.clear();
    for (const auto& item : SpeechSynthesizer::AllVoices()) {
      state_.voices.emplace(winrt::to_string(item.Id()),
          winrt::to_string(item.DisplayName()) + " (" + winrt::to_string(item.Language()) + ")");
    }
    synth_ = std::move(synth);
  }

  void Synthesize() {
    synth_.Options().SpeakingRate(state_.rate);
    synth_.Options().AudioPitch(state_.pitch);
    pending_ = synth_.SynthesizeTextToStreamAsync(winrt::hstring(session_->Current()));
    pending_.Completed([hwnd = window_, tag = generation_](const auto&, auto status) {
      const auto event = status == winrt::Windows::Foundation::AsyncStatus::Completed ?
          synthesized : failed;
      PostMessage(hwnd, kSpeechMessage, event, tag);
    });
    ArmWatchdog();
    Publish();
  }

  void PlayStream() {
    auto stream = pending_.GetResults();
    pending_ = nullptr;
    if (!stream || !stream.Size()) {
      Finish("The selected voice did not produce speech.");
      return;
    }
    player_ = MediaPlayer();
    player_.IsMuted(muted_);
    player_.CommandManager().IsEnabled(false);
    player_.MediaEnded([hwnd = window_, tag = generation_](const auto&, const auto&) {
      PostMessage(hwnd, kSpeechMessage, ended, tag);
    });
    player_.MediaFailed([hwnd = window_, tag = generation_](const auto&, const auto&) {
      PostMessage(hwnd, kSpeechMessage, failed, tag);
    });
    player_.Source(Core::MediaSource::CreateFromStream(stream, stream.ContentType()));
    if (!paused_) player_.Play();
    Publish();
  }

  void CancelAudio() noexcept {
    ++generation_;
    KillTimer(window_, kWatchdog);
    try {
      if (pending_) pending_.Cancel();
    } catch (const winrt::hresult_error&) {}
    pending_ = nullptr;
    try {
      if (player_) player_.Close();
    } catch (const winrt::hresult_error&) {}
    player_ = nullptr;
  }

  void ArmWatchdog() {
    SetTimer(window_, kWatchdog, 180000, nullptr);
  }

  void StartTimer() {
    KillTimer(window_, kSleepTimer);
    if (session_ && state_.minutes > 0) {
      SetTimer(window_, kSleepTimer, static_cast<UINT>(state_.minutes * 60000), nullptr);
    }
  }

  void AttachControls() {
    if (muted_) return;
    CloseControls();
    try {
      auto interop = winrt::get_activation_factory<SystemMediaTransportControls,
                                                   ISystemMediaTransportControlsInterop>();
      winrt::check_hresult(interop->GetForWindow(window_, winrt::guid_of<SystemMediaTransportControls>(),
                                                 winrt::put_abi(controls_)));
      controls_.IsPlayEnabled(true);
      controls_.IsPauseEnabled(true);
      controls_.IsStopEnabled(true);
      controls_.IsEnabled(true);
      auto display = controls_.DisplayUpdater();
      display.Type(MediaPlaybackType::Music);
      display.MusicProperties().Title(winrt::to_hstring(state_.title));
      display.MusicProperties().Artist(L"NextReader");
      display.Update();
    } catch (const winrt::hresult_error&) {
      // An older desktop may not expose the system media transport.
      CloseControls();
    }
  }

  void UpdateControls() {
    if (!controls_) return;
    try {
      if (buttons_) controls_.ButtonPressed(buttons_);
      buttons_ = controls_.ButtonPressed(
          [hwnd = window_, tag = generation_](const auto&, const auto& args) {
            switch (args.Button()) {
              case SystemMediaTransportControlsButton::Play:
                PostMessage(hwnd, kSpeechMessage, play, tag);
                break;
              case SystemMediaTransportControlsButton::Pause:
                PostMessage(hwnd, kSpeechMessage, pause, tag);
                break;
              case SystemMediaTransportControlsButton::Stop:
                PostMessage(hwnd, kSpeechMessage, stop, tag);
                break;
              case SystemMediaTransportControlsButton::Previous:
                PostMessage(hwnd, kSpeechMessage, previous, tag);
                break;
              case SystemMediaTransportControlsButton::Next:
                PostMessage(hwnd, kSpeechMessage, next, tag);
                break;
              default:
                break;
            }
          });
      controls_.IsNextEnabled(state_.can_next);
      controls_.IsPreviousEnabled(state_.can_previous);
      controls_.PlaybackStatus(paused_ ? MediaPlaybackStatus::Paused :
                              pending_ ? MediaPlaybackStatus::Changing : MediaPlaybackStatus::Playing);
    } catch (const winrt::hresult_error&) {
      CloseControls();
    }
  }

  void CloseControls() noexcept {
    if (!controls_) return;
    try {
      if (buttons_) controls_.ButtonPressed(buttons_);
      controls_.PlaybackStatus(MediaPlaybackStatus::Stopped);
      controls_.IsEnabled(false);
    } catch (const winrt::hresult_error&) {}
    buttons_ = {};
    controls_ = nullptr;
  }

  void Publish() {
    state_.phase = !state_.error.empty() ? "failed" :
                   !session_ ? "idle" : paused_ ? "paused" :
                   pending_ ? "preparing" : "speaking";
    state_.can_previous = session_ && session_->HasPrevious();
    state_.can_next = session_ && session_->HasNext();
    state_.progress = session_ ? session_->Progress() : 0;
    UpdateControls();
    observer_(state_);
  }

  HWND window_;
  Observer observer_;
  bool muted_;
  bool paused_ = false;
  LPARAM generation_ = 0;
  SpeechState state_;
  std::optional<SpeechSession> session_;
  SpeechSynthesizer synth_{nullptr};
  IAsyncOperation<SpeechSynthesisStream> pending_{nullptr};
  MediaPlayer player_{nullptr};
  SystemMediaTransportControls controls_{nullptr};
  winrt::event_token buttons_{};
};

SpeechEngine::SpeechEngine(HWND window, Observer observer, bool muted)
    : impl_(std::make_unique<Impl>(window, std::move(observer), muted)) {}
SpeechEngine::~SpeechEngine() = default;
void SpeechEngine::Listen() { impl_->Listen(); }
void SpeechEngine::Start(std::string id, std::string title, const std::string& text) {
  impl_->Start(std::move(id), std::move(title), text);
}
void SpeechEngine::Control(SpeechCommand command) { impl_->Control(command); }
void SpeechEngine::Configure(std::optional<double> rate, std::optional<double> pitch,
                             std::optional<std::string> voice, std::optional<int> minutes) {
  impl_->Configure(rate, pitch, std::move(voice), minutes);
}
bool SpeechEngine::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) noexcept {
  try {
    return impl_->HandleMessage(message, wparam, lparam);
  } catch (...) {
    impl_->Finish("Windows speech is unavailable.");
    return true;
  }
}
}  // namespace nextreader
