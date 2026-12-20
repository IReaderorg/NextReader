#include "../speech_plugin.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <roapi.h>

#include <cassert>
#include <iostream>
#include <utility>

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
const auto& codec = flutter::StandardMethodCodec::GetInstance();
constexpr char kCommands[] = "dev.nextreader.app/speech";
constexpr char kEvents[] = "dev.nextreader.app/speech/state";

// Exercise the real plugin and Flutter's binary method codec without a view.
class Messenger : public flutter::BinaryMessenger {
 public:
  void SetMessageHandler(const std::string& name,
                         flutter::BinaryMessageHandler handler) override {
    if (handler) {
      handlers[name] = std::move(handler);
    } else {
      handlers.erase(name);
    }
  }

  void Send(const std::string& name, const uint8_t* bytes, size_t size,
            flutter::BinaryReply reply) const override {
    if (name == kCommands) {
      auto request = codec.DecodeMethodCall(bytes, size);
      assert(request && request->arguments());
      const auto& data = std::get<Map>(*request->arguments());
      assert(std::get<std::string>(data.at(Value("renderer"))) == std::string(32, 'a'));
      assert(!data.count(Value("title")) && !data.count(Value("text")));
      assert(!data.count(Value("slot")) && !data.count(Value("book")));
      if (request->method_name() == "synthesize") {
        assert(std::get<int>(data.at(Value("length"))) == 4);
        assert(std::get<int>(data.at(Value("start"))) == 0);
        assert(std::get<std::string>(data.at(Value("id"))) == "remote");
        assert(reply);
        pending = std::move(reply);
      } else {
        assert(request->method_name() == "cancelSynthesis" ||
               request->method_name() == "releaseSynthesis");
      }
      requests.push_back(request->method_name());
      return;
    }
    assert(name == kEvents);
    flutter::MethodResultFunctions<> response(
        [&](const Value* event) {
          assert(event);
          state = std::get<Map>(*event);
          ++received;
        }, nullptr, nullptr);
    assert(codec.DecodeAndProcessResponseEnvelope(bytes, size, &response));
  }

  std::string Call(const std::string& channel, const std::string& method,
                   Map args = {}) {
    auto message = codec.EncodeMethodCall(
        flutter::MethodCall<>(method, std::make_unique<Value>(std::move(args))));
    assert(message);
    std::string outcome = "pending";
    handlers.at(channel)(message->data(), message->size(),
        [&](const uint8_t* bytes, size_t size) {
          if (!size) {
            outcome = "unknown";
            return;
          }
          flutter::MethodResultFunctions<> response(
              [&](const Value* value) {
                if (value && std::holds_alternative<Map>(*value)) response_data = std::get<Map>(*value);
                outcome = "ok";
              },
              [&](const std::string& code, const std::string&, const Value*) {
                outcome = code;
              }, nullptr);
          assert(codec.DecodeAndProcessResponseEnvelope(bytes, size, &response));
        });
    return outcome;
  }

  std::map<std::string, flutter::BinaryMessageHandler> handlers;
  Map response_data;
  mutable Map state;
  mutable flutter::BinaryReply pending;
  mutable std::vector<std::string> requests;
  mutable int received = 0;
};
}  // namespace

int main() {
  _set_abort_behavior(0, _WRITE_ABORT_MSG | _CALL_REPORTFAULT);
  SetErrorMode(SEM_NOGPFAULTERRORBOX);
  assert(SUCCEEDED(RoInitialize(RO_INIT_SINGLETHREADED)));
  Messenger host;
  {
    nextreader::SpeechPlugin plugin(nullptr, &host, false, true);
    assert(host.Call(kEvents, "listen") == "ok");
    assert(host.received == 1);
    assert(std::get<std::string>(host.state.at(Value("phase"))) == "idle");
    assert(!host.state.count(Value("id")) && !host.state.count(Value("error")));
    assert(!std::get<bool>(host.state.at(Value("hasPosition"))));
    assert(host.Call(kCommands, "clearResume") == "ok");
    const auto& voices = std::get<Map>(host.state.at(Value("voices")));
    assert(!voices.empty());
    const auto received = host.received;
    assert(host.Call(kCommands, "voiceCatalog") == "ok");
    assert(host.received == received);
    assert(std::get<std::string>(host.response_data.at(Value("engine"))) == "windows");
    const auto& catalog = std::get<flutter::EncodableList>(host.response_data.at(Value("voices")));
    assert(catalog.size() == voices.size());
    const auto& item = std::get<Map>(catalog.front());
    assert(!std::get<std::string>(item.at(Value("tag"))).empty());
    assert(!std::get<std::string>(item.at(Value("name"))).empty());
    assert(std::get<bool>(item.at(Value("installed"))));
    assert(!std::get<bool>(item.at(Value("online"))));
    assert(std::get<int>(host.state.at(Value("offset"))) == 0);
    assert(std::get<int>(host.state.at(Value("remainingMs"))) == 0);
    assert(host.Call(kCommands, "configure",
                     {{Value("rate"), Value(1.2)}, {Value("pitch"), Value(.9)},
                      {Value("minutes"), Value(15)}}) == "ok");
    assert(std::get<double>(host.state.at(Value("rate"))) == 1.2);
    assert(std::get<double>(host.state.at(Value("pitch"))) == .9);
    assert(std::get<int>(host.state.at(Value("minutes"))) == 15);
    assert(host.Call(kCommands, "configure",
                     {{Value("rate"), Value(50.)}}) == "invalid_argument");
    assert(host.Call(kCommands, "start", {{Value("id"), Value("1")}}) ==
           "invalid_argument");
    assert(host.Call(kCommands, "enqueue", {{Value("afterId"), Value("1")}}) == "ok");
    assert(host.Call(kCommands, "enqueue") == "invalid_argument");
    assert(host.Call(kCommands, "seekTo") == "invalid_argument");
    assert(host.Call(kCommands, "seekTo", {{Value("id"),Value("missing")},
                                           {Value("offset"),Value(12)}}) == "ok");
    assert(host.Call(kCommands, "switchChapter") == "invalid_argument");
    assert(host.Call(kCommands, "switchChapter", {
      {Value("afterId"), Value("wrong")}, {Value("id"), Value("other")},
      {Value("title"), Value("Other")}, {Value("text"), Value("Example")}}) == "ok");
    assert(host.Call(kCommands, "unknown") == "unknown");
    Map chapter{{Value("id"), Value("remote")}, {Value("title"), Value("Private")},
                {Value("text"), Value("Test")}, {Value("renderer"), Value("https://example.org")}};
    assert(host.Call(kCommands, "start", chapter) == "invalid_argument");
    assert(host.requests.empty());
    chapter[Value("renderer")] = Value(std::string(32, 'a'));
    chapter[Value("book")] = Value(std::string(64, 'b'));
    chapter[Value("slot")] = Value("not-a-digest");
    assert(host.Call(kCommands, "start", chapter) == "invalid_argument");
    chapter[Value("slot")] = Value(std::string(64, 'c'));
    chapter[Value("remember")] = Value(false);
    assert(host.Call(kCommands, "start", chapter) == "invalid_argument");
    chapter.erase(Value("remember"));
    assert(host.Call(kCommands, "hasPreviousPosition", chapter) == "ok");
    assert(host.Call(kCommands, "previousPosition", chapter) == "ok");
    assert(host.requests.empty());
    assert(host.Call(kCommands, "start", chapter) == "ok");
    assert(host.pending && host.requests.size() == 1 && host.requests.front() == "synthesize");
    assert(host.Call(kCommands, "stop") == "ok");
    assert(host.requests.size() == 3 && host.requests[1] == "cancelSynthesis");
    assert(host.requests[2] == "releaseSynthesis");
    auto response = codec.EncodeSuccessEnvelope(nullptr);
    host.pending(response->data(), response->size());
    assert(std::get<std::string>(host.state.at(Value("phase"))) == "idle");
    assert(host.Call(kEvents, "cancel") == "ok");
    const int delivered = host.received;
    assert(host.Call(kCommands, "stop") == "ok");
    assert(host.received == delivered);
    assert(host.Call(kEvents, "listen") == "ok");
    assert(std::get<int>(host.state.at(Value("minutes"))) == 0);
  }
  assert(host.handlers.empty());
  RoUninitialize();
  std::cout << "Windows speech Flutter method and event channels passed\n";
}
