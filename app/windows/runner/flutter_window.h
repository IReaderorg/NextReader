#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>

#include <memory>

#include "win32_window.h"

namespace omnira {
class NotificationPlugin;
class SpeechPlugin;
class VaultPlugin;
}

// Native window hosting the Flutter view and the system speech adapter.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<omnira::NotificationPlugin> notifications_;
  std::unique_ptr<omnira::SpeechPlugin> speech_;
  std::unique_ptr<omnira::VaultPlugin> vault_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> display_;
  bool display_requested_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
