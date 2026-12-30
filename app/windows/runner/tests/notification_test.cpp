#include "../notification_plugin.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <cassert>
#include <iostream>
#include <utility>

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
constexpr char kChannel[] = "dev.omnira.app/notifications";
const auto& codec = flutter::StandardMethodCodec::GetInstance();

// No window or shell notification. Exercise both directions of the real codec.
class Messenger : public flutter::BinaryMessenger {
 public:
  void SetMessageHandler(const std::string& name,
                         flutter::BinaryMessageHandler handler) override {
    assert(name == kChannel);
    incoming = std::move(handler);
  }

  void Send(const std::string& name, const uint8_t* data, size_t size,
            flutter::BinaryReply reply) const override {
    const auto call = codec.DecodeMethodCall(data, size);
    assert(name == kChannel && call && call->method_name() == "onOperationAction");
    assert(reply && !pending && call->arguments());
    action = std::get<Map>(*call->arguments());
    assert(action.size() == 3);
    pending = std::move(reply);
    ++sent;
  }

  void Report(const char* method, Map args = {}) {
    const auto data = codec.EncodeMethodCall(
        flutter::MethodCall<>(method, std::make_unique<Value>(std::move(args))));
    bool handled = false;
    incoming(data->data(), data->size(), [&](const uint8_t* bytes, size_t size) {
      flutter::MethodResultFunctions<> response(
          [&](const Value* result) { handled = result && std::get<bool>(*result); },
          nullptr, nullptr);
      assert(codec.DecodeAndProcessResponseEnvelope(bytes, size, &response));
    });
    assert(handled);
  }

  void Reply(bool accepted) {
    const Value result(accepted);
    const auto bytes = codec.EncodeSuccessEnvelope(&result);
    std::exchange(pending, {})(bytes->data(), bytes->size());
  }

  flutter::BinaryMessageHandler incoming;
  mutable Map action;
  mutable flutter::BinaryReply pending;
  mutable int sent = 0;
};

Map Notice(const char* id, const char* token, const char* status) {
  return {{Value("id"), Value(id)}, {Value("controlId"), Value(token)},
          {Value("title"), Value("Load & save")}, {Value("status"), Value(status)},
          {Value("actions"), Value(Map{{Value("pause"), Value("Pausar")},
                                       {Value("resume"), Value("Continuar")},
                                       {Value("cancel"), Value("Cancelar")},
                                       {Value("unknown"), Value("Other")}})}};
}
}  // namespace

int main() {
  _set_abort_behavior(0, _WRITE_ABORT_MSG | _CALL_REPORTFAULT);
  SetErrorMode(SEM_NOGPFAULTERRORBOX);
  constexpr char show[] = "showOperationNotification";
  Messenger host;
  {
    omnira::NotificationPlugin plugin(nullptr, &host);
    auto notice = Notice("downloads", "token-1", "running");
    auto plain = notice;
    plain.erase(Value("controlId"));
    host.Report(show, plain);
    assert(plugin.TrayActions().empty());
    plain = notice;
    plain.erase(Value("actions"));
    host.Report(show, plain);
    assert(plugin.TrayActions().empty());
    host.Report(show, Notice("downloads", " ", "running"));
    assert(plugin.TrayActions().empty());
    plain[Value("actions")] = Value(Map{{Value("pause"), Value(true)},
                                         {Value("resume"), Value("Continuar")},
                                         {Value("cancel"), Value("\n ")}});
    host.Report(show, plain);
    assert(plugin.TrayActions().empty());
    host.Report(show, notice);
    auto revoked = plugin.TrayActions();
    host.Report(show, plain);
    revoked[1].invoke();
    assert(host.sent == 0 && plugin.TrayActions().empty());
    host.Report(show, notice);
    auto menu = plugin.TrayActions();
    assert(menu.size() == 2);
    assert(menu[0].label.find(L"Pausar") != std::wstring::npos);
    assert(menu[0].label.find(L"Load && save") != std::wstring::npos);
    assert(menu[0].label.find(L"token-1") == std::wstring::npos);
    assert(menu[1].label.find(L"Cancelar") != std::wstring::npos);

    // A progress-only report keeps the same selection and pending request.
    notice[Value("completed")] = Value(4);
    host.Report(show, notice);
    menu[0].invoke();
    host.Report(show, notice);
    menu[1].invoke();
    assert(host.sent == 1 && plugin.TrayActions().empty());
    auto translated = notice;
    translated[Value("actions")] = Value(Map{{Value("pause"), Value("Pause")}});
    host.Report(show, translated);
    assert(plugin.TrayActions().empty());
    assert(host.action.at(Value("id")) == Value("downloads"));
    assert(host.action.at(Value("controlId")) == Value("token-1"));
    assert(host.action.at(Value("action")) == Value("pause"));
    host.Reply(false);
    assert(plugin.TrayActions().size() == 1);
    menu[1].invoke();  // Cancel was withdrawn while waiting for the reply.
    assert(host.sent == 1);

    // A different target can replace the same operation while the menu is up.
    host.Report(show, Notice("downloads", "token-2", "running"));
    menu[0].invoke();
    assert(host.sent == 1);
    menu = plugin.TrayActions();
    menu[0].invoke();
    host.Report(show, Notice("downloads", "token-3", "paused"));
    host.Reply(true);
    menu[1].invoke();
    assert(host.sent == 2);
    auto paused = plugin.TrayActions();
    assert(paused.size() == 2 && paused[0].label.find(L"Continuar") != std::wstring::npos);
    paused[0].invoke();
    assert(host.action.at(Value("action")) == Value("resume"));
    assert(host.action.at(Value("controlId")) == Value("token-3"));
    host.Reply(true);
    host.Report(show, Notice("downloads", "token-3", "paused"));
    paused[0].invoke();
    assert(host.sent == 3 && plugin.TrayActions().empty());

    auto other = Notice("library_update", "token-4", "running");
    other[Value("actions")] = Value(Map{{Value("cancel"), Value("Cancelar")}});
    host.Report(show, other);
    host.Report(show, notice);
    auto both = plugin.TrayActions();
    assert(both.size() == 3);
    host.Report("clearOperationNotification", {{Value("id"), Value("downloads")}});
    host.Report(show, notice);
    both[0].invoke();
    assert(host.sent == 3);
    both[2].invoke();
    assert(host.action.at(Value("id")) == Value("library_update"));
    assert(host.action.at(Value("action")) == Value("cancel"));
    auto before_clear = plugin.TrayActions();
    host.Report("clearAllOperationNotifications");
    before_clear[0].invoke();
    host.Reply(false);
    assert(host.sent == 4 && plugin.TrayActions().empty());

    for (const char* status : {"completed", "failed", "cancelled"}) {
      host.Report(show, notice);
      menu = plugin.TrayActions();
      host.Report(show, Notice("downloads", "token-1", status));
      menu[1].invoke();
      assert(host.sent == 4 && plugin.TrayActions().empty());
    }
    auto arabic = Notice("downloads", "token-5", "running");
    arabic[Value("actions")] = Value(Map{{Value("pause"), Value("إيقاف مؤقت")}});
    host.Report(show, arabic);
    auto action = plugin.TrayActions();
    assert(action.size() == 1 && action[0].label.find(L"إيقاف مؤقت") == 0);
    action[0].invoke();
    std::exchange(host.pending, {})(nullptr, 0);  // Missing Dart handler.
    assert(plugin.TrayActions().size() == 1);
    plugin.TrayActions()[0].invoke();
  }
  assert(!host.incoming && host.sent == 6);
  host.Reply(false);  // A late response after engine teardown must be harmless.
  std::cout << "Windows notification actions passed.\n";
}
