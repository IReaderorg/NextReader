#include "vault_plugin.h"

#include <flutter/standard_method_codec.h>

#include <string>
#include <utility>

namespace nextreader {
namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
constexpr char kReadError[] = "Failed to read Windows DPAPI vault.";

const std::string* FindString(const Map& map, const char* key) {
  const auto it = map.find(Value(key));
  if (it == map.end()) return nullptr;
  return std::get_if<std::string>(&it->second);
}

std::string ScopedKey(const Map& args, const std::string& key) {
  const auto* ns = FindString(args, "namespace");
  if (!ns || ns->empty()) return key;
  return *ns + ":" + key;
}

}  // namespace

VaultPlugin::VaultPlugin(flutter::BinaryMessenger* messenger,
                         std::filesystem::path file)
    : store_(std::move(file)),
      channel_(std::make_unique<flutter::MethodChannel<Value>>(
          messenger, "dev.nextreader.app/vault",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
        HandleCall(call, std::move(result));
      });
}

VaultPlugin::~VaultPlugin() {
  if (channel_) channel_->SetMethodCallHandler(nullptr);
}

void VaultPlugin::HandleCall(
    const flutter::MethodCall<Value>& call,
    std::unique_ptr<flutter::MethodResult<Value>> result) try {
  const auto& method = call.method_name();
  const auto* args = call.arguments() ? std::get_if<Map>(call.arguments())
                                      : nullptr;

  if (method == "read") {
    const auto* key = args ? FindString(*args, "key") : nullptr;
    if (!key || key->empty()) {
      result->Error("argument", "Missing vault key.");
      return;
    }
    std::optional<std::string> value;
    if (!store_.Read(ScopedKey(*args, *key), &value)) {
      result->Error("vault_io", kReadError);
    } else if (value.has_value()) {
      result->Success(Value(*value));
    } else {
      result->Success();
    }
    return;
  }

  if (method == "write") {
    const auto* key = args ? FindString(*args, "key") : nullptr;
    const auto* value = args ? FindString(*args, "value") : nullptr;
    if (!key || key->empty() || !value) {
      result->Error("argument", "Missing vault key or value.");
      return;
    }
    if (!store_.Write(ScopedKey(*args, *key), *value)) {
      result->Error("vault_io", "Failed to save secret to Windows DPAPI vault.");
      return;
    }
    result->Success();
    return;
  }

  if (method == "delete") {
    const auto* key = args ? FindString(*args, "key") : nullptr;
    if (!key || key->empty()) {
      result->Error("argument", "Missing vault key.");
      return;
    }
    if (!store_.Delete(ScopedKey(*args, *key))) {
      result->Error("vault_io",
                    "Failed to delete secret from Windows DPAPI vault.");
      return;
    }
    result->Success();
    return;
  }

  if (method == "containsKey") {
    const auto* key = args ? FindString(*args, "key") : nullptr;
    if (!key || key->empty()) {
      result->Error("argument", "Missing vault key.");
      return;
    }
    bool present = false;
    if (!store_.ContainsKey(ScopedKey(*args, *key), &present)) {
      result->Error("vault_io", kReadError);
      return;
    }
    result->Success(Value(present));
    return;
  }

  if (method == "readAll") {
    const auto* ns = args ? FindString(*args, "namespace") : nullptr;
    const std::string prefix = (ns && !ns->empty()) ? (*ns + ":") : "";
    std::map<std::string, std::string> entries;
    if (!store_.ReadAll(&entries)) {
      result->Error("vault_io", kReadError);
      return;
    }
    Map out;
    for (const auto& [k, v] : entries) {
      if (prefix.empty()) {
        out.emplace(Value(k), Value(v));
      } else if (k.size() > prefix.size() &&
                 k.compare(0, prefix.size(), prefix) == 0) {
        out.emplace(Value(k.substr(prefix.size())), Value(v));
      }
    }
    result->Success(Value(std::move(out)));
    return;
  }

  if (method == "deleteAll") {
    const auto* ns = args ? FindString(*args, "namespace") : nullptr;
    if (!ns || ns->empty()) {
      if (!store_.DeleteAll()) {
        result->Error("vault_io", "Failed to clear Windows DPAPI vault.");
        return;
      }
      result->Success();
      return;
    }
    const std::string prefix = *ns + ":";
    std::map<std::string, std::string> entries;
    if (!store_.ReadAll(&entries)) {
      result->Error("vault_io", kReadError);
      return;
    }
    for (const auto& [k, _] : entries) {
      if (k.size() > prefix.size() &&
          k.compare(0, prefix.size(), prefix) == 0) {
        if (!store_.Delete(k)) {
          result->Error("vault_io", "Failed to clear vault namespace.");
          return;
        }
      }
    }
    result->Success();
    return;
  }

  result->NotImplemented();
} catch (...) {
  result->Error("vault_io", "Failed to access Windows DPAPI vault.");
}

}  // namespace nextreader
