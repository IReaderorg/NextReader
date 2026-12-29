#include "notification_plugin.h"

#include <shellapi.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cwchar>
#include <utility>

#include "resource.h"

namespace omnira {
namespace {

using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;

constexpr UINT kTrayCallbackMessage = WM_APP + 0x42;
constexpr UINT kTrayIconId = 0x4F4E;  // 'ON'
constexpr UINT_PTR kTrayCleanupTimerId = 0x4F4E01;
constexpr UINT_PTR kErrorFlashTimerId = 0x4F4E02;
constexpr UINT kTrayCleanupDelayMs = 10000;
constexpr UINT kErrorFlashDelayMs = 4000;

const std::string* FindString(const Map& map, const char* key) {
  const auto it = map.find(Value(key));
  if (it == map.end()) return nullptr;
  return std::get_if<std::string>(&it->second);
}

bool FindBool(const Map& map, const char* key, bool fallback) {
  const auto it = map.find(Value(key));
  if (it == map.end()) return fallback;
  if (const auto* value = std::get_if<bool>(&it->second)) return *value;
  return fallback;
}

int64_t FindInt64(const Map& map, const char* key, int64_t fallback) {
  const auto it = map.find(Value(key));
  if (it == map.end()) return fallback;
  if (const auto* value = std::get_if<int32_t>(&it->second)) return *value;
  if (const auto* value = std::get_if<int64_t>(&it->second)) return *value;
  return fallback;
}

std::wstring Utf8ToWideSanitized(const std::string& input, size_t max_chars) {
  if (input.empty() || max_chars == 0) return L"";
  const int needed = MultiByteToWideChar(
      CP_UTF8, 0, input.data(), static_cast<int>(input.size()), nullptr, 0);
  if (needed <= 0) return L"";
  std::wstring raw(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, input.data(), static_cast<int>(input.size()),
                      raw.data(), needed);
  std::wstring clean;
  clean.reserve(std::min(raw.size(), max_chars));
  for (wchar_t ch : raw) {
    if (ch >= 0x20 && ch != 0x7F) {
      clean.push_back(ch);
    } else if (ch == L'\n' || ch == L'\t') {
      clean.push_back(L' ');
    }
    if (clean.size() >= max_chars) break;
  }
  while (!clean.empty() && clean.back() == L' ') clean.pop_back();
  size_t leading = 0;
  while (leading < clean.size() && clean[leading] == L' ') ++leading;
  if (leading > 0) clean.erase(0, leading);
  return clean;
}

template <size_t N>
void CopyBounded(wchar_t (&dest)[N], const std::wstring& src) {
  const size_t count = std::min(src.size(), N - 1);
  wmemcpy(dest, src.data(), count);
  dest[count] = L'\0';
}

}  // namespace

NotificationPlugin::NotificationPlugin(HWND hwnd,
                                       flutter::BinaryMessenger* messenger)
    : hwnd_(hwnd),
      taskbar_created_msg_(RegisterWindowMessageW(L"TaskbarButtonCreated")),
      channel_(std::make_unique<flutter::MethodChannel<Value>>(
          messenger, "dev.omnira.app/notifications",
          &flutter::StandardMethodCodec::GetInstance())) {
  EnsureTaskbar();
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
        HandleCall(call, std::move(result));
      });
}

NotificationPlugin::~NotificationPlugin() {
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  if (hwnd_) {
    KillTimer(hwnd_, kTrayCleanupTimerId);
    KillTimer(hwnd_, kErrorFlashTimerId);
  }
  operations_.clear();
  error_flash_ = false;
  UpdateTaskbar();
  RemoveTrayIcon();
  if (tray_icon_) {
    DestroyIcon(tray_icon_);
    tray_icon_ = nullptr;
  }
  ReleaseTaskbar();
}

void NotificationPlugin::EnsureTaskbar() {
  if (taskbar_ || !hwnd_) return;
  ITaskbarList3* list = nullptr;
  const HRESULT hr = CoCreateInstance(
      CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&list));
  if (SUCCEEDED(hr) && list) {
    if (SUCCEEDED(list->HrInit())) {
      taskbar_ = list;
    } else {
      list->Release();
    }
  }
}

void NotificationPlugin::ReleaseTaskbar() {
  if (taskbar_) {
    taskbar_->Release();
    taskbar_ = nullptr;
  }
}

void NotificationPlugin::UpdateTaskbar() {
  if (!hwnd_) return;
  EnsureTaskbar();
  if (!taskbar_) return;

  bool has_running = false;
  bool has_paused = false;
  bool has_determinate_running = false;
  uint64_t running_completed = 0;
  uint64_t running_total = 0;
  bool has_determinate_paused = false;
  uint64_t paused_completed = 0;
  uint64_t paused_total = 0;

  for (const auto& [_, op] : operations_) {
    if (op.status == "running") {
      has_running = true;
      if (!op.indeterminate && op.total > 0) {
        has_determinate_running = true;
        const int64_t clamped = std::clamp<int64_t>(op.completed, 0, op.total);
        running_completed += static_cast<uint64_t>(clamped);
        running_total += static_cast<uint64_t>(op.total);
      }
    } else if (op.status == "paused") {
      has_paused = true;
      if (!op.indeterminate && op.total > 0) {
        has_determinate_paused = true;
        const int64_t clamped = std::clamp<int64_t>(op.completed, 0, op.total);
        paused_completed += static_cast<uint64_t>(clamped);
        paused_total += static_cast<uint64_t>(op.total);
      }
    }
  }

  if (has_running) {
    if (has_determinate_running && running_total > 0) {
      taskbar_->SetProgressState(hwnd_, TBPF_NORMAL);
      taskbar_->SetProgressValue(hwnd_, running_completed, running_total);
    } else {
      taskbar_->SetProgressState(hwnd_, TBPF_INDETERMINATE);
    }
    return;
  }

  if (has_paused) {
    taskbar_->SetProgressState(hwnd_, TBPF_PAUSED);
    if (has_determinate_paused && paused_total > 0) {
      taskbar_->SetProgressValue(hwnd_, paused_completed, paused_total);
    } else {
      taskbar_->SetProgressValue(hwnd_, 1, 1);
    }
    return;
  }

  if (error_flash_) {
    taskbar_->SetProgressState(hwnd_, TBPF_ERROR);
    taskbar_->SetProgressValue(hwnd_, 1, 1);
    return;
  }

  taskbar_->SetProgressState(hwnd_, TBPF_NOPROGRESS);
}

std::wstring NotificationPlugin::BuildTooltip() const {
  if (operations_.empty()) return L"Omnira";
  const auto& first = operations_.begin()->second;
  std::wstring tip = L"Omnira";
  const std::wstring title = Utf8ToWideSanitized(first.title, 72);
  if (!title.empty()) {
    tip += L" - ";
    tip += title;
  }
  const std::wstring detail = Utf8ToWideSanitized(first.detail, 36);
  if (!detail.empty()) {
    tip += L" (";
    tip += detail;
    tip += L")";
  } else if (!first.indeterminate && first.total > 0) {
    const int64_t clamped = std::clamp<int64_t>(first.completed, 0, first.total);
    tip += L" (" + std::to_wstring(clamped) + L"/" +
           std::to_wstring(first.total) + L")";
  }
  if (operations_.size() > 1) {
    tip += L" +" + std::to_wstring(operations_.size() - 1);
  }
  return tip;
}

void NotificationPlugin::EnsureTrayIcon(const std::wstring& tip) {
  if (!hwnd_) return;
  if (!tray_icon_) {
    tray_icon_ = static_cast<HICON>(LoadImageW(
        GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
        LR_DEFAULTCOLOR));
  }
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = hwnd_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = tray_icon_ ? tray_icon_ : LoadIconW(nullptr, IDI_APPLICATION);
  CopyBounded(data.szTip, tip);

  if (!tray_added_) {
    tray_added_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
    if (tray_added_) {
      data.uVersion = NOTIFYICON_VERSION_4;
      Shell_NotifyIconW(NIM_SETVERSION, &data);
    }
  } else {
    Shell_NotifyIconW(NIM_MODIFY, &data);
  }
}

void NotificationPlugin::RemoveTrayIcon() {
  if (!hwnd_ || !tray_added_) return;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = hwnd_;
  data.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_DELETE, &data);
  tray_added_ = false;
}

void NotificationPlugin::ShowBalloon(const std::wstring& title,
                                     const std::wstring& body,
                                     bool is_error) {
  if (!hwnd_) return;
  EnsureTrayIcon(BuildTooltip());
  if (!tray_added_) return;

  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = hwnd_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_INFO | NIF_TIP;
  data.dwInfoFlags =
      (is_error ? NIIF_ERROR : NIIF_INFO) | NIIF_RESPECT_QUIET_TIME;
  CopyBounded(data.szTip, BuildTooltip());
  CopyBounded(data.szInfoTitle, title.empty() ? L"Omnira" : title);
  CopyBounded(data.szInfo, body.empty() ? L"Omnira" : body);
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

void NotificationPlugin::HandleCall(
    const flutter::MethodCall<Value>& call,
    std::unique_ptr<flutter::MethodResult<Value>> result) try {
  const auto& method = call.method_name();
  const auto* args =
      call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;

  if (method == "showOperationNotification") {
    if (!args) {
      result->Success(Value(false));
      return;
    }
    const auto* id = FindString(*args, "id");
    const auto* status = FindString(*args, "status");
    const auto* title = FindString(*args, "title");
    if (!id || id->empty() || !status || !title) {
      result->Success(Value(false));
      return;
    }
    const auto* detail = FindString(*args, "detail");
    const int64_t completed = FindInt64(*args, "completed", 0);
    const int64_t total = FindInt64(*args, "total", 0);
    const bool indeterminate = FindBool(*args, "indeterminate", total <= 0);
    const bool notify_on_finish = FindBool(*args, "notifyOnFinish", true);

    if (*status == "running" || *status == "paused") {
      KillTimer(hwnd_, kTrayCleanupTimerId);
      KillTimer(hwnd_, kErrorFlashTimerId);
      error_flash_ = false;
      operations_[*id] = OperationEntry{
          *status,
          *title,
          detail ? *detail : "",
          completed,
          total,
          indeterminate,
      };
      UpdateTaskbar();
      EnsureTrayIcon(BuildTooltip());
    } else if (*status == "cancelled") {
      operations_.erase(*id);
      UpdateTaskbar();
      if (operations_.empty()) RemoveTrayIcon();
    } else if (*status == "completed" || *status == "failed") {
      operations_.erase(*id);
      const bool is_error = (*status == "failed");
      if (is_error && operations_.empty()) {
        error_flash_ = true;
        SetTimer(hwnd_, kErrorFlashTimerId, kErrorFlashDelayMs, nullptr);
      }
      UpdateTaskbar();
      if (notify_on_finish) {
        const std::wstring wide_title = Utf8ToWideSanitized(*title, 63);
        const std::wstring wide_body =
            detail ? Utf8ToWideSanitized(*detail, 255) : L"";
        ShowBalloon(wide_title,
                    wide_body.empty() ? wide_title : wide_body, is_error);
        if (operations_.empty()) {
          SetTimer(hwnd_, kTrayCleanupTimerId, kTrayCleanupDelayMs, nullptr);
        }
      } else if (operations_.empty()) {
        RemoveTrayIcon();
      }
    }
    result->Success(Value(true));
    return;
  }

  if (method == "clearOperationNotification") {
    if (args) {
      if (const auto* id = FindString(*args, "id"); id && !id->empty()) {
        operations_.erase(*id);
      }
    }
    UpdateTaskbar();
    if (operations_.empty()) RemoveTrayIcon();
    result->Success(Value(true));
    return;
  }

  if (method == "clearAllOperationNotifications") {
    operations_.clear();
    error_flash_ = false;
    if (hwnd_) {
      KillTimer(hwnd_, kTrayCleanupTimerId);
      KillTimer(hwnd_, kErrorFlashTimerId);
    }
    UpdateTaskbar();
    RemoveTrayIcon();
    result->Success(Value(true));
    return;
  }

  result->NotImplemented();
} catch (...) {
  result->Success(Value(false));
}

bool NotificationPlugin::HandleMessage(UINT message, WPARAM wparam,
                                       LPARAM lparam) noexcept {
  if (taskbar_created_msg_ != 0 && message == taskbar_created_msg_) {
    ReleaseTaskbar();
    EnsureTaskbar();
    UpdateTaskbar();
    if (!operations_.empty()) {
      tray_added_ = false;
      EnsureTrayIcon(BuildTooltip());
    }
    return false;
  }
  if (message == WM_TIMER) {
    if (wparam == kTrayCleanupTimerId) {
      KillTimer(hwnd_, kTrayCleanupTimerId);
      if (operations_.empty()) RemoveTrayIcon();
      return true;
    }
    if (wparam == kErrorFlashTimerId) {
      KillTimer(hwnd_, kErrorFlashTimerId);
      error_flash_ = false;
      UpdateTaskbar();
      return true;
    }
  }
  if (message == kTrayCallbackMessage) {
    const UINT event = LOWORD(lparam);
    if (event == WM_LBUTTONUP || event == NIN_SELECT ||
        event == NIN_KEYSELECT || event == NIN_BALLOONUSERCLICK) {
      if (hwnd_) {
        if (IsIconic(hwnd_)) ShowWindow(hwnd_, SW_RESTORE);
        SetForegroundWindow(hwnd_);
      }
      return true;
    }
  }
  return false;
}

}  // namespace omnira
