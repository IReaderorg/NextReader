#include "speech_plugin.h"

#include "speech_store.h"

#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <stdexcept>
#include <utility>

namespace omnira {
namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using StreamError = std::unique_ptr<flutter::StreamHandlerError<Value>>;

template <typename T>
const T* Find(const Map& options, const char* key) {
  const auto it = options.find(Value(key));
  if (it == options.end()) return nullptr;
  const auto* value = std::get_if<T>(&it->second);
  if (!value) throw std::invalid_argument("Invalid speech argument.");
  return value;
}

template <typename T>
std::optional<T> Option(const Map& options, const char* key) {
  if (const auto* value = Find<T>(options, key)) return *value;
  return std::nullopt;
}

const std::string& Required(const Map& options, const char* key) {
  if (const auto* value = Find<std::string>(options, key)) return *value;
  throw std::invalid_argument("Incomplete speech request.");
}
std::string Slot(const Map& args) {
  const auto* slot = Find<std::string>(args, "slot");
  if (slot && slot->empty()) throw std::invalid_argument("Invalid speech slot.");
  return slot ? *slot : "";
}
SpeechChapter Chapter(const Map& args) {
  return {Required(args, "id"), Required(args, "title"), Required(args, "text"),
          Option<std::string>(args, "book").value_or(""), Option<bool>(args, "remember").value_or(true),
          Slot(args)};
}

// Keep preview errors separate from the narration command handler, which
// stops playback on an unexpected platform failure.
void VoicePreview(SpeechEngine& engine, const flutter::MethodCall<Value>& call,
                  std::unique_ptr<flutter::MethodResult<Value>> result) {
  const std::shared_ptr<flutter::MethodResult<Value>> response(std::move(result));
  const auto reply = [response](std::optional<bool> completed) {
    if (completed.has_value()) response->Success(Value(*completed));
    else response->Error("speech_unavailable", "The installed voice could not play a sample.");
  };
  try {
    const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
    if (!args) throw std::invalid_argument("Expected preview arguments.");
    const auto& id = Required(*args, "requestId");
    if (id.empty() || id.size() > 96 ||
        id.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")
            != std::string::npos) {
      throw std::invalid_argument("Invalid voice preview ID.");
    }
    if (call.method_name() == "cancelVoicePreview") {
      engine.CancelVoicePreview(id);
      response->Success();
      return;
    }
    const auto* online = Find<bool>(*args, "online");
    if (!online || *online || Required(*args, "engine") != "windows") {
      throw std::invalid_argument("Select an installed Windows voice.");
    }
    if (!engine.PreviewVoice(id, Required(*args, "voice"), Required(*args, "tag"),
                             Required(*args, "text"), reply)) {
      response->Error("speech_busy", "Finish the current speech session before previewing.");
    }
  } catch (const std::invalid_argument&) {
    response->Error("invalid_argument", "Invalid voice preview request.");
  } catch (...) {
    reply(std::nullopt);
  }
}
}  // namespace

SpeechPlugin::SpeechPlugin(HWND window, flutter::BinaryMessenger* messenger, bool persist, bool muted)
    : commands_(messenger, "dev.omnira.app/speech",
                &flutter::StandardMethodCodec::GetInstance()),
      events_(messenger, "dev.omnira.app/speech/state",
              &flutter::StandardMethodCodec::GetInstance()),
      engine_(window, [this](const SpeechState& state) { Publish(state); },
              muted, persist ? SpeechStore::LocalFile().wstring() : std::wstring{}) {
  engine_.SetRenderer([this](const SpeechRequest& request, RenderedAudio reply) {
    Map args{{Value("renderer"), Value(request.renderer)}, {Value("request"), Value(request.request)}};
    if (!reply) {
      commands_.InvokeMethod(request.method, std::make_unique<Value>(std::move(args)));
      return;
    }
    args.emplace(Value("id"), Value(request.id));
    args.emplace(Value("start"), Value(request.start));
    args.emplace(Value("length"), Value(request.length));
    commands_.InvokeMethod(request.method, std::make_unique<Value>(std::move(args)),
        std::make_unique<flutter::MethodResultFunctions<Value>>(
            [reply](const Value* response) {
              const auto* bytes = response ? std::get_if<std::vector<uint8_t>>(response) : nullptr;
              if (bytes && bytes->size() <= 6 * 1024 * 1024) reply(*bytes);
              else reply({});
            },
            [reply](const std::string&, const std::string&, const Value*) { reply({}); },
            [reply]() { reply({}); }));
  });
  commands_.SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
        if (call.method_name() == "previewVoice" || call.method_name() == "cancelVoicePreview") {
          VoicePreview(engine_, call, std::move(result));
          return;
        }
        try {
          if (call.method_name() == "voiceCatalog") {
            flutter::EncodableList voices;
            for (const auto& voice : SpeechEngine::Voices()) {
              voices.emplace_back(Map{{Value("id"), Value(voice.id)},
                                      {Value("name"), Value(voice.name)},
                                      {Value("tag"), Value(voice.tag)},
                                      {Value("language"), Value(voice.language)},
                                      {Value("online"), Value(false)},
                                      {Value("installed"), Value(true)}});
            }
            result->Success(Value(Map{
                {Value("engines"), Value(Map{{Value("windows"), Value("Windows")}})},
                {Value("engine"), Value("windows")},
                {Value("voices"), Value(std::move(voices))}}));
          } else if (call.method_name() == "hasBookPosition" ||
                     call.method_name() == "hasPreviousPosition" ||
                     call.method_name() == "previousPosition") {
            const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
            if (!args) throw std::invalid_argument("Expected speech arguments.");
            if (call.method_name() == "hasBookPosition") {
              if (args->size() != 1) throw std::invalid_argument("Expected only the book scope.");
              result->Success(Value(engine_.HasBookPosition(Required(*args, "book"))));
            } else if (call.method_name() == "hasPreviousPosition") {
              result->Success(Value(engine_.HasPreviousPosition(Required(*args, "book"))));
            } else {
              const auto at = engine_.PreviousPosition(Chapter(*args));
              if (at) result->Success(Value(at));
              else result->Success();
            }
          } else if (call.method_name() == "seekTo") {
            const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
            const auto* offset = args ? Find<int>(*args, "offset") : nullptr;
            if (!offset) throw std::invalid_argument("Expected speech position.");
            result->Success(Value(engine_.SeekTo(Required(*args, "id"), *offset)));
          } else if (call.method_name() == "enqueueLocal") {
            const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
            if (!args) throw std::invalid_argument("Expected speech arguments.");
            std::optional<SpeechChapter> next;
            if (Find<std::string>(*args, "id")) next = Chapter(*args);
            result->Success(Value(engine_.EnqueueLocal(Required(*args, "afterId"), std::move(next))));
          } else if (call.method_name() == "switchChapter") {
            const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
            if (!args) throw std::invalid_argument("Expected speech arguments.");
            result->Success(Value(engine_.SwitchChapter(Required(*args, "afterId"),
                Chapter(*args))));
          } else if (Dispatch(call)) {
            result->Success();
          } else {
            result->NotImplemented();
          }
        } catch (const std::invalid_argument& error) {
          result->Error("invalid_argument", error.what());
        } catch (const std::runtime_error& error) {
          result->Error("speech_storage", error.what());
        } catch (...) {
          if (call.method_name() != "voiceCatalog" && call.method_name() != "hasBookPosition") {
            engine_.Control(SpeechCommand::stop);
          }
          result->Error("speech_unavailable",
                        "Windows speech is unavailable. Check your installed voices.");
        }
      });
  events_.SetStreamHandler(std::make_unique<flutter::StreamHandlerFunctions<Value>>(
      [this](const Value*, std::unique_ptr<flutter::EventSink<Value>>&& sink) -> StreamError {
        sink_ = std::move(sink);
        engine_.Listen();
        return nullptr;
      },
      [this](const Value*) -> StreamError {
        // The speech sheet can close while the chapter keeps playing.
        sink_.reset();
        return nullptr;
      }));
}

SpeechPlugin::~SpeechPlugin() {
  engine_.SetRenderer({});
  events_.SetStreamHandler(nullptr);
  commands_.SetMethodCallHandler(nullptr);
}

bool SpeechPlugin::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) noexcept {
  return engine_.HandleMessage(message, wparam, lparam);
}

bool SpeechPlugin::Dispatch(const flutter::MethodCall<Value>& call) {
  const auto& name = call.method_name();
  if (name == "setUiActive") {
    return true;
  }
  if (name == "clearResume") {
    engine_.ClearResume();
    return true;
  }
  if (name == "start" || name == "enqueue" || name == "configure") {
    const auto* options = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
    if (!options) throw std::invalid_argument("Expected speech arguments.");
    if (name == "start") {
      engine_.Start(Required(*options, "id"), Required(*options, "title"),
                    Required(*options, "text"), Option<int>(*options, "offset"),
                    Option<std::string>(*options, "book").value_or(""),
                    Option<bool>(*options, "remember").value_or(true),
                    Option<std::string>(*options, "renderer").value_or(""), Slot(*options),
                    Option<int>(*options, "mergeLimit").value_or(0));
    } else if (name == "enqueue") {
      const auto& after = Required(*options, "afterId");
      const auto* id = Find<std::string>(*options, "id");
      if (id) {
        engine_.Enqueue(after, Chapter(*options));
      } else {
        engine_.Enqueue(after, std::nullopt);
      }
    } else {
      engine_.Configure(Option<double>(*options, "rate"), Option<double>(*options, "pitch"),
                        Option<std::string>(*options, "voice"), Option<int>(*options, "minutes"));
    }
    return true;
  }
  static const std::map<std::string, SpeechCommand> controls = {
      {"pause", SpeechCommand::pause}, {"resume", SpeechCommand::resume},
      {"previous", SpeechCommand::previous}, {"next", SpeechCommand::next},
      {"stop", SpeechCommand::stop}};
  const auto it = controls.find(name);
  if (it == controls.end()) return false;
  engine_.Control(it->second);
  return true;
}

void SpeechPlugin::Publish(const SpeechState& state) {
  if (!sink_) return;
  Map voices;
  for (const auto& [id, name] : state.voices) {
    voices.emplace(Value(id), Value(name));
  }
  Map event = {
      {Value("phase"), Value(state.phase)},
      {Value("title"), Value(state.title)},
      {Value("voice"), Value(state.voice)},
      {Value("voices"), Value(std::move(voices))},
      {Value("rate"), Value(state.rate)},
      {Value("pitch"), Value(state.pitch)},
      {Value("progress"), Value(state.progress)},
      {Value("offset"), Value(state.offset)},
      {Value("mergedEnd"), Value(state.merged_end)},
      {Value("remainingMs"), Value(state.remaining_ms)},
      {Value("hasPosition"), Value(state.has_position)},
      {Value("canPrevious"), Value(state.can_previous)},
      {Value("canNext"), Value(state.can_next)},
      {Value("minutes"), Value(state.minutes)}};
  if (!state.chapter_id.empty()) event.emplace(Value("id"), Value(state.chapter_id));
  if (!state.error.empty()) event.emplace(Value("error"), Value(state.error));
  sink_->Success(Value(std::move(event)));
}

}  // namespace omnira
