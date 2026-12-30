#ifndef RUNNER_NOTIFICATION_PLUGIN_H_
#define RUNNER_NOTIFICATION_PLUGIN_H_

#include <windows.h>
#include <shobjidl.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace omnira {

// Bridges MethodChannel `dev.omnira.app/notifications` on Windows to native
// taskbar progress (`ITaskbarList3`) and Windows Action Center / system tray
// notifications (`Shell_NotifyIconW`).
class NotificationPlugin {
 public:
  NotificationPlugin(HWND hwnd, flutter::BinaryMessenger* messenger);
  ~NotificationPlugin();

  NotificationPlugin(const NotificationPlugin&) = delete;
  NotificationPlugin& operator=(const NotificationPlugin&) = delete;

  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) noexcept;

  // A popup pumps window messages. Its choices must remain safe after a
  // progress update, cancellation or destruction of the window.
  struct TrayAction {
    std::wstring label;
    std::function<void()> invoke;
  };
  std::vector<TrayAction> TrayActions() const;

 private:
  struct Controls {
    std::string token;
    std::string transition;
    std::string cancel;
    uint64_t revision = 0;
    bool pending = false;
  };

  struct OperationEntry {
    std::string status;
    std::string title;
    std::string detail;
    int64_t completed = 0;
    int64_t total = 0;
    bool indeterminate = true;
    std::shared_ptr<Controls> controls;
  };

  static std::shared_ptr<Controls> ReadControls(const flutter::EncodableMap& args,
                                                const std::string& status,
                                                const OperationEntry& previous);
  void HandleCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void EnsureTaskbar();
  void ReleaseTaskbar();
  void UpdateTaskbar();
  void EnsureTrayIcon(const std::wstring& tip);
  void RemoveTrayIcon();
  void ShowBalloon(const std::wstring& title, const std::wstring& body,
                   bool is_error);
  std::wstring BuildTooltip() const;

  HWND hwnd_ = nullptr;
  UINT taskbar_created_msg_ = 0;
  ITaskbarList3* taskbar_ = nullptr;
  HICON tray_icon_ = nullptr;
  bool tray_added_ = false;
  bool error_flash_ = false;
  std::map<std::string, OperationEntry> operations_;
  std::shared_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

}  // namespace omnira

#endif  // RUNNER_NOTIFICATION_PLUGIN_H_
