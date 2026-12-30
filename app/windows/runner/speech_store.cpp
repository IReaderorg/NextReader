#include "speech_store.h"

#include <bcrypt.h>
#include <shlobj.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <fstream>
#include <sstream>
#include <stdexcept>
#include <system_error>
#include <utility>

namespace omnira {
namespace {
namespace fs = std::filesystem;
constexpr size_t kMaxFile = 10240;
constexpr size_t kBooks = 64;

bool Digest(const std::string& value) {
  return value.size() == 64 && value.find_first_not_of("0123456789abcdef") == std::string::npos;
}

std::string ScopedBook(const std::string& book) {
  return ChapterKey("omnira:speech:v3", book);
}

bool Valid(const SpeechSettings& settings) {
  if (settings.positions.size() > kBooks) return false;
  for (const auto& position : settings.positions) {
    if (!Digest(position.book) || !Digest(position.chapter) ||
        position.offset <= 0 || position.offset >= 2000000) return false;
  }
  const auto& key = settings.chapter;
  const auto& voice = settings.voice;
  return settings.rate >= .5 && settings.rate <= 2. &&
         settings.pitch >= .5 && settings.pitch <= 2. &&
         voice.size() <= 512 && voice.find_first_of("\r\n\0", 0, 3) == std::string::npos &&
         (voice.empty() || MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, voice.data(),
                                               static_cast<int>(voice.size()), nullptr, 0) > 0) &&
         settings.offset >= 0 && settings.offset < 2000000 &&
         ((key.empty() && !settings.offset) ||
          Digest(key));
}

std::optional<SpeechSettings> Read(const fs::path& file) {
  if (file.empty()) return {};
  std::ifstream input(file, std::ios::binary);
  if (!input) {
    // A first run has no file. An unreadable file may contain a saved position.
    std::error_code error;
    const auto status = fs::symlink_status(file, error);
    if (status.type() == fs::file_type::not_found &&
        (!error || error == std::errc::no_such_file_or_directory)) return SpeechSettings{};
    return {};
  }
  std::array<char, kMaxFile + 1> buffer{};
  input.read(buffer.data(), buffer.size());
  if (input.bad() || !input.eof() || input.gcount() <= 0 ||
      input.gcount() > static_cast<int>(kMaxFile)) return {};
  std::istringstream data(std::string(buffer.data(), static_cast<size_t>(input.gcount())));
  SpeechSettings settings;
  int version, speed, pitch;
  if (!(data >> version >> speed >> pitch >> settings.offset) || (version != 1 && version != 2) ||
      data.get() != '\n' || !std::getline(data, settings.chapter) ||
      !std::getline(data, settings.voice)) return {};
  if (version == 1 && data.peek() != EOF) return {};
  std::string line;
  while (std::getline(data, line)) {
    BookPosition position{};
    std::istringstream row(line);
    if (settings.positions.size() >= kBooks ||
        !(row >> position.book >> position.chapter >> position.offset) || row.peek() != EOF) return {};
    settings.positions.push_back(std::move(position));
  }
  settings.rate = speed / 1000.;
  settings.pitch = pitch / 1000.;
  if (!Valid(settings)) return {};
  return settings;
}

bool Write(const fs::path& file, const SpeechSettings& settings) {
  std::error_code error;
  if (file.has_parent_path()) fs::create_directories(file.parent_path(), error);
  if (error) return false;
  auto bytes = "2 " + std::to_string(std::lround(settings.rate * 1000)) + " " +
      std::to_string(std::lround(settings.pitch * 1000)) + " " +
      std::to_string(settings.offset) + "\n" + settings.chapter + "\n" + settings.voice + "\n";
  for (const auto& position : settings.positions) {
    bytes += position.book + " " + position.chapter + " " + std::to_string(position.offset) + "\n";
  }
  auto staging = file;
  staging += L"." + std::to_wstring(GetCurrentProcessId()) + L".tmp";
  const HANDLE handle = CreateFileW(staging.c_str(), GENERIC_WRITE, 0, nullptr,
                                    CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;
  DWORD written = 0;
  const bool saved = WriteFile(handle, bytes.data(), static_cast<DWORD>(bytes.size()),
                               &written, nullptr) && written == bytes.size() && FlushFileBuffers(handle);
  CloseHandle(handle);
  if (saved && MoveFileExW(staging.c_str(), file.c_str(),
                           MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return true;
  DeleteFileW(staging.c_str());
  return false;
}
}  // namespace

std::string ChapterKey(const std::string& title, const std::string& text, const std::string& slot) {
  std::string input = std::to_string(slot.size() + title.size()) + ":" + slot + title + text;
  std::array<BYTE, 32> digest{};
  if (!BCRYPT_SUCCESS(BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
          reinterpret_cast<PUCHAR>(input.data()), static_cast<ULONG>(input.size()),
          digest.data(), static_cast<ULONG>(digest.size())))) return {};
  constexpr char hex[] = "0123456789abcdef";
  std::string result;
  for (const auto byte : digest) {
    result.push_back(hex[byte >> 4]);
    result.push_back(hex[byte & 15]);
  }
  return result;
}

bool SpeechSettings::HasPrevious(const std::string& book) const {
  return Digest(book) && std::any_of(positions.begin(), positions.end(),
      [&](const BookPosition& position) { return position.book == book; });
}

int SpeechSettings::Previous(const std::string& book, const std::string& key) const {
  if (!Digest(book) || !Digest(key)) return 0;
  for (const auto& position : positions) {
    if (book == position.book) return key == position.chapter ? position.offset : 0;
  }
  return 0;
}

int SpeechSettings::Resume(const std::string& book, const std::string& key, bool scoped) const {
  if (key.empty()) return 0;
  if (scoped) {
    return Digest(book) ? Previous(ScopedBook(book), key) : 0;
  }
  if (HasPrevious(book)) return Previous(book, key);
  return key == chapter ? offset : 0;  // Legacy single-position file.
}

void SpeechSettings::Mark(const std::string& book, const std::string& key, int at, bool scoped) {
  if ((!book.empty() && !Digest(book)) || !Digest(key) || at < 0 || at >= 2000000) return;
  const auto scope = scoped ? ScopedBook(book) : book;
  if (scoped) {
    if (book.empty() || scope.empty()) return;
  } else {
    chapter.clear();
    offset = 0;
  }
  if (book.empty()) {
    if (at) chapter = key;
    offset = at;
    return;
  }
  std::erase_if(positions, [&](const BookPosition& value) { return value.book == scope; });
  if (!at) return;
  if (positions.size() == kBooks) {
    // Don't evict this book's earlier position while recording a new one.
    auto first = positions.begin();
    if (scoped && first->book == book) ++first;
    positions.erase(first);
  }
  positions.push_back({scope, key, at});
}

fs::path SpeechStore::LocalFile() {
  PWSTR local = nullptr;
  const auto result = SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local);
  fs::path folder;
  if (SUCCEEDED(result)) folder = local;
  CoTaskMemFree(local);
  if (folder.empty()) return {};
#ifdef _DEBUG
  return folder / L"dev.omnira" / L"Omnira Debug" / L"narration.v1";
#else
  return folder / L"dev.omnira" / L"Omnira" / L"narration.v1";
#endif
}

SpeechStore::SpeechStore(fs::path file) : file_(std::move(file)) {
  if (auto saved = Read(file_)) {
    current_ = std::move(*saved);
    loaded_ = true;
  }
}

bool SpeechStore::HasBookPosition(const std::string& book) const {
  if (!Digest(book)) throw std::invalid_argument("Invalid book scope.");
  // The legacy single chapter has no book identifier. Only a known, empty
  // position for this book can permit a foreground start.
  if (!loaded_ || !current_.chapter.empty() || current_.HasPrevious(book)) return true;
  const auto scope = ScopedBook(book);
  if (scope.empty() || current_.HasPrevious(scope)) return true;
  std::lock_guard lock(mutex_);
  return closing_ || !success_;
}

SpeechStore::~SpeechStore() {
  if (!writer_.joinable()) return;
  {
    std::lock_guard lock(mutex_);
    closing_ = true;
  }
  changed_.notify_one();
  writer_.join();
}

void SpeechStore::Save(SpeechSettings settings) {
  if (!Valid(settings) || current_ == settings) return;
  current_ = std::move(settings);
  if (file_.empty()) return;
  std::lock_guard lock(mutex_);
  if (!writer_.joinable()) writer_ = std::thread(&SpeechStore::WriteLoop, this);
  pending_ = current_;
  changed_.notify_one();
}

bool SpeechStore::ClearPosition() {
  const auto before = current_;
  auto next = current_;
  next.chapter.clear();
  next.positions.clear();
  next.offset = 0;
  Save(std::move(next));
  std::unique_lock lock(mutex_);
  changed_.wait(lock, [&] { return !pending_ && !busy_; });
  if (!success_) current_ = before;
  return success_;
}

void SpeechStore::WriteLoop() {
  std::unique_lock lock(mutex_);
  for (;;) {
    changed_.wait(lock, [&] { return closing_ || pending_; });
    if (!pending_) return;
    auto next = std::move(*pending_);
    pending_.reset();
    busy_ = true;
    lock.unlock();
    bool ok = false;
    try {
      ok = Write(file_, next);
    } catch (const std::exception&) {
      // Keep the previous atomic file intact when storage is unavailable.
    }
    lock.lock();
    success_ = ok;
    busy_ = false;
    changed_.notify_all();
  }
}

}  // namespace omnira
