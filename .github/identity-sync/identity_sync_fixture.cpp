#include <Windows.h>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <nlohmann/json.hpp>
#include "common/credential_cache.h"
#include "common/server_identity_store.h"
#include "private_file.h"
#include "shared_identity.h"
#include "unattended_config.h"
#include "thumbnail.h"

namespace {
using Json = nlohmann::json;
using Cache = crossdesk::credential_cache::CacheV3;
using Store = crossdesk::ServerIdentityStore;
namespace fs = std::filesystem;
constexpr char kA[] = "server-a.invalid:9099";
constexpr char kB[] = "server-b.invalid:9099";
constexpr char kA1[] = "123456789@aaaa11";
constexpr char kA2[] = "123456789@aaaa22";
constexpr char kB1[] = "987654321@bbbb11";
constexpr char kPublic[] = "111222333@public";
constexpr char kConfig[] = "[Settings]\nenable_self_hosted=true\nsignal_server_host=server-b.invalid\nsignal_server_port=9099\n";
void Check(bool ok, const std::string& message) {
  if (!ok) throw std::runtime_error(message);
}
std::string Env(const char* name) {
  const char* value = std::getenv(name);
  return value ? value : "";
}
std::string Read(const fs::path& path) {
  std::ifstream file(path, std::ios::binary);
  Check(bool(file), "Cannot read fixture file");
  return {std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>()};
}
void Report(const fs::path& state, const std::string& phase, const Json& data) {
  std::ofstream output(state / (phase + "-result.json"));
  Check(bool(output), "Cannot write fixture report");
  output << data.dump(2) << '\n';
}
void WriteCache(const fs::path& path, Cache cache) {
  cache.checksum = crossdesk::credential_cache::Checksum(&cache, offsetof(Cache, checksum));
  crossdesk::private_file::Write(path, {reinterpret_cast<const char*>(&cache), sizeof(cache)});
}
Cache ReadCache(const fs::path& path) {
  const auto bytes = crossdesk::private_file::Read(path);
  Check(bytes.size() == sizeof(Cache), "Wrong cache length");
  Cache cache{};
  std::memcpy(&cache, bytes.data(), sizeof(cache));
  Check(crossdesk::credential_cache::Valid(cache), "Invalid cache checksum");
  return cache;
}
Store ReadStore(const fs::path& cache) {
  return Store(Json::parse(crossdesk::private_file::Read(cache / Store::kFile)));
}
void WriteMachine(const std::string& value) {
  const auto root = crossdesk::UnattendedDataPath();
  Check(crossdesk::unattended_detail::WritePrivateMachineFile(root, root / "shared-identity.json", value), "Cannot write machine snapshot");
}
void WriteHistory(const fs::path& cache, Cache& data) {
  for (const auto& name : {"history-a", "history-b"}) {
    crossdesk::Thumbnail history((cache / name).string(), data.base.key, data.base.iv);
    Check(history.SaveToThumbnail(nullptr, 0, 0, "555666777", name,
        std::string(name) == "history-a" ? "abcdef" : "fedcba") == 0,
        "Cannot save fixture history through Thumbnail");
  }
}
void CheckHistory(const fs::path& cache, Cache& data) {
  for (const auto& name : {"history-a", "history-b", "history-a"}) {
    crossdesk::Thumbnail history((cache / name).string(), data.base.key, data.base.iv);
    std::vector<std::pair<std::string, crossdesk::Thumbnail::RecentConnection>> rows;
    Check(history.LoadThumbnail(rows) == 0 && rows.size() == 1,
          "Cannot reopen fixture history");
    const auto& record = rows.front().second;
    Check(record.remote_id == "555666777" && record.remote_host_name == name &&
          record.remember_password && record.password ==
          (std::string(name) == "history-a" ? "abcdef" : "fedcba"),
          "History metadata or decrypted password changed");
  }
}
void RequireFreshMachine() {
  Check(!fs::exists(crossdesk::UnattendedDataPath()), "Existing machine profile; refuse to modify it");
  SC_HANDLE manager = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
  Check(manager != nullptr, "Cannot inspect service registration");
  SC_HANDLE service = OpenServiceW(manager, L"CrossDeskService", SERVICE_QUERY_STATUS);
  const DWORD error = service ? ERROR_SUCCESS : GetLastError();
  if (service) CloseServiceHandle(service);
  CloseServiceHandle(manager);
  Check(error == ERROR_SERVICE_DOES_NOT_EXIST, "Existing service or uncertain registration; refuse test");
  HKEY key = nullptr;
  const LONG result = RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\CrossDesk\\Unattended", 0, KEY_QUERY_VALUE | KEY_WOW64_64KEY, &key);
  if (key) RegCloseKey(key);
  Check(result == ERROR_FILE_NOT_FOUND, "Existing registry configuration; refuse test");
}
void Seed(const fs::path& state) {
  Check(crossdesk::IsAdministratorProcess() && !crossdesk::IsLocalSystemProcess(), "Seed requires real administrator token");
  RequireFreshMachine();
  Check(!fs::exists(state), "Existing fixture directory; preserve it");
  fs::create_directory(state);
  Report(state, "owner", {{"run_id", Env("GITHUB_RUN_ID")}, {"machine_root", crossdesk::UnattendedDataPath().u8string()}});
  const auto cache = state / "user";
  const auto trusted = cache / "trusted-devices";
  crossdesk::private_file::EnsureDirectory(cache);
  crossdesk::private_file::EnsureDirectory(trusted);
  Cache data{};
  data.magic = crossdesk::credential_cache::kMagic;
  data.version = crossdesk::credential_cache::kVersion;
  std::memcpy(data.base.client_id_with_password, kPublic, sizeof(kPublic));
  std::memcpy(data.base.self_hosted_id, kA1, sizeof(kA1));
  std::memset(data.base.key, 0x31, sizeof(data.base.key));
  std::memset(data.base.iv, 0x32, sizeof(data.base.iv));
  WriteCache(cache / "secure_cache_v3.enc", data);
  WriteHistory(cache, data);
  CheckHistory(cache, data);
  Store store;
  store.Put(kA, kA1);
  store.Put(kB, kB1);
  crossdesk::private_file::Write(cache / Store::kFile, store.Data().dump());
  crossdesk::private_file::Write(trusted / "identity.json", Json{{"version", 1}, {"trust_private_key", std::string(64, '1')}}.dump());
  crossdesk::private_file::Write(trusted / "devices.json", Json{{"version", 2}, {"devices", Json::array()}}.dump());
  std::string error;
  Check(crossdesk::SharedHostIdentity::Prepare(cache, trusted, kConfig, error), error);
  Report(state, "seed", {{"passed", true}, {"system", false}});
}
void Host(const fs::path& state) {
  Check(crossdesk::IsLocalSystemProcess(), "Host phase requires actual LocalSystem token");
  std::string error;
  auto host = crossdesk::SharedHostIdentity::AcquireHost(error);
  Check(bool(host), error);
  const auto cache = host->CachePath();
  auto store = ReadStore(cache);
  Check(store.Get(kA) == kA1 && store.Get(kB) == kB1, "Initial per-server identity import failed");
  Check(std::string(ReadCache(cache / "secure_cache_v3.enc").base.self_hosted_id) == kA1, "Expected deliberately stale legacy slot");
  auto second = crossdesk::SharedHostIdentity::AcquireHost(error);
  Check(!second, "Second host must not acquire the machine lease");
  store.Put(kA, kA2);
  crossdesk::private_file::Write(cache / Store::kFile, store.Data().dump());
  Check(host->Publish(kConfig, error), error);
  host.reset();
  host = crossdesk::SharedHostIdentity::AcquireHost(error);
  Check(bool(host), error);
  Check(ReadStore(cache).Get(kA) == kA2 && ReadStore(cache).Get(kB) == kB1, "Machine roundtrip overwrote scoped identity");
  host.reset();
  const auto snapshotPath = crossdesk::UnattendedDataPath() / "shared-identity.json";
  const auto validSnapshot = Read(snapshotPath);
  const auto preservedStore = crossdesk::private_file::Read(cache / Store::kFile);
  auto broken = Json::parse(validSnapshot);
  broken["server_identities"]["version"] = 99;
  WriteMachine(broken.dump());
  host = crossdesk::SharedHostIdentity::AcquireHost(error);
  Check(!host && crossdesk::private_file::Read(cache / Store::kFile) == preservedStore, "Corrupt snapshot replaced host identity table");
  auto legacy = Json::parse(validSnapshot);
  legacy.erase("server_identities");
  WriteMachine(legacy.dump());
  host = crossdesk::SharedHostIdentity::AcquireHost(error);
  Check(bool(host), error);
  store = ReadStore(cache);
  Check(store.Get(kA).empty() && store.Get(kB).empty() && store.Data().at("unscoped_identity") == kA1, "Legacy snapshot silently attributed an identity");
  Check(store.RequiresLegacyConfirmation(kA) && store.RequiresLegacyConfirmation(kB), "Legacy host must wait before connecting");
  store.ChooseLegacy(kA, true);
  crossdesk::private_file::Write(cache / Store::kFile, store.Data().dump());
  Check(host->Publish(kConfig, error), error);
  host.reset();
  host = crossdesk::SharedHostIdentity::AcquireHost(error);
  Check(bool(host), error);
  store = ReadStore(cache);
  Check(store.LoginIdentity(kA) == kA1 && store.Get(kA).empty() && store.RequiresLegacyConfirmation(kB), "Consent metadata did not survive SYSTEM snapshot roundtrip");
  store.Put(kA, kA2);
  store.Put(kB, kB1);
  crossdesk::private_file::Write(cache / Store::kFile, store.Data().dump());
  Check(host->Publish(kConfig, error), error);
  Report(state, "host", {{"passed", true}, {"system", true}, {"exclusive_lease", true}, {"scoped_roundtrip", true}, {"corrupt_snapshot_kept_store", true}, {"legacy_unscoped_preserved", true}});
}
void Frontend(const fs::path& state) {
  Check(crossdesk::IsAdministratorProcess() && !crossdesk::IsLocalSystemProcess(), "Frontend phase requires real administrator token");
  DWORD session = 0;
  Check(ProcessIdToSessionId(GetCurrentProcessId(), &session) && session != 0, "No interactive administrator session; frontend import remains unverified");
  const auto before = Read(crossdesk::UnattendedDataPath() / "shared-identity.json");
  std::string error;
  bool retryable = false;
  auto gui = crossdesk::SharedHostIdentity::AttachGui(state / "user", state / "user/trusted-devices", true, error, retryable);
  Check(bool(gui), error);
  const auto store = ReadStore(state / "user");
  Check(store.Get(kA) == kA2 && store.Get(kB) == kB1 && store.Data().at("unscoped_identity") == kA1, "Frontend imported wrong server identities");
  Check(store.Data().at("legacy_server") == kA, "Confirmed legacy issuer was not imported by frontend");
  auto cache = ReadCache(state / "user/secure_cache_v3.enc");
  for (auto byte : cache.base.key) Check(byte == 0x31, "User history key changed");
  for (auto byte : cache.base.iv) Check(byte == 0x32, "User history IV changed");
  Check(std::string(cache.base.client_id_with_password) == kPublic, "Public identity changed");
  CheckHistory(state / "user", cache);
  Check(!gui->Publish(kConfig, error), "Frontend must not publish without host lease");
  Check(Read(crossdesk::UnattendedDataPath() / "shared-identity.json") == before, "Stale frontend overwrote machine snapshot");
  Report(state, "frontend", {{"passed", true}, {"system", false}, {"session", session}, {"identities_imported", true}, {"history_keys_preserved", true}, {"history_passwords_decrypted", true}, {"stale_publish_rejected", true}});
}
}
int main(int argc, char** argv) {
  try {
    // Never mutate a developer's ProgramData or registry, even if run elevated.
    Check(Env("GITHUB_ACTIONS") == "true" && Env("RUNNER_ENVIRONMENT") == "github-hosted" && Env("CROSSDESK_IDENTITY_SYNC_CI") == "isolated-406-v1", "Execution allowed only on an explicitly marked GitHub-hosted disposable runner");
    Check(argc == 2, "Expected seed, host, frontend or cleanup phase");
    const fs::path workspace = fs::weakly_canonical(Env("GITHUB_WORKSPACE"));
    Check(!workspace.empty() && !Env("GITHUB_RUN_ID").empty(), "Missing runner identity");
    const auto state = workspace / ".identity-sync-fixture";
    const std::string phase = argv[1];
    if (phase == "seed") Seed(state);
    else {
      const auto owner = Json::parse(Read(state / "owner-result.json"));
      Check(owner.at("run_id") == Env("GITHUB_RUN_ID") && owner.at("machine_root") == crossdesk::UnattendedDataPath().u8string(), "Fixture ownership does not match this run");
      if (phase == "host") Host(state);
      else if (phase == "frontend") Frontend(state);
      else if (phase == "cleanup") Check(crossdesk::unattended_detail::RemovePrivateDirectory(crossdesk::UnattendedDataPath()) == ERROR_SUCCESS, "Cannot remove owned fixture machine root");
      else throw std::runtime_error("Unknown phase");
    }
    std::cout << phase << " passed\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
