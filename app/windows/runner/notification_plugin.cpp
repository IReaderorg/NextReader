#include "notification_plugin.h"

#include <shellapi.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cwchar>
#include <string_view>
#include <type_traits>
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
  if (!clean.empty() && IS_HIGH_SURROGATE(clean.back())) clean.pop_back();
  size_t leading = 0;
  while (leading < clean.size() && clean[leading] == L' ') ++leading;
  if (leading > 0) clean.erase(0, leading);
  return clean;
}

std::wstring MenuText(const std::string& text) {
  std::wstring label;
  for (wchar_t ch : Utf8ToWideSanitized(text, 80)) {
    if (ch == L'&') label.push_back(L'&');  // Literal, not a menu mnemonic.
    label.push_back(ch);
  }
  return label;
}

void ShowTrayMenu(HWND hwnd, POINT point,
                  const std::vector<NotificationPlugin::TrayAction>& actions) {
  if (!hwnd || actions.empty()) return;
  if (point.x == -1 && point.y == -1) {
    NOTIFYICONIDENTIFIER icon{};
    icon.cbSize = sizeof(icon);
    icon.hWnd = hwnd;
    icon.uID = kTrayIconId;
    RECT rect{};
    if (SUCCEEDED(Shell_NotifyIconGetRect(&icon, &rect))) {
      point = {rect.left, rect.top};
    } else if (!GetCursorPos(&point)) {
      return;
    }
  }
  std::unique_ptr<std::remove_pointer_t<HMENU>, decltype(&DestroyMenu)> menu(
      CreatePopupMenu(), DestroyMenu);
  if (!menu) return;
  UINT_PTR index = 0;
  for (const auto& action : actions) {
    if (!AppendMenuW(menu.get(), MF_STRING, ++index, action.label.c_str())) return;
  }
  SetForegroundWindow(hwnd);
  const UINT flags = TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON |
                     (GetSystemMetrics(SM_MENUDROPALIGNMENT) ? TPM_RIGHTALIGN : TPM_LEFTALIGN);
  const UINT choice = TrackPopupMenuEx(menu.get(), flags, point.x, point.y, hwnd, nullptr);
  if (!IsWindow(hwnd)) return;
  PostMessageW(hwnd, WM_NULL, 0, 0);
  if (choice && choice <= actions.size()) actions[choice - 1].invoke();
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = hwnd;
  icon.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_SETFOCUS, &icon);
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
      channel_(std::make_shared<flutter::MethodChannel<Value>>(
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
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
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
  data.uFlags = NIF_INFO | NIF_TIP | NIF_SHOWTIP;
  data.dwInfoFlags =
      (is_error ? NIIF_ERROR : NIIF_INFO) | NIIF_RESPECT_QUIET_TIME;
  CopyBounded(data.szTip, BuildTooltip());
  CopyBounded(data.szInfoTitle, title.empty() ? L"Omnira" : title);
  CopyBounded(data.szInfo, body.empty() ? L"Omnira" : body);
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

std::shared_ptr<NotificationPlugin::Controls> NotificationPlugin::ReadControls(
    const Map& args, const std::string& status, const OperationEntry& previous) {
  const auto* token = FindString(args, "controlId");
  const auto it = args.find(Value("actions"));
  if (!token || token->find_first_not_of(" \t\r\n") == std::string::npos ||
      it == args.end()) return {};
  const auto* actions = std::get_if<Map>(&it->second);
  if (!actions) return {};

  const auto label = [actions](const char* key) -> std::string_view {
    const auto* value = FindString(*actions, key);
    return value ? std::string_view(*value) : std::string_view{};
  };
  const auto transition = label(status == "running" ? "pause" : "resume");
  const auto cancel = label("cancel");
  if (transition.empty() && cancel.empty()) return {};

  // A changed target retires the old token and its pending reply. Changing
  // labels on the same target invalidates open menus but keeps that reply.
  auto current = previous.controls;
  if (!current || previous.status != status || current->token != *token) {
    current = std::make_shared<Controls>();
    current->token = *token;
  }
  if (current->transition != transition || current->cancel != cancel) {
    current->transition = transition;
    current->cancel = cancel;
    ++current->revision;
  }
  return current;
}

std::vector<NotificationPlugin::TrayAction> NotificationPlugin::TrayActions() const {
  std::vector<TrayAction> items;
  const std::weak_ptr<flutter::MethodChannel<Value>> sender = channel_;
  for (const auto& [id, op] : operations_) {
    if (!op.controls || op.controls->pending) continue;
    const auto title = MenuText(op.title);
    if (title.empty()) continue;
    const std::weak_ptr<Controls> target = op.controls;
    const auto revision = op.controls->revision;
    auto add = [&](const char* action, const std::string& text) {
      const auto label = MenuText(text);
      if (label.empty()) return;
      auto invoke = [sender, target, job = id, action, revision]() {
        const auto channel = sender.lock();
        const auto controls = target.lock();
        if (!channel || !controls || controls->pending ||
            controls->revision != revision) return;
        auto args = std::make_unique<Value>(Map{
            {Value("id"), Value(job)}, {Value("action"), Value(action)},
            {Value("controlId"), Value(controls->token)}});
        // Only the shared owner can confirm a transition. On rejection the
        // same still-live control may retry. Acceptance consumes this token.
        const auto retry = [target]() {
          if (auto current = target.lock()) current->pending = false;
        };
        auto reply = std::make_unique<flutter::MethodResultFunctions<>>(
            [retry](const Value* result) {
              const auto* accepted = result ? std::get_if<bool>(result) : nullptr;
              if (!accepted || !*accepted) retry();
            },
            [retry](const std::string&, const std::string&, const Value*) { retry(); },
            retry);
        controls->pending = true;
        try {
          channel->InvokeMethod("onOperationAction", std::move(args), std::move(reply));
        } catch (...) {
          retry();
        }
      };
      items.push_back({label + L" — " + title, std::move(invoke)});
    };
    add(op.status == "running" ? "pause" : "resume", op.controls->transition);
    add("cancel", op.controls->cancel);
  }
  return items;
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
      auto& entry = operations_[*id];
      entry = OperationEntry{
          *status,
          *title,
          detail ? *detail : "",
          completed,
          total,
          indeterminate,
          ReadControls(*args, *status, entry),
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
      if (hwnd_ && is_error && operations_.empty()) {
        error_flash_ = true;
        SetTimer(hwnd_, kErrorFlashTimerId, kErrorFlashDelayMs, nullptr);
      }
      UpdateTaskbar();
      if (hwnd_ && notify_on_finish) {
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
  if (message == kTrayCallbackMessage && tray_added_) {
    const UINT event = LOWORD(lparam);
    const bool version4 = HIWORD(lparam) == kTrayIconId;
    if (!version4 && (HIWORD(lparam) != 0 || wparam != kTrayIconId)) return false;
    if (event == WM_CONTEXTMENU || (!version4 && event == WM_RBUTTONUP)) {
      POINT point{static_cast<SHORT>(LOWORD(wparam)), static_cast<SHORT>(HIWORD(wparam))};
      if (!version4 && !GetCursorPos(&point)) point = {-1, -1};
      try {
        ShowTrayMenu(hwnd_, point, TrayActions());
      } catch (...) {
        // A tray failure must not terminate the operation or the window.
      }
      return true;
    }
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
