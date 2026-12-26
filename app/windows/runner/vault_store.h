#ifndef RUNNER_VAULT_STORE_H_
#define RUNNER_VAULT_STORE_H_

#include <filesystem>
#include <map>
#include <mutex>
#include <optional>
#include <string>

namespace nextreader {

// Local-user Windows DPAPI (CryptProtectData/CryptUnprotectData) encrypted
// key-value vault. Uses only standard Win32 crypt32/shell32 APIs (no ATL).
class VaultStore {
 public:
  static std::filesystem::path DefaultFile();

  explicit VaultStore(std::filesystem::path file = DefaultFile());

  // A missing file or key is a successful empty read. Failed reads must
  // reach the caller as errors so a damaged vault never disables a lock.
  bool Read(const std::string& key, std::optional<std::string>* value);
  bool ContainsKey(const std::string& key, bool* present);
  bool ReadAll(std::map<std::string, std::string>* entries);
  bool Write(const std::string& key, const std::string& value);
  bool Delete(const std::string& key);
  bool DeleteAll();

 private:
  bool LoadLocked(std::map<std::string, std::string>* out) const;
  bool SaveLocked(const std::map<std::string, std::string>& entries) const;

  std::filesystem::path file_;
  mutable std::mutex mutex_;
};

}  // namespace nextreader

#endif  // RUNNER_VAULT_STORE_H_
