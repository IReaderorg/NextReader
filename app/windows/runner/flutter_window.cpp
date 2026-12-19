#include "flutter_window.h"

#include <optional>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "speech_plugin.h"
#include "vault_plugin.h"

#ifdef NEXTREADER_INTEGRATION_TEST
#include "utils.h"

namespace {
const std::filesystem::path& IntegrationVaultPath() {
  static const auto path = std::filesystem::temp_directory_path() /
      (L"nextreader-vault-" + std::to_wstring(GetCurrentProcessId()) + L"-" +
       std::to_wstring(GetTickCount64()) + L".dpapi");
  return path;
}
}  // namespace
#endif

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  speech_ = std::make_unique<nextreader::SpeechPlugin>(
      GetHandle(), flutter_controller_->engine()->messenger());
#ifdef NEXTREADER_INTEGRATION_TEST
  vault_ = std::make_unique<nextreader::VaultPlugin>(
      flutter_controller_->engine()->messenger(), IntegrationVaultPath());
#else
  vault_ = std::make_unique<nextreader::VaultPlugin>(
      flutter_controller_->engine()->messenger());
#endif
  using Value = flutter::EncodableValue;
  display_ = std::make_unique<flutter::MethodChannel<Value>>(
      flutter_controller_->engine()->messenger(), "dev.nextreader.app/display",
      &flutter::StandardMethodCodec::GetInstance());
  display_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
#ifdef NEXTREADER_INTEGRATION_TEST
        if (call.method_name() == "integrationVaultPath") {
          result->Success(Value(Utf8FromUtf16(IntegrationVaultPath().c_str())));
          return;
        }
#endif
        if (call.method_name() != "keepScreenOn" &&
            call.method_name() != "secureScreen") {
          result->NotImplemented();
          return;
        }
        const auto* on = std::get_if<bool>(call.arguments());
        if (!on) {
          result->Error("argument", "Expected a boolean.");
          return;
        }
        if (call.method_name() == "secureScreen") {
          const DWORD privacy = *on ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE;
          const bool applied = SetWindowDisplayAffinity(GetHandle(), privacy) != FALSE;
          result->Success(Value(applied));
          return;
        }
        const auto flags = *on ? ES_CONTINUOUS | ES_DISPLAY_REQUIRED : ES_CONTINUOUS;
        const bool accepted = SetThreadExecutionState(flags) != 0;
        if (accepted) display_requested_ = *on;
        result->Success(Value(accepted));
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (display_requested_) {
    SetThreadExecutionState(ES_CONTINUOUS);
    display_requested_ = false;
  }
  if (display_) display_->SetMethodCallHandler(nullptr);
  display_.reset();
  vault_.reset();
  speech_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (speech_ && speech_->HandleMessage(message, wparam, lparam)) {
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
