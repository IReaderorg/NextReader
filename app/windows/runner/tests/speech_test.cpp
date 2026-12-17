#include <cassert>
#include <iostream>

#include "speech_session.h"

int main() {
  using nextreader::SpeechSession;
  SpeechSession chapter(L"  First line.\n\nSecond section.\r\n第三章");
  assert(chapter.Current() == L"First line.");
  assert(!chapter.HasPrevious());
  assert(chapter.HasNext());
  chapter.Advance();
  assert(chapter.Current() == L"Second section.");
  assert(chapter.Progress() > 0 && chapter.Progress() < 1);
  assert(chapter.Seek(true));
  assert(chapter.Current() == L"第三章");
  assert(!chapter.Seek(true));
  assert(chapter.Seek(false));
  assert(chapter.Current() == L"Second section.");
  chapter.Advance();
  chapter.Advance();
  assert(chapter.Finished());
  assert(chapter.Progress() == 1);

  auto text = std::wstring(319, L'x') + L"🌲" + std::wstring(800, L'y');
  SpeechSession long_line(text);
  std::wstring reconstructed;
  while (!long_line.Finished()) {
    auto part = long_line.Current();
    assert(!part.empty() && part.size() <= 320);
    assert(part.back() < 0xD800 || part.back() > 0xDBFF);
    reconstructed += part;
    long_line.Advance();
  }
  assert(reconstructed == text);
  SpeechSession picked(L"First\r\n🌲 second\nLast.  ");
  assert(picked.SeekTo(7));
  assert(picked.Current() == L"🌲 second");
  for (const auto bad : {-1, 8, 23, 100}) {
    assert(!picked.SeekTo(bad));
    assert(picked.Offset() == 7);
  }
  assert(picked.SeekTo(0) && !picked.HasPrevious());
  assert(picked.SeekTo(17) && picked.HasPrevious() && !picked.HasNext());
  assert(SpeechSession(L"\r\n \t").Finished());
  SpeechSession paragraphs(L"One.\u2028\u2029 Two.\nThird");
  assert(paragraphs.Current() == L"One.");
  assert(paragraphs.Seek(true) && paragraphs.Current() == L"Two.");
  assert(paragraphs.Seek(false) && paragraphs.Current() == L"One.");
  std::cout << "Windows speech queue tests passed\n";
}
