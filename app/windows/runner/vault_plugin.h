#ifndef RUNNER_VAULT_PLUGIN_H_
#define RUNNER_VAULT_PLUGIN_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <filesystem>
#include <memory>

#include "vault_store.h"

namespace nextreader {

// Exposes the native Windows DPAPI vault over MethodChannel
// `dev.nextreader.app/vault` without requiring Visual Studio C++ ATL.
class VaultPlugin {
 public:
  explicit VaultPlugin(flutter::BinaryMessenger* messenger,
                       std::filesystem::path file = VaultStore::DefaultFile());
  ~VaultPlugin();

 private:
  void HandleCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  VaultStore store_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

}  // namespace nextreader

#endif  // RUNNER_VAULT_PLUGIN_H_
