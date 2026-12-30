#include "vault_store.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <dpapi.h>
#include <shlobj.h>

#include <cstdint>
#include <cstring>
#include <fstream>
#include <vector>

namespace omnira {
namespace {
namespace fs = std::filesystem;

constexpr char kMagic[8] = {'N', 'R', 'V', 'A', 'U', 'L', 'T', '1'};
constexpr char kEntropy[] = "Omnira.Vault.v1";
constexpr size_t kMaxFileBytes = 4 * 1024 * 1024;
constexpr size_t kMaxEntries = 4096;
constexpr size_t kMaxKeyBytes = 512;
constexpr size_t kMaxValueBytes = 128 * 1024;

void WipeBytes(std::vector<uint8_t>& buffer) {
  if (!buffer.empty()) {
    SecureZeroMemory(buffer.data(), buffer.size());
    buffer.clear();
  }
}

void AppendU32(std::vector<uint8_t>& out, uint32_t value) {
  out.push_back(static_cast<uint8_t>(value & 0xffu));
  out.push_back(static_cast<uint8_t>((value >> 8) & 0xffu));
  out.push_back(static_cast<uint8_t>((value >> 16) & 0xffu));
  out.push_back(static_cast<uint8_t>((value >> 24) & 0xffu));
}

bool ReadU32(const uint8_t* data, size_t size, size_t* cursor, uint32_t* out) {
  if (*cursor + 4 > size) return false;
  const uint8_t* p = data + *cursor;
  *out = static_cast<uint32_t>(p[0]) |
         (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
  *cursor += 4;
  return true;
}

bool ValidKey(const std::string& key) {
  return !key.empty() && key.size() <= kMaxKeyBytes &&
         key.find('\0') == std::string::npos;
}

// Keep the spelling used by the existing vault. The Windows plugin normally
// supplies the bare key, but earlier clients could include the namespace.
std::optional<std::string> StoredKey(
    const std::map<std::string, std::string>& entries, const std::string& key) {
  constexpr char kProfile[] = "omnira.privacy.v1";
  constexpr char kScoped[] = "omnira_lock:omnira.privacy.v1";
  if (key != kProfile && key != kScoped) return key;
  std::optional<std::string> match;
  for (const auto& entry : entries) {
    const auto& name = entry.first;
    if (name == kProfile || name == kScoped) {
      if (match) return std::nullopt;
      match = name;
    } else if (name.starts_with("omnira_lock:") ||
               name.starts_with("omnira.privacy.")) {
      return std::nullopt;
    }
  }
  return match.value_or(key);
}

bool ValidValue(const std::string& value) {
  return value.size() <= kMaxValueBytes &&
         value.find('\0') == std::string::npos;
}

bool EncodeEntries(const std::map<std::string, std::string>& entries,
                   std::vector<uint8_t>* out) {
  if (entries.size() > kMaxEntries) return false;
  out->clear();
  AppendU32(*out, static_cast<uint32_t>(entries.size()));
  for (const auto& [key, value] : entries) {
    if (!ValidKey(key) || !ValidValue(value)) return false;
    AppendU32(*out, static_cast<uint32_t>(key.size()));
    out->insert(out->end(), key.begin(), key.end());
    AppendU32(*out, static_cast<uint32_t>(value.size()));
    out->insert(out->end(), value.begin(), value.end());
    if (out->size() > kMaxFileBytes) return false;
  }
  return true;
}

bool DecodeEntries(const uint8_t* data, size_t size,
                   std::map<std::string, std::string>* out) {
  out->clear();
  size_t cursor = 0;
  uint32_t count = 0;
  if (!ReadU32(data, size, &cursor, &count) || count > kMaxEntries) {
    return false;
  }
  for (uint32_t i = 0; i < count; ++i) {
    uint32_t key_len = 0;
    if (!ReadU32(data, size, &cursor, &key_len) || key_len == 0 ||
        key_len > kMaxKeyBytes || cursor + key_len > size) {
      return false;
    }
    std::string key(reinterpret_cast<const char*>(data + cursor), key_len);
    cursor += key_len;
    uint32_t val_len = 0;
    if (!ReadU32(data, size, &cursor, &val_len) || val_len > kMaxValueBytes ||
        cursor + val_len > size) {
      return false;
    }
    std::string value(reinterpret_cast<const char*>(data + cursor), val_len);
    cursor += val_len;
    if (!ValidKey(key) || !ValidValue(value)) return false;
    if (!out->emplace(std::move(key), std::move(value)).second) return false;
  }
  return cursor == size;
}

bool ProtectBytes(const std::vector<uint8_t>& plaintext,
                  std::vector<uint8_t>* ciphertext) {
  DATA_BLOB input{};
  input.cbData = static_cast<DWORD>(plaintext.size());
  input.pbData = const_cast<BYTE*>(plaintext.data());

  DATA_BLOB entropy{};
  entropy.cbData = static_cast<DWORD>(sizeof(kEntropy) - 1);
  entropy.pbData = reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy));

  DATA_BLOB output{};
  if (!CryptProtectData(&input, L"Omnira Vault", &entropy, nullptr, nullptr,
                        CRYPTPROTECT_UI_FORBIDDEN, &output)) {
    return false;
  }
  ciphertext->assign(output.pbData, output.pbData + output.cbData);
  SecureZeroMemory(output.pbData, output.cbData);
  LocalFree(output.pbData);
  return true;
}

bool UnprotectBytes(const uint8_t* data, size_t size,
                    std::vector<uint8_t>* plaintext) {
  DATA_BLOB input{};
  input.cbData = static_cast<DWORD>(size);
  input.pbData = const_cast<BYTE*>(data);

  DATA_BLOB entropy{};
  entropy.cbData = static_cast<DWORD>(sizeof(kEntropy) - 1);
  entropy.pbData = reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy));

  DATA_BLOB output{};
  if (!CryptUnprotectData(&input, nullptr, &entropy, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &output)) {
    return false;
  }
  plaintext->assign(output.pbData, output.pbData + output.cbData);
  SecureZeroMemory(output.pbData, output.cbData);
  LocalFree(output.pbData);
  return true;
}

bool WriteAtomicFile(const fs::path& file, const std::vector<uint8_t>& bytes) {
  std::error_code ec;
  if (file.has_parent_path()) {
    fs::create_directories(file.parent_path(), ec);
    if (ec) return false;
  }
  auto staging = file;
  staging += L"." + std::to_wstring(GetCurrentProcessId()) + L".tmp";
  const HANDLE handle =
      CreateFileW(staging.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                  FILE_ATTRIBUTE_NORMAL, nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;
  DWORD written = 0;
  const bool saved =
      WriteFile(handle, bytes.data(), static_cast<DWORD>(bytes.size()),
                &written, nullptr) &&
      written == bytes.size() && FlushFileBuffers(handle);
  CloseHandle(handle);
  if (saved && MoveFileExW(staging.c_str(), file.c_str(),
                           MOVEFILE_REPLACE_EXISTING |
                               MOVEFILE_WRITE_THROUGH)) {
    return true;
  }
  DeleteFileW(staging.c_str());
  return false;
}

}  // namespace

fs::path VaultStore::DefaultFile() {
  PWSTR local = nullptr;
  const auto result =
      SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local);
  fs::path folder;
  if (SUCCEEDED(result) && local) folder = local;
  CoTaskMemFree(local);
  if (folder.empty()) return {};
#ifdef _DEBUG
  return folder / L"dev.omnira" / L"Omnira Debug" / L"vault.dpapi";
#else
  return folder / L"dev.omnira" / L"Omnira" / L"vault.dpapi";
#endif
}

VaultStore::VaultStore(fs::path file) : file_(std::move(file)) {}

bool VaultStore::LoadLocked(std::map<std::string, std::string>* out) const {
  out->clear();
  if (file_.empty()) return false;
  std::error_code ec;
  if (!fs::exists(file_, ec)) {
    return !ec;
  }
  const auto file_size = fs::file_size(file_, ec);
  if (ec || file_size < sizeof(kMagic) || file_size > kMaxFileBytes) {
    return false;
  }
  std::ifstream input(file_, std::ios::binary);
  if (!input) return false;
  std::vector<uint8_t> raw(static_cast<size_t>(file_size));
  input.read(reinterpret_cast<char*>(raw.data()),
             static_cast<std::streamsize>(raw.size()));
  if (!input || input.gcount() != static_cast<std::streamsize>(raw.size())) {
    return false;
  }
  if (std::memcmp(raw.data(), kMagic, sizeof(kMagic)) != 0) {
    return false;
  }
  std::vector<uint8_t> plaintext;
  const bool ok =
      UnprotectBytes(raw.data() + sizeof(kMagic), raw.size() - sizeof(kMagic),
                     &plaintext) &&
      DecodeEntries(plaintext.data(), plaintext.size(), out);
  WipeBytes(plaintext);
  return ok;
}

bool VaultStore::SaveLocked(
    const std::map<std::string, std::string>& entries) const {
  if (file_.empty()) return false;
  if (entries.empty()) {
    std::error_code ec;
    fs::remove(file_, ec);
    return !ec;
  }
  std::vector<uint8_t> plaintext;
  if (!EncodeEntries(entries, &plaintext)) {
    WipeBytes(plaintext);
    return false;
  }
  std::vector<uint8_t> ciphertext;
  const bool protected_ok = ProtectBytes(plaintext, &ciphertext);
  WipeBytes(plaintext);
  if (!protected_ok) return false;

  std::vector<uint8_t> payload;
  payload.reserve(sizeof(kMagic) + ciphertext.size());
  payload.insert(payload.end(), kMagic, kMagic + sizeof(kMagic));
  payload.insert(payload.end(), ciphertext.begin(), ciphertext.end());
  return WriteAtomicFile(file_, payload);
}

bool VaultStore::Read(const std::string& key,
                      std::optional<std::string>* value) {
  value->reset();
  std::map<std::string, std::string> entries;
  if (!ValidKey(key) || !ReadAll(&entries)) return false;
  const auto stored = StoredKey(entries, key);
  if (!stored) return false;
  const auto it = entries.find(*stored);
  if (it != entries.end()) *value = std::move(it->second);
  return true;
}

bool VaultStore::ContainsKey(const std::string& key, bool* present) {
  std::optional<std::string> value;
  if (!Read(key, &value)) return false;
  *present = value.has_value();
  return true;
}

bool VaultStore::ReadAll(std::map<std::string, std::string>* entries) {
  std::lock_guard lock(mutex_);
  if (LoadLocked(entries)) return true;
  entries->clear();
  return false;
}

bool VaultStore::Write(const std::string& key, const std::string& value) {
  if (!ValidKey(key) || !ValidValue(value)) return false;
  std::lock_guard lock(mutex_);
  std::map<std::string, std::string> entries;
  if (!LoadLocked(&entries)) return false;
  const auto stored = StoredKey(entries, key);
  if (!stored) return false;
  entries[*stored] = value;
  return SaveLocked(entries);
}

bool VaultStore::Delete(const std::string& key) {
  if (!ValidKey(key)) return false;
  std::lock_guard lock(mutex_);
  std::map<std::string, std::string> entries;
  if (!LoadLocked(&entries)) return false;
  const auto stored = StoredKey(entries, key);
  if (!stored) return false;
  if (entries.erase(*stored) == 0) return true;
  return SaveLocked(entries);
}

bool VaultStore::DeleteAll() {
  std::lock_guard lock(mutex_);
  return SaveLocked({});
}

}  // namespace omnira
