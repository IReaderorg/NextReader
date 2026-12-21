#pragma once

#include <algorithm>
#include <string>
#include <string_view>
#include <utility>

namespace nextreader {

// Windows speech synthesis accepts UTF-16. Synthesize at most one short
// utterance ahead so that changing voice, seeking or stopping stays responsive.
class SpeechSession {
 public:
  explicit SpeechSession(std::wstring text, size_t position = 0) : text_(std::move(text)) {
    if (position < text_.size()) offset_ = position;
    if (offset_ && text_[offset_] >= 0xdc00 && text_[offset_] <= 0xdfff) --offset_;
    FindStart();
    if (position && Finished()) {
      offset_ = 0;
      FindStart();
    }
  }

  int Offset() const { return static_cast<int>(offset_); }

  bool Finished() const { return offset_ == text_.size(); }
  bool HasPrevious() const { return previous_ != std::wstring::npos; }
  bool HasNext() const { return next_ != std::wstring::npos; }
  double Progress() const {
    return Finished() ? 1.0 : static_cast<double>(offset_) / text_.size();
  }

  void SetMergeLimit(int limit) {
    merge_limit_ = static_cast<size_t>(std::clamp(limit, 0, 300));
  }

  int MergedEnd() const {
    if (!merge_limit_ || !HasNext() || next_ >= offset_ + merge_limit_) return 0;
    const auto end = offset_ + Current().size();
    return end > next_ ? static_cast<int>(end) : 0;
  }

  std::wstring_view Current() const {
    const auto limit = std::min(text_.size(), offset_ + 320);
    auto end = limit;
    for (auto i = offset_; i < limit; ++i) {
      if (kEnds.find(text_[i]) != std::wstring_view::npos) {
        // Preserve the original characters and clip only at complete paragraphs.
        const auto bound = std::min(text_.size(), offset_ + merge_limit_);
        auto last = i;
        while (i < bound) {
          while (i < bound && Space(text_[i])) ++i;
          if (i == bound) break;
          while (i < bound && kEnds.find(text_[i]) == std::wstring_view::npos) ++i;
          if (i < text_.size() && kEnds.find(text_[i]) == std::wstring_view::npos) break;
          last = i;
        }
        return std::wstring_view(text_).substr(offset_, last - offset_);
      }
      if (Space(text_[i])) end = i;
    }
    if (limit == text_.size()) end = limit;
    if (end < text_.size() && end > offset_ && text_[end - 1] >= 0xd800 && text_[end - 1] <= 0xdbff) {
      --end;
    }
    return std::wstring_view(text_).substr(offset_, end - offset_);
  }

  void Advance() {
    offset_ += Current().size();
    while (!Finished() && Space(text_[offset_])) ++offset_;
    if (offset_ >= next_) FindStart();
  }

  bool SeekTo(int target) {
    if (target < 0 || static_cast<size_t>(target) >= text_.size()) return false;
    const auto point = text_[static_cast<size_t>(target)];
    if (Space(point) || (point >= 0xdc00 && point <= 0xdfff)) return false;
    offset_ = static_cast<size_t>(target);
    FindStart();
    return true;
  }

  bool Seek(bool forward) {
    const auto target = forward ? next_ : previous_;
    if (target == std::wstring::npos) return false;
    offset_ = target;
    FindStart();
    return true;
  }

 private:
  static constexpr std::wstring_view kEnds = L"\r\n\u2028\u2029";
  static constexpr std::wstring_view kWhitespace = L" \t\n\r\v\f\u2028\u2029";
  static bool Space(wchar_t ch) { return kWhitespace.find(ch) != std::wstring_view::npos; }

  void FindStart() {
    offset_ = std::min(text_.size(), text_.find_first_not_of(kWhitespace, offset_));
    const auto line = offset_ == 0 ? 0 : text_.find_last_of(kEnds, offset_ - 1) + 1;
    const auto before = line == 0 ? std::wstring::npos
                                  : text_.find_last_not_of(kWhitespace, line - 1);
    previous_ = before == std::wstring::npos
                    ? std::wstring::npos
                    : text_.find_last_of(kEnds, before) + 1;
    const auto newline = text_.find_first_of(kEnds, offset_);
    next_ = text_.find_first_not_of(kWhitespace, newline);
  }

  std::wstring text_;
  size_t merge_limit_ = 0;
  size_t offset_ = 0;
  size_t next_ = std::wstring::npos;
  size_t previous_ = std::wstring::npos;
};

}  // namespace nextreader
