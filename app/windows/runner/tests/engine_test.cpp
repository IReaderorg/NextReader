#include "../speech_engine.h"

#include <roapi.h>
#include <cassert>
#include <iostream>

namespace {
nextreader::SpeechEngine* speech = nullptr;
LRESULT CALLBACK Process(HWND window, UINT message, WPARAM w, LPARAM l) {
  if (speech && speech->HandleMessage(message, w, l)) return 0;
  return DefWindowProc(window, message, w, l);
}
}  // namespace

int main() {
  _set_abort_behavior(0, _WRITE_ABORT_MSG | _CALL_REPORTFAULT);
  SetErrorMode(SEM_NOGPFAULTERRORBOX);
  assert(SUCCEEDED(RoInitialize(RO_INIT_SINGLETHREADED)));
  WNDCLASS klass{};
  klass.lpfnWndProc = Process;
  klass.hInstance = GetModuleHandle(nullptr);
  klass.lpszClassName = L"NextReaderSpeechTest";
  assert(RegisterClass(&klass));
  HWND window = CreateWindow(klass.lpszClassName, L"", 0, 0, 0, 0, 0,
                             HWND_MESSAGE, nullptr, klass.hInstance, nullptr);
  assert(window);
  {
    // Delay a real renderer failure until a new engine owns this window.
    const std::string renderer(32, 'a');
    MSG delayed{};
    {
      nextreader::SpeechEngine previous(window, [](const auto&) {}, true);
      previous.SetRenderer([](const auto&, nextreader::RenderedAudio reply) {
        if (reply) reply({});
      });
      previous.Start("old", "Old", "First", std::nullopt, {}, false, renderer);
      constexpr UINT notice = WM_APP + 0x4e1;
      assert(PeekMessage(&delayed, window, notice, notice, PM_REMOVE));
    }
    nextreader::SpeechState state;
    nextreader::SpeechEngine current(window, [&](const auto& update) { state = update; }, true);
    speech = &current;
    current.SetRenderer([](const auto&, nextreader::RenderedAudio) {});
    current.Start("new", "New", "Second", std::nullopt, {}, false, renderer);
    DispatchMessage(&delayed);
    assert(state.phase == "preparing" && state.chapter_id == "new");

    // A previous watchdog tick can arrive after rearming, pause or stop.
    constexpr UINT_PTR watchdog = 0x4e5102;
    assert(current.HandleMessage(WM_TIMER, watchdog, 0));
    assert(state.phase == "preparing" && state.chapter_id == "new");
    current.Control(nextreader::SpeechCommand::pause);
    assert(current.HandleMessage(WM_TIMER, watchdog, 0));
    assert(state.phase == "paused" && state.chapter_id == "new");
    current.Control(nextreader::SpeechCommand::stop);
    assert(current.HandleMessage(WM_TIMER, watchdog, 0));
    assert(state.phase == "idle" && state.error.empty());
    speech = nullptr;
  }
  {
    nextreader::SpeechState state;
    bool heard = false;
    bool advanced = false;
    bool continued = false;
    nextreader::SpeechEngine engine(window,
      [&](const nextreader::SpeechState& next) {
        state = next;
        heard |= next.phase == "speaking";
        advanced |= next.can_previous;
        continued |= next.chapter_id == "following" && next.minutes == 5;
      }, true);  // Muted. Do not route system media keys in a smoke test.
    speech = &engine;
    engine.Listen();
    if (state.voices.empty()) {
      std::cerr << "No speech voices available: " << state.error << '\n';
      return 2;
    }
    engine.Configure(1.2, .9, state.voices.begin()->first, 5);
    assert(state.pitch == .9 && state.rate == 1.2 && state.minutes == 5);
    engine.Start("chapter", "NextReader", "Welcome.\nSecond paragraph.");
    engine.Control(nextreader::SpeechCommand::pause);
    assert(state.phase == "paused");
    assert(!engine.SeekTo("stale", 9));
    assert(!engine.SeekTo("chapter", -1));
    assert(engine.SeekTo("chapter", 9));
    assert(state.phase == "paused" && state.offset == 9);
    assert(engine.SeekTo("chapter", 0));
    engine.Control(nextreader::SpeechCommand::next);
    assert(state.can_previous && !state.can_next);
    assert(state.offset == 9 && state.remaining_ms > 0 && state.remaining_ms <= 300000);
    engine.Control(nextreader::SpeechCommand::previous);
    assert(!state.can_previous && state.can_next && state.offset == 0);
    const auto remaining = state.remaining_ms;
    assert(!engine.SwitchChapter("stale", {"wrong", "Stale", "Must not interrupt."}));
    assert(state.chapter_id == "chapter" && state.phase == "paused");
    assert(engine.SwitchChapter("chapter", {"before", "Previous", "Earlier."}));
    assert(state.chapter_id == "before" && state.phase == "paused" && state.offset == 0);
    assert(state.remaining_ms > 0 && state.remaining_ms <= remaining);
    assert(engine.SwitchChapter("before", {"chapter", "NextReader", "Welcome.\nSecond paragraph."}));
    advanced = false;  // Verify playback itself advances to the second paragraph.
    engine.Enqueue("chapter", nextreader::SpeechChapter{"following", "Then", "Done."});
    engine.Enqueue("stale", std::nullopt);
    engine.Control(nextreader::SpeechCommand::resume);
    const auto deadline = GetTickCount64() + 25000;
    MSG event;
    while (state.phase != "idle" && state.phase != "failed" && GetTickCount64() < deadline) {
      if (PeekMessage(&event, nullptr, 0, 0, PM_REMOVE)) {
        DispatchMessage(&event);
      } else {
        MsgWaitForMultipleObjects(0, nullptr, FALSE, 50, QS_ALLINPUT);
      }
    }
    if (!state.error.empty()) std::cerr << state.error << '\n';
    assert(heard && advanced && continued && state.phase == "idle");
    engine.Start("old", "Slow", "An interrupted chapter.", 3);
    assert(state.offset == 3);
    engine.Configure(.5, 2., state.voices.rbegin()->first, 0);
    engine.Start("new", "Next", "A replacement chapter.");
    engine.Control(nextreader::SpeechCommand::stop);
    assert(state.phase == "idle" && state.chapter_id.empty() && state.remaining_ms == 0);
    speech = nullptr;
  }
  {
    nextreader::SpeechState state;
    nextreader::SpeechEngine engine(window, [&](const auto& update) { state = update; }, true);
    speech = &engine;
    std::vector<nextreader::RenderedAudio> pending;
    int cancelled = 0, released = 0;
    const std::string key(32, 'a');
    engine.SetRenderer([&](const nextreader::SpeechRequest& request, nextreader::RenderedAudio reply) {
      assert(request.renderer == key);
      if (request.method == "synthesize") {
        assert(request.id == "narration" && request.length == 5);
        assert(request.start == 0 || request.start == 6);
        pending.emplace_back(std::move(reply));
      } else if (request.method == "cancelSynthesis") {
        ++cancelled;
      } else if (request.method == "releaseSynthesis") {
        ++released;
      } else { assert(false); }
    });
    engine.Start("narration", "Read", "First\nLater", std::nullopt, {}, false, key);
    assert(state.phase == "preparing" && pending.size() == 1);
    engine.Control(nextreader::SpeechCommand::pause);
    assert(state.phase == "paused" && cancelled == 1);
    pending[0]({});
    assert(state.phase == "paused");
    engine.Control(nextreader::SpeechCommand::resume);
    assert(pending.size() == 2);
    engine.Control(nextreader::SpeechCommand::next);
    assert(pending.size() == 3 && state.offset == 6 && cancelled == 2);
    pending[1]({});
    assert(state.phase == "preparing");
    // A tenth-second of silence, 16-bit PCM at 16 kHz.
    std::vector<uint8_t> bytes = {'R','I','F','F',0xa4,12,0,0,'W','A','V','E',
      'f','m','t',' ',16,0,0,0,1,0,1,0,0x80,0x3e,0,0,0,0x7d,0,0,2,0,16,0,
      'd','a','t','a',0x80,12,0,0};
    bytes.resize(3244);
    pending[2](bytes);
    MSG event;
    const auto deadline = GetTickCount64() + 8000;
    while (state.phase != "idle" && state.phase != "failed" && GetTickCount64() < deadline) {
      if (PeekMessage(&event, nullptr, 0, 0, PM_REMOVE)) DispatchMessage(&event);
      else MsgWaitForMultipleObjects(0, nullptr, FALSE, 50, QS_ALLINPUT);
    }
    if (!state.error.empty()) std::cerr << state.error << '\n';
    assert(state.phase == "idle" && released == 1);
    engine.Start("narration", "Read", "First", std::nullopt, {}, false, key);
    pending.back()({});
    while (state.phase != "failed" && PeekMessage(&event, nullptr, 0, 0, PM_REMOVE)) {
      DispatchMessage(&event);
    }
    assert(state.phase == "failed" && released == 2);
    speech = nullptr;
  }
  nextreader::SpeechState snapshot;
  auto capture = [&](const auto& state) { snapshot = state; };
  const auto file = L"private-test/engine.v1";
  std::string voice;
  {
    nextreader::SpeechEngine engine(window, capture, true, file);
    engine.Listen();
    engine.ClearResume();
    voice = snapshot.voices.rbegin()->first;
    engine.Configure(1.4, 1.1, voice, 30);
    engine.Start("a", "First", "Opening.\nContinue here.");
    engine.Control(nextreader::SpeechCommand::pause);
    engine.Control(nextreader::SpeechCommand::next);
    assert(snapshot.has_position && snapshot.progress > 0);
  }
  {
    nextreader::SpeechEngine engine(window, capture, true, file);
    engine.Listen();
    assert(snapshot.has_position && snapshot.rate == 1.4 && snapshot.pitch == 1.1);
    assert(snapshot.voice == voice && snapshot.minutes == 0);
    engine.Start("a-new-isolate", "First", "Opening.\nContinue here.");
    assert(snapshot.can_previous && snapshot.progress > 0);
    engine.ClearResume();
    assert(!snapshot.has_position);
    engine.Control(nextreader::SpeechCommand::stop);
  }
  {
    nextreader::SpeechEngine engine(window, capture, true, file);
    engine.Start("another", "First", "Opening.\nContinue here.");
    assert(!snapshot.has_position && snapshot.progress == 0);
    engine.Control(nextreader::SpeechCommand::pause);
    engine.Control(nextreader::SpeechCommand::next);
    engine.Start("another", "First", "Opening.\nChanged text.");
    assert(snapshot.progress == 0);
    engine.ClearResume();
  }
  const std::string book_a(64, 'a');
  const std::string book_b(64, 'b');
  {
    nextreader::SpeechEngine engine(window, capture, true, file);
    engine.Start("a", "One", "Start then end", 6, book_a);
    engine.Control(nextreader::SpeechCommand::pause);
    engine.Start("b", "One", "Start then end", 11, book_b);
    engine.Control(nextreader::SpeechCommand::pause);
  }
  {
    nextreader::SpeechEngine engine(window, capture, true, file);
    engine.Listen();
    const std::string first(64, 'c');
    nextreader::SpeechChapter old{"previous", "One", "Start then end", book_a, true, first};
    assert(engine.HasPreviousPosition(book_a));
    assert(engine.PreviousPosition(old) == 6);
    old.remember = false;
    assert(!engine.PreviousPosition(old));
    old.remember = true;
    old.text = "Edited";
    assert(!engine.PreviousPosition(old));
    old.text = "Start then end";
    engine.Start("first", old.title, old.text, std::nullopt, book_a, true, {}, first);
    assert(snapshot.offset == 0);  // v2 needs an explicit choice.
    assert(engine.SeekTo("first", 11));
    engine.Control(nextreader::SpeechCommand::pause);
    assert(engine.PreviousPosition(old) == 6);
  }
  {
    nextreader::SpeechEngine engine(window, capture, true, file);
    const std::string first(64, 'c');
    const std::string second(64, 'd');
    engine.Start("fresh", "One", "Start then end", std::nullopt, book_a, true, {}, first);
    assert(snapshot.offset == 11);
    const nextreader::SpeechChapter local{"next-local", "Two", "Bonjour", book_a, true, second};
    assert(!engine.EnqueueLocal("stale", local));
    auto other_book = local;
    other_book.book = book_b;
    assert(!engine.EnqueueLocal("fresh", other_book));
    assert(engine.EnqueueLocal("fresh", local));
    assert(!engine.EnqueueLocal("fresh", local));
    assert(engine.EnqueueLocal("fresh", std::nullopt));
    engine.Control(nextreader::SpeechCommand::pause);
    assert(!engine.EnqueueLocal("fresh", local));
    engine.Start("same", "One", "Start then end", std::nullopt, book_a, true, {}, second);
    assert(snapshot.offset == 0);
    assert(engine.HasPreviousPosition(book_a));
    engine.Start("private", "One", "Start then end", std::nullopt, book_a, false);
    assert(snapshot.offset == 0);
    engine.Control(nextreader::SpeechCommand::pause);
    assert(engine.SeekTo("private", 3));
    engine.Start("again", "One", "Start then end", std::nullopt, book_a);
    assert(snapshot.offset == 6);
    engine.Start("b", "One", "Start then end", std::nullopt, book_b);
    assert(snapshot.offset == 11);
    engine.ClearResume();
    engine.Start("again", "One", "Start then end", std::nullopt, book_a);
    assert(snapshot.offset == 0);
    assert(!snapshot.has_position);
  }
  DestroyWindow(window);
  RoUninitialize();
  std::cout << "Muted WinRT playback, transport and cancellation passed\n";
}
