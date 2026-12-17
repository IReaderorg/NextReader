#pragma once

#include <algorithm>
#include <cwctype>
#include <string>
#include <string_view>
#include <utility>

namespace nextreader {

// Windows speech synthesis accepts UTF-16. Synthesize at most one short
// utterance ahead so that changing voice, seeking or stopping stays responsive.
class SpeechSession {
 public:
  explicit SpeechSession(std::wstring text) : text_(std::move(text)) {
    FindStart();
  }

  bool Finished() const { return offset_ == text_.size(); }
  bool HasPrevious() const { return previous_ != std::wstring::npos; }
  bool HasNext() const { return next_ != std::wstring::npos; }
  double Progress() const {
    return Finished() ? 1.0 : static_cast<double>(offset_) / text_.size();
  }

  std::wstring_view Current() const {
    const auto limit = std::min(text_.size(), offset_ + 320);
    auto end = limit;
    for (auto i = offset_; i < limit; ++i) {
      if (text_[i] == L'\r' || text_[i] == L'\n') {
        return std::wstring_view(text_).substr(offset_, i - offset_);
      }
      if (std::iswspace(text_[i])) end = i;
    }
    if (limit == text_.size()) end = limit;
    if (end > offset_ && text_[end - 1] >= 0xd800 && text_[end - 1] <= 0xdbff) {
      --end;
    }
    return std::wstring_view(text_).substr(offset_, end - offset_);
  }

  void Advance() {
    offset_ += Current().size();
    while (!Finished() && std::iswspace(text_[offset_])) ++offset_;
    if (offset_ >= next_) FindStart();
  }

  bool Seek(bool forward) {
    const auto target = forward ? next_ : previous_;
    if (target == std::wstring::npos) return false;
    offset_ = target;
    FindStart();
    return true;
  }

 private:
  void FindStart() {
    offset_ = std::min(text_.size(), text_.find_first_not_of(L" \t\n\r\v\f", offset_));
    const auto before = text_.find_last_not_of(L" \t\n\r\v\f", offset_ == 0 ? 0 : offset_ - 1);
    previous_ = before == std::wstring::npos || offset_ == 0
                    ? std::wstring::npos
                    : text_.find_last_of(L"\r\n", before) + 1;
    const auto newline = text_.find_first_of(L"\n\r", offset_);
    next_ = text_.find_first_not_of(L" \t\n\r\v\f", newline);
  }

  std::wstring text_;
  size_t offset_ = 0;
  size_t next_ = std::wstring::npos;
  size_t previous_ = std::wstring::npos;
};

}  // namespace nextreader
