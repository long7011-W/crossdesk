#include <Windows.h>
#include <shlobj.h>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <nlohmann/json.hpp>
#include "common/credential_cache.h"
#include "common/server_identity_store.h"
#include "private_file.h"
#include "shared_identity.h"
#include "unattended_config.h"
namespace fs = std::filesystem;
using Json = nlohmann::json;
void Check(bool ok, const std::string& text) { if (!ok) throw std::runtime_error(text); }
std::string Env(const char* key) { const auto value = std::getenv(key); return value ? value : ""; }
std::string Read(const fs::path& path) { std::ifstream input(path, std::ios::binary); Check(bool(input), "Cannot read fixture data"); return {std::istreambuf_iterator<char>(input), {}}; }
std::string Config(int port) {
  Check(port == 0 || port == 19406 || port == 19407, "Unexpected test port");
  return "[Settings]\nshared_identity_config_version=1\nenable_self_hosted=" + std::string(port ? "true" : "false") + "\nsignal_server_host=127.0.0.1\nsignal_server_port=" + std::to_string(port ? port : 19406) + "\nenable_privacy_screen=false\nsave_remote_previews=false\nenable_ip_direct=false\nip_direct_only=false\n";
}
int main(int argc, char** argv) try {
  Check(Env("GITHUB_ACTIONS") == "true" && Env("RUNNER_ENVIRONMENT") == "github-hosted" &&
        Env("CROSSDESK_SERVICE_E2E") == "isolated-406-v1", "Disposable hosted CI only");
  Check(argc >= 2 && !Env("GITHUB_RUN_ID").empty(), "Missing fixture phase");
  const fs::path workspace = fs::canonical(Env("GITHUB_WORKSPACE"));
  const auto state = workspace / ".service-406-fixture";
  const auto owner = state / "owner.json";
  const std::string phase = argv[1];
  std::string error;
  if (phase == "prepare") {
    Check(crossdesk::IsAdministratorProcess() && !crossdesk::IsLocalSystemProcess(), "Administrator required");
    Check(!fs::exists(state) && !fs::exists(crossdesk::UnattendedDataPath()), "Preserve preexisting test or machine profile");
    HKEY key = nullptr;
    const auto reg = RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\CrossDesk\\Unattended", 0, KEY_READ, &key);
    if (key) RegCloseKey(key);
    Check(reg == ERROR_FILE_NOT_FOUND, "Preserve preexisting registry profile");
    fs::create_directory(state);
    std::ofstream(owner) << Json{{"run_id", Env("GITHUB_RUN_ID")}}.dump();
    const auto cache = state / "seed";
    const auto trusted = cache / "trusted-devices";
    crossdesk::private_file::EnsureDirectory(cache);
    crossdesk::private_file::EnsureDirectory(trusted);
    crossdesk::credential_cache::CacheV3 data{};
    data.magic = crossdesk::credential_cache::kMagic;
    data.version = crossdesk::credential_cache::kVersion;
    const auto public_identity = Env("CROSSDESK_514_PUBLIC_IDENTITY");
    Check(crossdesk::ServerIdentityStore::ValidIdentity(public_identity), "Expected authorized disposable public identity");
    std::memcpy(data.base.client_id_with_password, public_identity.data(), public_identity.size());
    data.checksum = crossdesk::credential_cache::Checksum(&data, offsetof(decltype(data), checksum));
    crossdesk::private_file::Write(cache / "secure_cache_v3.enc", {reinterpret_cast<const char*>(&data), sizeof(data)});
    crossdesk::private_file::Write(cache / crossdesk::ServerIdentityStore::kFile, crossdesk::ServerIdentityStore{}.Data().dump());
    crossdesk::private_file::Write(trusted / "identity.json", Json{{"version", 1}, {"trust_private_key", std::string(64, '1')}}.dump());
    crossdesk::private_file::Write(trusted / "devices.json", Json{{"version", 2}, {"devices", Json::array()}}.dump());
    std::string initial;
    Check(crossdesk::SharedHostIdentity::PrepareInitialSnapshot(cache, trusted, Config(19406), false, initial, error), error);
    Check(crossdesk::SharedHostIdentity::CommitInitialSnapshot(initial, error), error);
    Check(crossdesk::SetUnattendedEnabled(true), "Cannot enable disposable service profile");
  } else {
    Check(Json::parse(Read(owner)).at("run_id") == Env("GITHUB_RUN_ID"), "Fixture ownership mismatch");
    if (phase == "switch") {
      Check(argc == 3 && crossdesk::IsLocalSystemProcess(), "SYSTEM switch phase required");
      auto host = crossdesk::SharedHostIdentity::AcquireHost(error);
      Check(bool(host), error);
      Check(host->Publish(Config(std::stoi(argv[2])), error), error);
    } else if (phase == "legacy") {
      Check(crossdesk::IsLocalSystemProcess(), "SYSTEM legacy phase required");
      auto host = crossdesk::SharedHostIdentity::AcquireHost(error);
      Check(bool(host), error);
      const auto path = host->CachePath() / "secure_cache_v3.enc";
      const auto bytes = crossdesk::private_file::Read(path);
      crossdesk::credential_cache::CacheV3 cache{};
      Check(bytes.size() == sizeof(cache), "Invalid legacy cache length");
      std::memcpy(&cache, bytes.data(), sizeof(cache));
      Check(crossdesk::credential_cache::Valid(cache) &&
          crossdesk::ServerIdentityStore::ValidIdentity(cache.base.self_hosted_id),
          "Expected a real authenticated A identity");
      // The shared legacy slot can still contain B after an existing-ID A login.
      // This fixture deliberately constructs an old A-only profile from known A.
      crossdesk::ServerIdentityStore scoped(Json::parse(crossdesk::private_file::Read(
          host->CachePath() / crossdesk::ServerIdentityStore::kFile)));
      const auto a = scoped.Get("127.0.0.1:19406");
      Check(crossdesk::ServerIdentityStore::ValidIdentity(a), "Missing authenticated scoped A fixture");
      std::memset(cache.base.self_hosted_id, 0, sizeof(cache.base.self_hosted_id));
      std::memcpy(cache.base.self_hosted_id, a.data(), a.size());
      cache.checksum = crossdesk::credential_cache::Checksum(&cache, offsetof(decltype(cache), checksum));
      crossdesk::private_file::Write(path, {reinterpret_cast<const char*>(&cache), sizeof(cache)});
      Check(host->Publish(Config(19406), error), error);
      host.reset();
      // Recreate an older machine snapshot without an endpoint identity table.
      const auto root = crossdesk::UnattendedDataPath();
      const auto snapshot = root / "shared-identity.json";
      auto data = Json::parse(Read(snapshot));
      data.erase("server_identities");
      Check(crossdesk::unattended_detail::WritePrivateMachineFile(root, snapshot, data.dump()),
          "Cannot prepare owned legacy snapshot");
    } else if (phase == "verify") {
      Check(argc == 4 && crossdesk::IsAdministratorProcess() && !crossdesk::IsLocalSystemProcess(), "GUI verification requires administrator");
      PWSTR folder = nullptr;
      Check(SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &folder)), "Cannot locate disposable GUI cache");
      const fs::path cache = fs::path(folder) / L"CrossDesk/cache";
      CoTaskMemFree(folder);
      crossdesk::ServerIdentityStore identities(Json::parse(crossdesk::private_file::Read(cache / crossdesk::ServerIdentityStore::kFile)));
      std::string identity;
      if (std::string(argv[2]) == "0") {
        const auto bytes = crossdesk::private_file::ReadLegacy(cache / "secure_cache_v3.enc");
        crossdesk::credential_cache::CacheV3 data{};
        Check(bytes.size() == sizeof(data), "Invalid public GUI cache length");
        std::memcpy(&data, bytes.data(), sizeof(data));
        Check(crossdesk::credential_cache::Valid(data), "Invalid public GUI cache");
        identity = data.base.client_id_with_password;
        Check(identity == Env("CROSSDESK_514_PUBLIC_IDENTITY"), "Public credential changed unexpectedly");
      } else identity = identities.Get("127.0.0.1:" + std::string(argv[2]));
      Check(identity.substr(0, 9) == argv[3], "Real GUI cache differs from service identity");
    } else if (phase == "diagnose") {
      Check(crossdesk::IsLocalSystemProcess(), "SYSTEM diagnostic phase required");
      Json diagnostic;
      const auto root = crossdesk::UnattendedDataPath();
      for (const auto& entry : {std::make_pair("snapshot", root / "shared-identity.json"),
                                std::make_pair("host", root / "host" / crossdesk::ServerIdentityStore::kFile)}) {
        auto data = Json::parse(Read(entry.second));
        if (std::string(entry.first) == "snapshot") data = data.value("server_identities", Json::object());
        const crossdesk::ServerIdentityStore store(data.empty() ? crossdesk::ServerIdentityStore{}.Data() : data);
        Json safe = {{"has_legacy", !store.LegacyIdentity().empty()}};
        for (const auto port : {19406, 19407}) {
          const auto endpoint = "127.0.0.1:" + std::to_string(port);
          safe[port == 19406 ? "a" : "b"] = {
              {"bound", !store.Get(endpoint).empty()},
              {"pending", store.RequiresLegacyConfirmation(endpoint)},
              {"has_login_candidate", !store.LoginIdentity(endpoint).empty()}};
        }
        diagnostic[entry.first] = std::move(safe);
      }
      const auto status = Json::parse(Read(root / "status.json"));
      diagnostic["status"] = {{"online", status.at("online").get<bool>()},
          {"has_device_id", !status.at("device_id").get<std::string>().empty()}};
      std::ofstream(state / "service-process-diagnostic.json") << diagnostic.dump(2);
    } else if (phase == "cleanup") {
      Check(crossdesk::IsLocalSystemProcess(), "SYSTEM cleanup required");
      if (fs::exists(crossdesk::UnattendedDataPath())) Check(crossdesk::unattended_detail::RemovePrivateDirectory(crossdesk::UnattendedDataPath()) == ERROR_SUCCESS, "Owned machine profile cleanup failed");
      const auto result = RegDeleteTreeW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\CrossDesk\\Unattended");
      Check(result == ERROR_SUCCESS || result == ERROR_FILE_NOT_FOUND, "Owned registry cleanup failed");
    } else throw std::runtime_error("Unknown fixture phase");
  }
  std::cout << phase << " passed\n";
  return 0;
} catch (const std::exception& error) { std::cerr << error.what() << '\n'; return 1; }
