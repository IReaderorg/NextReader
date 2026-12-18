#pragma once

#include <flutter/encodable_value.h>
#include <flutter/event_channel.h>
#include <flutter/event_sink.h>
#include <flutter/method_channel.h>

#include "speech_engine.h"

namespace nextreader {

class SpeechPlugin {
 public:
  SpeechPlugin(HWND window, flutter::BinaryMessenger* messenger, bool persist = true, bool muted = false);
  ~SpeechPlugin();
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) noexcept;

 private:
  void Publish(const SpeechState& state);
  bool Dispatch(const flutter::MethodCall<flutter::EncodableValue>& call);

  flutter::MethodChannel<> commands_;
  flutter::EventChannel<> events_;
  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> sink_;
  SpeechEngine engine_;
};

}  // namespace nextreader
