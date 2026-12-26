#pragma once

#include <windows.h>

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace nextreader {

enum class SpeechCommand { resume, pause, previous, next, stop };

struct SpeechChapter {
  std::string id;
  std::string title;
  std::string text;
  std::string book{};
  bool remember = true;
  std::string slot{};
};

// The engine sends cursor metadata only. The Dart owner selects an explicitly
// authorized book and returns a checked PCM waveform, never a file or URL.
struct SpeechRequest {
  std::string method;
  std::string renderer;
  std::string request;
  std::string id;
  int start = 0;
  int length = 0;
};

using RenderedAudio = std::function<void(std::vector<uint8_t>)>;
using SpeechRenderer = std::function<void(const SpeechRequest&, RenderedAudio)>;

struct SpeechVoice {
  std::string id;
  std::string name;
  std::string tag;
  std::string language;
};

struct SpeechState {
  std::string chapter_id;
  std::string title;
  std::string phase = "idle";
  std::string error;
  std::string voice;
  std::map<std::string, std::string> voices;
  double rate = 1;
  double pitch = 1;
  double progress = 0;
  int minutes = 0;
  int offset = 0;
  int merged_end = 0;
  int remaining_ms = 0;
  bool can_previous = false;
  bool can_next = false;
  bool has_position = false;
};

// All commands and state changes run on the window thread. WinRT does synthesis
// asynchronously and posts back a generation number, never an owning pointer.
class SpeechEngine {
 public:
  using Observer = std::function<void(const SpeechState&)>;
  // A started audition replies once on the window thread. An empty result
  // reports an unavailable device voice or playback failure.
  using PreviewReply = std::function<void(std::optional<bool>)>;
  SpeechEngine(HWND window, Observer observer, bool muted = false,
               std::wstring settings_file = {});
  ~SpeechEngine();

  static std::vector<SpeechVoice> Voices();
  bool PreviewVoice(const std::string& request, const std::string& voice,
                    const std::string& tag, const std::string& text, PreviewReply reply);
  void CancelVoicePreview(const std::string& request) noexcept;
  void Listen();
  void ClearResume();
  bool HasBookPosition(const std::string& book) const;
  bool HasPreviousPosition(const std::string& book) const;
  int PreviousPosition(const SpeechChapter& chapter) const;
  void SetRenderer(SpeechRenderer renderer);
  void Start(std::string id, std::string title, const std::string& text,
             std::optional<int> offset = std::nullopt, std::string book = {}, bool remember = true,
             std::string renderer = {}, std::string slot = {}, int merge_limit = 0);
  bool SeekTo(const std::string& id, int offset);
  bool SwitchChapter(const std::string& after_id, SpeechChapter chapter);
  void Enqueue(const std::string& after_id, std::optional<SpeechChapter> chapter);
  bool EnqueueLocal(const std::string& after_id, std::optional<SpeechChapter> chapter);
  void Control(SpeechCommand command);
  void Configure(std::optional<double> rate, std::optional<double> pitch,
                 std::optional<std::string> voice, std::optional<int> minutes);
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) noexcept;

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace nextreader
