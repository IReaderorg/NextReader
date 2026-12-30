#include "flutter_window.h"

#include <charconv>
#include <optional>
#include <shlobj.h>
#include <string_view>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "notification_plugin.h"
#include "speech_plugin.h"
#include "vault_plugin.h"

namespace {
bool IsVideoDestination(std::string_view value) {
  constexpr std::string_view prefix = "http://127.0.0.1:";
  if (value.size() > 128 || value.substr(0, prefix.size()) != prefix) {
    return false;
  }
  value.remove_prefix(prefix.size());
  const size_t slash = value.find('/');
  if (slash < 4 || slash > 5 || value.front() == '0') return false;
  unsigned int port = 0;
  const auto parsed =
      std::from_chars(value.data(), value.data() + slash, port);
  if (parsed.ec != std::errc{} || parsed.ptr != value.data() + slash ||
      port < 1024 || port > 65535) {
    return false;
  }
  value.remove_prefix(slash + 1);
  if (value.size() < 70 ||
      value.substr(0, 64).find_first_not_of("0123456789abcdef") !=
          std::string_view::npos ||
      value.substr(64, 6) != "/video") {
    return false;
  }
  value.remove_prefix(70);
  if (value.empty()) return true;
  if (value.substr(0, 3) != "#t=") return false;
  value.remove_prefix(3);
  const size_t dot = value.find('.');
  if (dot == 0 || dot > 6 || (dot > 1 && value.front() == '0') ||
      value.size() != dot + 4 ||
      value.substr(dot + 1).find_first_not_of("0123456789") !=
          std::string_view::npos) {
    return false;
  }
  unsigned int seconds = 0;
  const auto parsed_time =
      std::from_chars(value.data(), value.data() + dot, seconds);
  return parsed_time.ec == std::errc{} && parsed_time.ptr == value.data() + dot &&
         seconds < 360000;
}

bool OpenVlc(REFKNOWNFOLDERID folder, const std::string& address) {
  PWSTR root = nullptr;
  const HRESULT status =
      SHGetKnownFolderPath(folder, KF_FLAG_DEFAULT, nullptr, &root);
  const std::wstring directory = root ? root : L"";
  CoTaskMemFree(root);
  if (FAILED(status) || directory.size() < 3 || directory[1] != L':' ||
      directory[2] != L'\\' || directory.find(L'"') != std::wstring::npos) {
    return false;
  }
  const auto working = directory + L"\\VideoLAN\\VLC";
  const auto executable = working + L"\\vlc.exe";
  // Neither the executable nor the flags come from the source or the user.
  auto command = L"\"" + executable +
      L"\" --ignore-config --no-one-instance --no-media-library"
      L" --no-qt-recentplay --play-and-exit \"" +
      std::wstring(address.begin(), address.end()) + L"\"";
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(executable.c_str(), command.data(), nullptr, nullptr,
                      FALSE, 0, nullptr, working.c_str(), &startup, &process)) {
    return false;
  }
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);
  return true;
}
}  // namespace

#ifdef OMNIRA_INTEGRATION_TEST
#include "utils.h"

namespace {
const std::filesystem::path& IntegrationVaultPath() {
  static const auto path = std::filesystem::temp_directory_path() /
      (L"omnira-vault-" + std::to_wstring(GetCurrentProcessId()) + L"-" +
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
  notifications_ = std::make_unique<omnira::NotificationPlugin>(
      GetHandle(), flutter_controller_->engine()->messenger());
  speech_ = std::make_unique<omnira::SpeechPlugin>(
      GetHandle(), flutter_controller_->engine()->messenger());
#ifdef OMNIRA_INTEGRATION_TEST
  vault_ = std::make_unique<omnira::VaultPlugin>(
      flutter_controller_->engine()->messenger(), IntegrationVaultPath());
#else
  vault_ = std::make_unique<omnira::VaultPlugin>(
      flutter_controller_->engine()->messenger());
#endif
  using Value = flutter::EncodableValue;
  display_ = std::make_unique<flutter::MethodChannel<Value>>(
      flutter_controller_->engine()->messenger(), "dev.omnira.app/display",
      &flutter::StandardMethodCodec::GetInstance());
  display_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
#ifdef OMNIRA_INTEGRATION_TEST
        if (call.method_name() == "integrationVaultPath") {
          result->Success(Value(Utf8FromUtf16(IntegrationVaultPath().c_str())));
          return;
        }
#endif
        if (call.method_name() == "appVersion") {
#ifdef OMNIRA_INTEGRATION_TEST
          result->Error("unsupported", "App updates are unavailable.");
#else
          result->Success(Value(std::string(FLUTTER_VERSION)));
#endif
          return;
        }
        if (call.method_name() == "openVideoPlayer" ||
            call.method_name() == "openAudioPlayer") {
          const auto* address = std::get_if<std::string>(call.arguments());
          const bool opened = address && GetForegroundWindow() == GetHandle() &&
              IsVideoDestination(*address) &&
              (OpenVlc(FOLDERID_ProgramFiles, *address) ||
               OpenVlc(FOLDERID_ProgramFilesX86, *address));
          result->Success(Value(opened));
          return;
        }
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
  notifications_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (notifications_ &&
      notifications_->HandleMessage(message, wparam, lparam)) {
    return 0;
  }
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
