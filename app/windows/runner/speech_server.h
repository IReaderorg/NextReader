#pragma once

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Storage.Streams.h>

#include <stdexcept>
#include <utility>

#include "speech_engine.h"

namespace nextreader {

// Invoked on the Flutter platform thread. Audio writes complete on a worker
// and only post a generation-tagged notification back to the owning window.
class SpeechServer {
 public:
  void Bind(SpeechRenderer callback) { bridge_ = std::move(callback); }

  void Validate(const std::string& token) const {
    if (!token.empty() && (!bridge_ || token.size() != 32 ||
        token.find_first_not_of("0123456789abcdef") != std::string::npos)) {
      throw std::invalid_argument("Invalid speech server session.");
    }
  }

  void Start(std::string token) {
    Close();
    token_ = std::move(token);
  }

  bool Active() const { return !token_.empty(); }
  bool Pending() const { return !request_.empty() || write_ != nullptr; }

  void Render(const std::string& chapter, int start, int length, std::string request,
              std::function<void(bool)> ready) {
    request_ = std::move(request);
    ticket_ = std::make_shared<int>(0);
    std::weak_ptr<int> ticket = ticket_;
    bridge_({"synthesize", token_, request_, chapter, start, length},
            [this, ticket, ready](std::vector<uint8_t> bytes) {
      if (ticket.expired()) return;
      ticket_.reset();
      request_.clear();
      if (bytes.size() < 44 || bytes.size() > 6 * 1024 * 1024) {
        ready(false);
        return;
      }
      try {
        using namespace winrt::Windows::Storage::Streams;
        stream_ = InMemoryRandomAccessStream{};
        DataWriter writer;
        writer.WriteBytes(bytes);
        expected_ = static_cast<uint32_t>(bytes.size());
        write_ = stream_.WriteAsync(writer.DetachBuffer());
        write_.Completed([ready](const auto&, auto status) {
          ready(status == winrt::Windows::Foundation::AsyncStatus::Completed);
        });
      } catch (const winrt::hresult_error&) {
        ready(false);
      }
    });
  }

  winrt::Windows::Storage::Streams::IRandomAccessStream Take() {
    if (!write_ || write_.GetResults() != expected_) return nullptr;
    write_ = nullptr;
    stream_.Seek(0);
    return std::exchange(stream_, nullptr);
  }

  void Cancel() noexcept {
    ticket_.reset();
    if (!request_.empty()) Notify("cancelSynthesis");
    request_.clear();
    try {
      if (write_) write_.Cancel();
    } catch (const winrt::hresult_error&) {}
    write_ = nullptr;
    stream_ = nullptr;
  }

  void Close() noexcept {
    Cancel();
    if (Active()) Notify("releaseSynthesis");
    token_.clear();
  }

 private:
  void Notify(const char* method) noexcept {
    if (!bridge_) return;
    try { bridge_({method, token_, request_, {}}, {}); } catch (...) {}
  }

  SpeechRenderer bridge_;
  std::string token_;
  std::string request_;
  std::shared_ptr<int> ticket_;
  winrt::Windows::Storage::Streams::InMemoryRandomAccessStream stream_{nullptr};
  winrt::Windows::Foundation::IAsyncOperationWithProgress<uint32_t, uint32_t> write_{nullptr};
  uint32_t expected_ = 0;
};

}  // namespace nextreader
