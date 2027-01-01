#include "speech_engine.h"

#include <SystemMediaTransportControlsInterop.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Media.Core.h>
#include <winrt/Windows.Media.Playback.h>
#include <winrt/Windows.Media.SpeechSynthesis.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Storage.Streams.h>

#include <atomic>
#include <cmath>
#include <stdexcept>
#include <string_view>
#include <utility>

#include <winrt/Windows.Globalization.h>

#include "speech_session.h"
#include "speech_server.h"
#include "speech_store.h"

namespace omnira {
namespace {
using namespace winrt::Windows::Media;
using namespace winrt::Windows::Media::SpeechSynthesis;
using winrt::Windows::Foundation::IAsyncOperation;
using winrt::Windows::Media::Playback::MediaPlayer;

constexpr UINT kSpeechMessage = WM_APP + 0x4e1;
constexpr UINT kPreviewMessage = WM_APP + 0x4e2;
constexpr UINT_PTR kSleepTimer = 0x4e5101;
constexpr UINT_PTR kWatchdog = 0x4e5102;
constexpr UINT_PTR kPreviewTimer = 0x4e5103;
constexpr UINT kPreviewTimeoutMs = 90000;
enum Notice : WPARAM { synthesized, rendered, ended, failed, previous, next, play, pause, stop };

// Posted WinRT and renderer events can outlive an engine on the same HWND.
LPARAM NextTag() {
  static std::atomic<LPARAM> next_tag{0};
  return ++next_tag;
}

bool Valid(double option) {
  return std::isfinite(option) && option >= .5 && option <= 2.0;
}

// Neither the plugin nor the playback session crosses this suspension point.
// Resolve the exact installed voice again in case the catalog has changed.
IAsyncOperation<SpeechSynthesisStream> RenderPreview(std::string id, std::string tag,
                                                   winrt::hstring sample) {
  auto cancelled = co_await winrt::get_cancellation_token();
  cancelled.enable_propagation();
  co_await winrt::resume_background();
  if (cancelled()) throw winrt::hresult_canceled();
  VoiceInformation selected{nullptr};
  for (const auto& voice : SpeechSynthesizer::AllVoices()) {
    if (winrt::to_string(voice.Id()) != id) continue;
    if (selected || winrt::to_string(voice.Language()) != tag) throw winrt::hresult_error(E_FAIL);
    selected = voice;
  }
  if (!selected || cancelled()) throw winrt::hresult_error(E_FAIL);
  SpeechSynthesizer synth;
  synth.Voice(selected);
  const auto matches = [&]() {
    const auto voice = synth.Voice();
    return voice && winrt::to_string(voice.Id()) == id && winrt::to_string(voice.Language()) == tag;
  };
  if (!matches() || cancelled()) throw winrt::hresult_error(E_FAIL);
  auto stream = co_await synth.SynthesizeTextToStreamAsync(sample);
  if (!matches() || cancelled()) throw winrt::hresult_error(E_FAIL);
  co_return stream;
}
}  // namespace

std::vector<SpeechVoice> SpeechEngine::Voices() {
  std::vector<SpeechVoice> voices;
  for (const auto& item : SpeechSynthesizer::AllVoices()) {
    const auto tag = item.Language();
    auto language = tag;
    try {
      language = winrt::Windows::Globalization::Language(tag).DisplayName();
    } catch (const winrt::hresult_error&) {
      // A voice may use an unrecognized locale. The original tag is still useful.
    }
    voices.push_back({winrt::to_string(item.Id()), winrt::to_string(item.DisplayName()),
                      winrt::to_string(tag), winrt::to_string(language)});
  }
  return voices;
}

class SpeechEngine::Impl {
 public:
  Impl(HWND window, Observer observer, bool muted, std::wstring settings_file)
      : window_(window), observer_(std::move(observer)), muted_(muted),
        settings_file_(std::move(settings_file)) {}

  ~Impl() {
    FinishPreview(false);
    CancelAudio();
    server_.Close();
    KillTimer(window_, kSleepTimer);
    CloseControls();
  }

  void SetRenderer(SpeechRenderer renderer) { server_.Bind(std::move(renderer)); }

  bool PreviewVoice(const std::string& request, const std::string& voice, const std::string& tag,
                    const std::string& text, PreviewReply reply) {
    if (session_ || preview_ || server_.Active()) return false;
    if (voice.empty() || voice.size() > 4096 || tag.empty() || tag.size() > 255 ||
        text.empty() || text.size() > 1500 || text.find('\0') != std::string::npos) {
      throw std::invalid_argument("Invalid voice preview.");
    }
    const auto sample = winrt::to_hstring(text);
    constexpr std::wstring_view spaces =
        L" \t\n\r\v\f\x0085\u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006"
        L"\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000\ufeff";
    if (sample.size() > 500 || winrt::to_string(sample) != text ||
        std::wstring_view(sample).find_first_not_of(spaces) == std::wstring_view::npos) {
      throw std::invalid_argument("Invalid voice preview.");
    }
    auto preview = std::make_unique<Preview>();
    preview->request = request;
    preview->tag = NextTag();
    preview->deadline = GetTickCount64() + kPreviewTimeoutMs;
    preview->reply = std::move(reply);
    preview_ = std::move(preview);
    try {
      if (!SetTimer(window_, kPreviewTimer, kPreviewTimeoutMs, nullptr)) {
        FinishPreview(std::nullopt);
        return true;
      }
      preview_->pending = RenderPreview(voice, tag, sample);
      preview_->pending.Completed([hwnd = window_, token = preview_->tag](const auto&, auto status) {
        const auto event = status == winrt::Windows::Foundation::AsyncStatus::Completed
                               ? synthesized : failed;
        PostMessage(hwnd, kPreviewMessage, event, token);
      });
    } catch (...) {
      FinishPreview(std::nullopt);
    }
    return true;
  }

  void CancelVoicePreview(const std::string& request) noexcept {
    if (preview_ && preview_->request == request) FinishPreview(false);
  }

  void Listen() {
    try {
      if (!server_.Active()) EnsureVoice();
      Publish();
    } catch (const winrt::hresult_error&) {
      Finish("Install a speech voice in Windows language settings.");
    }
  }

  void ClearResume() {
    chapter_key_.clear();
    if (store_ && !store_->ClearPosition()) {
      throw std::runtime_error("Could not clear saved narration progress.");
    }
    Publish();
  }

  bool HasBookPosition(const std::string& book) const {
    // A query before initialization must not create a voice or publish state.
    return !store_ || store_->HasBookPosition(book);
  }

  bool HasPreviousPosition(const std::string& book) const {
    return store_ && store_->Current().HasPrevious(book);
  }

  int PreviousPosition(const SpeechChapter& chapter) const {
    if (!chapter.remember || chapter.slot.empty() || !HasPreviousPosition(chapter.book)) return 0;
    const auto content = Validate(chapter.id, chapter.title, chapter.text, chapter.book,
                                  chapter.remember, chapter.slot);
    const auto at = store_->Current().Previous(chapter.book, ChapterKey(chapter.title, chapter.text));
    if (!at) return 0;
    SpeechSession sample{std::wstring(content)};
    return sample.SeekTo(at) ? at : 0;
  }

  void Start(std::string id, std::string title, const std::string& text, std::optional<int> offset,
             std::string book, bool remember, std::string renderer, const std::string& slot, int merge_limit) {
    FinishPreview(false);
    server_.Validate(renderer);
    if (renderer.empty()) EnsureVoice();
    else EnsureStore();
    auto chapter = Prepare(std::move(id), std::move(title), text, !offset, std::move(book), remember, slot);
    if (offset && !chapter.session.SeekTo(*offset)) {
      throw std::invalid_argument("Invalid listening position.");
    }
    queued_.reset();
    merge_limit_ = std::clamp(merge_limit, 0, 300);
    server_.Start(std::move(renderer));
    Begin(std::move(chapter), false);
  }

  bool SeekTo(const std::string& id, int offset) {
    if (!session_ || state_.chapter_id != id || !session_->SeekTo(offset)) return false;
    AfterSeek();
    return true;
  }

  void AfterSeek() {
    CancelAudio();
    if (paused_) Publish();
    else Synthesize();
  }

  bool SwitchChapter(const std::string& after_id, SpeechChapter chapter) {
    if (!session_ || state_.chapter_id != after_id || chapter.id == after_id) return false;
    auto prepared = Prepare(std::move(chapter.id), std::move(chapter.title), chapter.text, false,
                            std::move(chapter.book), chapter.remember, chapter.slot);
    queued_.reset();
    Begin(std::move(prepared), true);
    return true;
  }

  void Enqueue(const std::string& after_id, std::optional<SpeechChapter> chapter) {
    if (!session_ || state_.chapter_id != after_id) return;
    if (!chapter) {
      queued_.reset();
    } else if (chapter->id != after_id) {
      queued_ = Prepare(std::move(chapter->id), std::move(chapter->title), chapter->text, false,
                        std::move(chapter->book), chapter->remember, chapter->slot);
    }
  }

  bool EnqueueLocal(const std::string& after_id, std::optional<SpeechChapter> chapter) {
    if (!session_ || state_.chapter_id != after_id) return false;
    if (!chapter) {
      if (queued_ && queued_->local_only) queued_.reset();
      return true;
    }
    // A renderer change always starts a new session and clears the queue.
    // WinRT voices are device-only. Never stage a translation for a renderer.
    if (server_.Active() || paused_ || session_->Finished() || queued_ || !scoped_ ||
        chapter->id == after_id || !chapter->remember || chapter->slot.empty() ||
        book_key_.empty() || chapter->book != book_key_) return false;
    Enqueue(after_id, std::move(chapter));
    queued_->local_only = true;
    return true;
  }

  void Configure(std::optional<double> rate, std::optional<double> pitch,
                 std::optional<std::string> voice, std::optional<int> minutes) {
    if ((rate && !Valid(*rate)) || (pitch && !Valid(*pitch)) ||
        (minutes && (*minutes < 0 || *minutes > 120))) {
      throw std::invalid_argument("Invalid speech setting.");
    }
    if (voice) {
      EnsureVoice();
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
    EnsureStore();
    if (rate) state_.rate = *rate;
    if (pitch) state_.pitch = *pitch;
    if (minutes) {
      state_.minutes = *minutes;
      StartTimer();
    }
    if (server_.Active()) {
      if (rate && player_) player_.PlaybackSession().PlaybackRate(*rate);
    } else if (session_ && (voice || rate || pitch)) {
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
      FinishPreview(false);
      Finish();
      return;
    }
    if (!session_) return;
    switch (command) {
      case SpeechCommand::pause:
        paused_ = true;
        DisarmWatchdog();
        if (server_.Active() && !player_) CancelAudio();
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
        AfterSeek();
        return;
      case SpeechCommand::stop:
        break;
    }
    Publish();
  }

  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == kPreviewMessage || (message == WM_TIMER && wparam == kPreviewTimer)) {
      if (!preview_ || (message == kPreviewMessage && lparam != preview_->tag)) return true;
      if (GetTickCount64() >= preview_->deadline) {
        FinishPreview(std::nullopt);
      } else if (message == kPreviewMessage) {
        PreviewEvent(wparam);
      }
      return true;
    }
    if (message == WM_TIMER) {
      if (wparam == kSleepTimer) {
        if (!deadline_ || GetTickCount64() < deadline_) return true;
        KillTimer(window_, kSleepTimer);
        deadline_ = 0;
        state_.minutes = 0;
        Control(SpeechCommand::pause);
        return true;
      }
      if (wparam == kWatchdog) {
        // KillTimer does not retract a WM_TIMER already queued for delivery.
        if (!watchdog_deadline_) return true;
        const auto now = GetTickCount64();
        if (now < watchdog_deadline_) {
          SetTimer(window_, kWatchdog, static_cast<UINT>(watchdog_deadline_ - now), nullptr);
          return true;
        }
        Finish("Speech stopped responding. Try another voice.");
        return true;
      }
    }
    if (message != kSpeechMessage) return false;
    if (lparam != generation_ || !session_) return true;
    switch (wparam) {
      case rendered:
        if (auto stream = server_.Take()) {
          PlayMedia(stream, L"audio/wav");
        } else {
          Finish("The speech server did not return playable WAV audio.");
        }
        break;
      case synthesized:
        if (pending_) PlayStream();
        break;
      case ended:
        CancelAudio();
        session_->Advance();
        if (session_->Finished() && queued_) {
          auto chapter = std::move(*queued_);
          queued_.reset();
          Begin(std::move(chapter), true);
        } else if (session_->Finished()) {
          Finish();
        } else if (!paused_) {
          Synthesize();
        } else {
          Publish();
        }
        break;
      case failed:
        Finish(server_.Active() ? "The speech server could not play this passage. Check the endpoint and WAV output."
                                : "Windows could not play this chapter. Try another voice.");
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
    server_.Close();
    CloseControls();
    KillTimer(window_, kSleepTimer);
    deadline_ = 0;
    state_.minutes = 0;
    state_.chapter_id.clear();
    state_.title.clear();
    state_.error = std::move(error);
    if (session_ && session_->Finished()) Persist();
    session_.reset();
    queued_.reset();
    Publish();
  }

 private:
  struct Preview {
    std::string request;
    LPARAM tag = 0;
    ULONGLONG deadline = 0;
    PreviewReply reply;
    IAsyncOperation<SpeechSynthesisStream> pending{nullptr};
    MediaPlayer player{nullptr};
  };

  // Preview events must never reach Finish(), Publish() or the speech store.
  void FinishPreview(std::optional<bool> result) noexcept {
    if (!preview_) return;
    auto active = std::move(preview_);
    KillTimer(window_, kPreviewTimer);
    try {
      if (active->pending) active->pending.Cancel();
    } catch (...) {}
    try {
      if (active->player) active->player.Close();
    } catch (...) {}
    try {
      active->reply(result);
    } catch (...) {}
  }

  void PreviewEvent(WPARAM event) noexcept {
    const auto tag = preview_->tag;
    try {
      if (event == failed) {
        FinishPreview(std::nullopt);
      } else if (event == ended && preview_->player) {
        FinishPreview(true);
      } else if (event == synthesized && preview_->pending) {
        const auto pending = preview_->pending;
        const auto stream = pending.GetResults();
        if (!stream || !stream.Size()) throw winrt::hresult_error(E_FAIL);
        MediaPlayer player;
        if (!preview_ || preview_->tag != tag) {
          player.Close();
          return;
        }
        preview_->pending = nullptr;
        preview_->player = player;
        player.AutoPlay(false);
        PreparePlayer(player, kPreviewMessage, tag);
        player.Source(Core::MediaSource::CreateFromStream(stream, stream.ContentType()));
        if (!preview_ || preview_->tag != tag) return;
        if (GetTickCount64() >= preview_->deadline) {
          FinishPreview(std::nullopt);
          return;
        }
        player.Play();
      }
    } catch (...) {
      if (preview_ && preview_->tag == tag) FinishPreview(std::nullopt);
    }
  }

  struct PreparedChapter {
    std::string id;
    std::string title;
    std::string key;
    std::string book;
    SpeechSession session;
    bool scoped;
    bool local_only = false;
  };

  static winrt::hstring Validate(const std::string& id, const std::string& title,
                                 const std::string& text, const std::string& book,
                                 bool remember, const std::string& slot) {
    const auto valid = [](const std::string& digest) {
      return digest.size() == 64 && digest.find_first_not_of("0123456789abcdef") == std::string::npos;
    };
    if ((!book.empty() && !valid(book)) ||
        (!slot.empty() && (!remember || book.empty() || !valid(slot)))) {
      throw std::invalid_argument("Invalid book scope.");
    }
    if (id.empty() || id.size() > 128 || text.size() > 6000000 || title.size() > 4096) {
      throw std::invalid_argument("This chapter exceeds the speech limits.");
    }
    const auto content = winrt::to_hstring(text);
    if (content.size() > 2000000) {
      throw std::invalid_argument("Choose a chapter under two million characters.");
    }
    return content;
  }

  PreparedChapter Prepare(std::string id, std::string title, const std::string& text, bool resume,
                          std::string book, bool remember, const std::string& slot) {
    const auto content = Validate(id, title, text, book, remember, slot);
    auto key = settings_file_.empty() || !remember ? std::string{} : ChapterKey(title, text, slot);
    const auto& saved = store_->Current();
    auto chapter = SpeechSession(std::wstring(content), resume ? saved.Resume(book, key, !slot.empty()) : 0);
    if (chapter.Finished()) throw std::invalid_argument("This chapter is empty.");
    return {std::move(id), std::move(title), std::move(key), std::move(book),
            std::move(chapter), !slot.empty()};
  }

  void Begin(PreparedChapter chapter, bool continuing) {
    CancelAudio();
    chapter_key_ = std::move(chapter.key);
    book_key_ = std::move(chapter.book);
    scoped_ = chapter.scoped;
    session_ = std::move(chapter.session);
    session_->SetMergeLimit(merge_limit_);
    state_.chapter_id = std::move(chapter.id);
    state_.title = std::move(chapter.title);
    state_.error.clear();
    if (!continuing) {
      paused_ = false;
      StartTimer();
    }
    AttachControls();
    if (paused_) {
      Publish();
    } else {
      Synthesize();
    }
  }

  void EnsureStore() {
    if (store_) return;
    store_ = std::make_unique<SpeechStore>(settings_file_);
    const auto& saved = store_->Current();
    state_.rate = saved.rate;
    state_.pitch = saved.pitch;
  }

  void EnsureVoice() {
    if (synth_) return;
    EnsureStore();
    const auto& saved = store_->Current();
    SpeechSynthesizer synth;
    const auto voice = synth.Voice();
    if (!voice) throw winrt::hresult_error(E_FAIL);
    state_.voice = winrt::to_string(voice.Id());
    state_.voices.clear();
    for (const auto& item : SpeechSynthesizer::AllVoices()) {
      const auto id = winrt::to_string(item.Id());
      if (saved.voice == id) {
        synth.Voice(item);
        state_.voice = id;
      }
      state_.voices.emplace(id,
          winrt::to_string(item.DisplayName()) + " (" + winrt::to_string(item.Language()) + ")");
    }
    synth_ = std::move(synth);
  }

  void Synthesize() {
    if (server_.Active()) {
      server_.Render(state_.chapter_id, session_->Offset(), static_cast<int>(session_->Current().size()),
                     std::to_string(generation_), [hwnd = window_, tag = generation_](bool success) {
        PostMessage(hwnd, kSpeechMessage, success ? rendered : failed, tag);
      });
      ArmWatchdog();
      Publish();
      return;
    }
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
    PlayMedia(stream, stream.ContentType());
  }

  void PreparePlayer(const MediaPlayer& player, UINT message, LPARAM tag) const {
    player.IsMuted(muted_);
    player.CommandManager().IsEnabled(false);
    player.MediaEnded([hwnd = window_, message, tag](const auto&, const auto&) {
      PostMessage(hwnd, message, ended, tag);
    });
    player.MediaFailed([hwnd = window_, message, tag](const auto&, const auto&) {
      PostMessage(hwnd, message, failed, tag);
    });
  }

  void PlayMedia(const winrt::Windows::Storage::Streams::IRandomAccessStream& stream,
                 const winrt::hstring& content_type) {
    player_ = MediaPlayer();
    PreparePlayer(player_, kSpeechMessage, generation_);
    player_.Source(Core::MediaSource::CreateFromStream(stream, content_type));
    if (server_.Active()) {
      player_.PlaybackSession().PlaybackRate(state_.rate);
      ArmWatchdog();
    }
    if (!paused_) player_.Play();
    Publish();
  }

  void CancelAudio() noexcept {
    generation_ = NextTag();
    DisarmWatchdog();
    server_.Cancel();
    try {
      if (pending_) pending_.Cancel();
    } catch (const winrt::hresult_error&) {}
    pending_ = nullptr;
    try {
      if (player_) player_.Close();
    } catch (const winrt::hresult_error&) {}
    player_ = nullptr;
  }

  void DisarmWatchdog() noexcept {
    watchdog_deadline_ = 0;
    KillTimer(window_, kWatchdog);
  }

  void ArmWatchdog() {
    const UINT delay = server_.Active() ? 200000 : 180000;
    watchdog_deadline_ = GetTickCount64() + delay;
    SetTimer(window_, kWatchdog, delay, nullptr);
  }

  void StartTimer() {
    KillTimer(window_, kSleepTimer);
    deadline_ = 0;
    if (session_ && state_.minutes > 0) {
      const auto delay = static_cast<UINT>(state_.minutes * 60000);
      deadline_ = GetTickCount64() + delay;
      SetTimer(window_, kSleepTimer, delay, nullptr);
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
      display.MusicProperties().Artist(L"Omnira");
      display.Update();
    } catch (const winrt::hresult_error&) {
      // An older desktop may not expose the system media transport.
      CloseControls();
    }
  }

  void UpdateControls() {
    if (!controls_) return;
    try {
      if (!buttons_ || buttons_tag_ != generation_) {
        if (buttons_) controls_.ButtonPressed(buttons_);
        buttons_tag_ = generation_;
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
      }
      const auto status = paused_ ? MediaPlaybackStatus::Paused :
                          (pending_ || server_.Pending()) ? MediaPlaybackStatus::Changing : MediaPlaybackStatus::Playing;
      if (!controls_synced_ || controls_next_ != state_.can_next) {
        controls_.IsNextEnabled(state_.can_next);
        controls_next_ = state_.can_next;
      }
      if (!controls_synced_ || controls_previous_ != state_.can_previous) {
        controls_.IsPreviousEnabled(state_.can_previous);
        controls_previous_ = state_.can_previous;
      }
      if (!controls_synced_ || controls_status_ != status) {
        controls_.PlaybackStatus(status);
        controls_status_ = status;
      }
      controls_synced_ = true;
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
    buttons_tag_ = 0;
    controls_synced_ = false;
    controls_ = nullptr;
  }

  void Persist() {
    if (!store_) return;
    auto saved = store_->Current();
    saved.rate = state_.rate;
    saved.pitch = state_.pitch;
    if (synth_) saved.voice = state_.voice;
    if (session_ && !chapter_key_.empty()) {
      saved.Mark(book_key_, chapter_key_, session_->Finished() ? 0 : session_->Offset(), scoped_);
    }
    store_->Save(std::move(saved));
    state_.has_position = store_->Current().HasPosition();
  }

  void Publish() {
    Persist();
    state_.phase = !state_.error.empty() ? "failed" :
                   !session_ ? "idle" : paused_ ? "paused" :
                   (pending_ || server_.Pending()) ? "preparing" : "speaking";
    state_.can_previous = session_ && session_->HasPrevious();
    state_.can_next = session_ && session_->HasNext();
    state_.progress = session_ ? session_->Progress() : 0;
    state_.offset = session_ ? session_->Offset() : 0;
    state_.merged_end = session_ ? session_->MergedEnd() : 0;
    const auto now = GetTickCount64();
    state_.remaining_ms = deadline_ > now ? static_cast<int>(deadline_ - now) : 0;
    UpdateControls();
    observer_(state_);
  }

  ULONGLONG deadline_ = 0;
  ULONGLONG watchdog_deadline_ = 0;
  HWND window_;
  Observer observer_;
  bool muted_;
  std::unique_ptr<Preview> preview_;
  std::wstring settings_file_;
  std::unique_ptr<SpeechStore> store_;
  std::string chapter_key_;
  std::string book_key_;
  bool scoped_ = false;
  bool paused_ = false;
  LPARAM generation_ = 0;
  SpeechState state_;
  SpeechServer server_;
  int merge_limit_ = 0;
  std::optional<SpeechSession> session_;
  std::optional<PreparedChapter> queued_;
  SpeechSynthesizer synth_{nullptr};
  IAsyncOperation<SpeechSynthesisStream> pending_{nullptr};
  MediaPlayer player_{nullptr};
  SystemMediaTransportControls controls_{nullptr};
  winrt::event_token buttons_{};
  LPARAM buttons_tag_ = 0;
  bool controls_synced_ = false;
  bool controls_next_ = false;
  bool controls_previous_ = false;
  MediaPlaybackStatus controls_status_ = MediaPlaybackStatus::Closed;
};

SpeechEngine::SpeechEngine(HWND window, Observer observer, bool muted, std::wstring settings_file)
    : impl_(std::make_unique<Impl>(window, std::move(observer), muted, std::move(settings_file))) {}
SpeechEngine::~SpeechEngine() = default;
bool SpeechEngine::PreviewVoice(const std::string& request, const std::string& voice,
                                const std::string& tag, const std::string& text, PreviewReply reply) {
  return impl_->PreviewVoice(request, voice, tag, text, std::move(reply));
}
void SpeechEngine::CancelVoicePreview(const std::string& request) noexcept {
  impl_->CancelVoicePreview(request);
}
void SpeechEngine::Listen() { impl_->Listen(); }
void SpeechEngine::SetRenderer(SpeechRenderer renderer) { impl_->SetRenderer(std::move(renderer)); }
void SpeechEngine::ClearResume() { impl_->ClearResume(); }
bool SpeechEngine::HasBookPosition(const std::string& book) const {
  return impl_->HasBookPosition(book);
}
bool SpeechEngine::HasPreviousPosition(const std::string& book) const {
  return impl_->HasPreviousPosition(book);
}
int SpeechEngine::PreviousPosition(const SpeechChapter& chapter) const {
  return impl_->PreviousPosition(chapter);
}
void SpeechEngine::Start(std::string id, std::string title, const std::string& text,
                         std::optional<int> offset, std::string book, bool remember,
                         std::string renderer, std::string slot, int merge_limit) {
  impl_->Start(std::move(id), std::move(title), text, offset, std::move(book), remember,
               std::move(renderer), slot, merge_limit);
}
bool SpeechEngine::SeekTo(const std::string& id, int offset) {
  return impl_->SeekTo(id, offset);
}
bool SpeechEngine::SwitchChapter(const std::string& after_id, SpeechChapter chapter) {
  return impl_->SwitchChapter(after_id, std::move(chapter));
}
void SpeechEngine::Enqueue(const std::string& after_id, std::optional<SpeechChapter> chapter) {
  impl_->Enqueue(after_id, std::move(chapter));
}

bool SpeechEngine::EnqueueLocal(const std::string& after_id, std::optional<SpeechChapter> chapter) {
  return impl_->EnqueueLocal(after_id, std::move(chapter));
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
}  // namespace omnira
