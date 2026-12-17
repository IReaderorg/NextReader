#pragma once

#include <windows.h>

#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>

namespace nextreader {

enum class SpeechCommand { resume, pause, previous, next, stop };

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
  bool can_previous = false;
  bool can_next = false;
};

// All commands and state changes run on the window thread. WinRT does synthesis
// asynchronously and posts back a generation number, never an owning pointer.
class SpeechEngine {
 public:
  using Observer = std::function<void(const SpeechState&)>;
  SpeechEngine(HWND window, Observer observer, bool muted = false);
  ~SpeechEngine();

  void Listen();
  void Start(std::string id, std::string title, const std::string& text);
  void Control(SpeechCommand command);
  void Configure(std::optional<double> rate, std::optional<double> pitch,
                 std::optional<std::string> voice, std::optional<int> minutes);
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) noexcept;

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace nextreader
