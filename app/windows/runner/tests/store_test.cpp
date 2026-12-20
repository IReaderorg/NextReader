#include "../speech_store.h"

#include <cassert>
#include <fstream>
#include <iostream>

namespace fs = std::filesystem;
using nextreader::SpeechSettings;
using nextreader::SpeechStore;

int main() {
  _set_abort_behavior(0, _WRITE_ABORT_MSG | _CALL_REPORTFAULT);
  SetErrorMode(SEM_NOGPFAULTERRORBOX);
  const fs::path file = L"private-test/settings.v1";
  const auto key = nextreader::ChapterKey("A secret title", "Private text");
  assert(key.size() == 64);
  assert(key != nextreader::ChapterKey("A secret title", "Private edit"));
  const SpeechSettings expected{1.25, .9, "voice-en", key, 145};
  {
    SpeechStore store(file);
    for (int i = 0; i < 100; ++i) {
      auto change = expected;
      change.offset = i;
      store.Save(change);
    }
    store.Save(expected);
  }
  {
    SpeechStore restored(file);
    assert(restored.Current() == expected);
    std::ifstream bytes(file, std::ios::binary);
    std::string data(std::istreambuf_iterator<char>(bytes), {});
    assert(data.find("A secret title") == std::string::npos);
    assert(data.find("Private text") == std::string::npos);
    bytes.close();
    assert(restored.ClearPosition());
  }
  {
    SpeechStore cleared(file);
    const auto settings = cleared.Current();
    assert(settings.chapter.empty() && settings.offset == 0);
    assert(settings.rate == expected.rate && settings.pitch == expected.pitch);
    assert(settings.voice == expected.voice);
  }
  {
    auto settings = expected;
    const auto book = nextreader::ChapterKey("book", "old");
    const auto slot = nextreader::ChapterKey("slot", "first");
    const auto other = nextreader::ChapterKey("slot", "second");
    const auto current = nextreader::ChapterKey("A secret title", "Private text", slot);
    const auto duplicate = nextreader::ChapterKey("A secret title", "Private text", other);
    assert(current != duplicate && current != key);
    assert(!settings.Previous(book, key));  // Never claim a global row.
    settings.Mark(book, key, 18);
    assert(settings.Previous(book, key) == 18);
    assert(!settings.Previous(book, current));
    assert(!settings.Resume(book, current, true));
    settings.Mark(book, current, 9, true);
    assert(settings.Resume(book, current, true) == 9);
    assert(!settings.Resume(book, duplicate, true));
    settings.Mark(book, current, 0, true);
    assert(!settings.Resume(book, current, true));
    assert(settings.Previous(book, key) == 18);
    for (int i = 0; i != 63; ++i) {
      settings.Mark(nextreader::ChapterKey("book", std::to_string(i)), key, 3);
    }
    settings.chapter = key;
    settings.offset = 15;
    settings.Mark(book, current, 8, true);
    assert(settings.Previous(book, key) == 18);
    assert(settings.positions.size() == 64);
    assert(settings.chapter == key && settings.offset == 15);
    assert(!settings.Resume(book, key, true));
    SpeechStore store(file);
    store.Save(settings);
  }
  {
    SpeechStore store(file);
    const auto& saved = store.Current();
    const auto book = nextreader::ChapterKey("book", "old");
    const auto slot = nextreader::ChapterKey("slot", "first");
    const auto current = nextreader::ChapterKey("A secret title", "Private text", slot);
    assert(saved.Previous(book, key) == 18);
    assert(saved.Resume(book, current, true) == 8);
    assert(store.ClearPosition());
  }
  {
    // The parent is an ordinary file, so the atomic write must fail.
    SpeechStore blocked(file / "blocked");
    blocked.Save(expected);
    assert(!blocked.ClearPosition());
    assert(blocked.Current() == expected);
  }
  {
    SpeechStore store(file);
    auto settings = store.Current();
    const auto book = [](int i) { return nextreader::ChapterKey("book", std::to_string(i)); };
    for (int i = 0; i != 66; ++i) settings.Mark(book(i), key, i + 1);
    assert(!settings.Resume(book(1), key));
    assert(settings.Resume(book(2), key) == 3);
    assert(!settings.Resume(book(2), nextreader::ChapterKey("changed", "text")));
    settings.Mark(book(2), key, 0);
    assert(!settings.Resume(book(2), key));
    store.Save(settings);
  }
  {
    SpeechStore store(file);
    const auto book = nextreader::ChapterKey("book", "65");
    assert(store.Current().Resume(book, key) == 66);
    assert(store.Current().HasPosition());
    assert(store.ClearPosition());
  }
  assert(!SpeechStore(file).Current().HasPosition());
  {
    std::ofstream(file, std::ios::binary) << "1 1250 900 145\n" << key << "\nvoice-en\n";
  }
  assert(SpeechStore(file).Current() == expected);
  for (auto bytes : {"", "invalid", "1 2500 900 1\n\nunstable", "1 1000 500 2000001\n\nv"}) {
    std::ofstream(file, std::ios::binary) << bytes;
    assert(SpeechStore(file).Current() == SpeechSettings{});
  }
  std::ofstream(file, std::ios::binary) << std::string(6000, 'a');
  assert(SpeechStore(file).Current() == SpeechSettings{});
  std::cout << "Windows voice settings, privacy, restart and input limits passed\n";
}
