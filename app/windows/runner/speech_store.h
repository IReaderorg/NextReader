#pragma once

#include <windows.h>

#include <condition_variable>
#include <filesystem>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

namespace nextreader {

std::string ChapterKey(const std::string& title, const std::string& text,
                       const std::string& slot = {});

struct BookPosition {
  std::string book;
  std::string chapter;
  int offset;
  bool operator==(const BookPosition&) const = default;
};

struct SpeechSettings {
  double rate = 1;
  double pitch = 1;
  std::string voice;
  std::string chapter;
  int offset = 0;
  std::vector<BookPosition> positions{};

  bool HasPosition() const { return !chapter.empty() || !positions.empty(); }
  bool HasPrevious(const std::string& book) const;
  int Previous(const std::string& book, const std::string& key) const;
  int Resume(const std::string& book, const std::string& key, bool scoped = false) const;
  void Mark(const std::string& book, const std::string& key, int at, bool scoped = false);

  bool operator==(const SpeechSettings&) const = default;
};

// The UI owns current_. A single bounded writer coalesces progress events.
// Disk work does not delay playback. Explicit erasure waits for confirmation.
class SpeechStore {
 public:
  static std::filesystem::path LocalFile();
  explicit SpeechStore(std::filesystem::path file);
  ~SpeechStore();

  const SpeechSettings& Current() const { return current_; }
  bool HasBookPosition(const std::string& book) const;
  void Save(SpeechSettings settings);
  bool ClearPosition();

 private:
  void WriteLoop();

  const std::filesystem::path file_;
  SpeechSettings current_;
  bool loaded_ = false;
  mutable std::mutex mutex_;
  std::condition_variable changed_;
  std::optional<SpeechSettings> pending_;
  bool busy_ = false;
  bool closing_ = false;
  bool success_ = true;
  std::thread writer_;
};

}  // namespace nextreader
