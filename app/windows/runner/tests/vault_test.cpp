#include "vault_store.h"

#include <windows.h>

#include <cassert>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace {

bool ContainsSubstr(const std::vector<uint8_t>& haystack,
                    const std::string& needle) {
  if (needle.empty() || haystack.size() < needle.size()) return false;
  for (size_t i = 0; i + needle.size() <= haystack.size(); ++i) {
    if (std::memcmp(haystack.data() + i, needle.data(), needle.size()) == 0) {
      return true;
    }
  }
  return false;
}

std::vector<uint8_t> ReadRawFile(const fs::path& file) {
  std::ifstream input(file, std::ios::binary);
  assert(input.good());
  return std::vector<uint8_t>(std::istreambuf_iterator<char>(input),
                              std::istreambuf_iterator<char>());
}

}  // namespace

int main() {
  const fs::path temp_dir =
      fs::temp_directory_path() /
      (L"omnira-vault-test-" + std::to_wstring(GetCurrentProcessId()));
  std::error_code ec;
  fs::remove_all(temp_dir, ec);
  fs::create_directories(temp_dir, ec);
  assert(!ec);

  const fs::path vault_file = temp_dir / L"vault.dpapi";
  std::optional<std::string> value;
  const std::string profile = "omnira.privacy.v1";
  const std::string scoped = "omnira_lock:" + profile;
  bool present = true;
  std::map<std::string, std::string> entries;

  {
    omnira::VaultStore store(vault_file);
    assert(store.Read("missing", &value) && !value);
    assert(store.ContainsKey("missing", &present) && !present);
    assert(store.ReadAll(&entries) && entries.empty());

    const std::string secret = "argon2id$v=19$super-secret-pin-hash";
    const std::string utf8_val = "رمز-عبور-فارسی-🔑";
    assert(store.Write("omnira_lock:pin", secret));
    assert(store.Write("omnira_tracking:anilist", utf8_val));
    assert(store.ContainsKey("omnira_lock:pin", &present) && present);
    assert(store.Read("omnira_lock:pin", &value) && value == secret);
    assert(store.Read("omnira_tracking:anilist", &value) && value == utf8_val);

    // Verify ciphertext opacity on disk (DPAPI encrypted, no plaintext leaks).
    const auto raw = ReadRawFile(vault_file);
    assert(raw.size() > 8);
    assert(std::string(raw.begin(), raw.begin() + 8) == "NRVAULT1");
    assert(!ContainsSubstr(raw, "super-secret-pin-hash"));
    assert(!ContainsSubstr(raw, "omnira_lock:pin"));

    // An unknown lock entry must not look like a fresh privacy profile.
    assert(!store.Read(profile, &value) && !value);
    assert(!store.Write(profile, "replacement"));
    assert(!store.Delete(profile));
    assert(ReadRawFile(vault_file) == raw);
  }

  // Reopen fresh instance to verify persistence across restarts.
  {
    omnira::VaultStore reopened(vault_file);
    assert(reopened.Read("omnira_lock:pin", &value) &&
           value == "argon2id$v=19$super-secret-pin-hash");
    assert(reopened.ReadAll(&entries) && entries.size() == 2);

    // Overwrite and delete.
    assert(reopened.Write("omnira_lock:pin", "updated-secret"));
    assert(reopened.Read("omnira_lock:pin", &value) && value == "updated-secret");
    assert(reopened.Delete("omnira_lock:pin"));
    assert(reopened.Read("omnira_lock:pin", &value) && !value);
    assert(reopened.ContainsKey("omnira_lock:pin", &present) && !present);
    assert(reopened.ReadAll(&entries) && entries.size() == 1);

    // Clear removes file on disk.
    assert(reopened.DeleteAll());
    assert(!fs::exists(vault_file));
  }

  // The app asks for the bare key even when the vault contains a scoped one.
  {
    omnira::VaultStore store(vault_file);
    assert(store.Write(scoped, "original"));
    assert(store.Write("omnira_tracking:anilist", "retained"));
    omnira::VaultStore reopened(vault_file);
    assert(reopened.ContainsKey(profile, &present) && present);
    assert(reopened.Read(profile, &value) && value == "original");
    assert(reopened.Write(profile, "changed"));
    assert(reopened.ReadAll(&entries) && entries.size() == 2);
    assert(entries.at(scoped) == "changed" && !entries.contains(profile));
    assert(reopened.Delete(profile));
    assert(reopened.Read(scoped, &value) && !value);
    assert(reopened.Write(profile, "new"));
    assert(reopened.Read(scoped, &value) && value == "new");
    assert(reopened.ReadAll(&entries) && entries.size() == 2);
    assert(entries.at(profile) == "new" && !entries.contains(scoped));
    assert(entries.at("omnira_tracking:anilist") == "retained");
    assert(reopened.DeleteAll());
  }

  // An unreadable vault must not look like a new profile with no lock.
  for (const char* contents : {"", "NRVAULT1not-valid-dpapi-ciphertext"}) {
    std::ofstream corrupt(vault_file, std::ios::binary);
    corrupt << contents;
    corrupt.close();
    const auto before = ReadRawFile(vault_file);
    omnira::VaultStore store(vault_file);
    assert(!store.Read("omnira_lock:pin", &value));
    assert(!store.ContainsKey("omnira_lock:pin", &present));
    assert(!store.ReadAll(&entries));
    assert(entries.empty());
    assert(!store.Write("any", "value"));
    assert(ReadRawFile(vault_file) == before);
  }

  fs::remove_all(temp_dir, ec);
  std::cout << "vault_test passed\n";
  return 0;
}
