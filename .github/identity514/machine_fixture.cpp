#include <Windows.h>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <nlohmann/json.hpp>
#include "common/credential_cache.h"
#include "common/server_identity_store.h"
#include "private_file.h"
#include "shared_identity.h"
#include "unattended_config.h"
namespace fs = std::filesystem;
using Json = nlohmann::json;
std::string Env(const char* key) { auto value = std::getenv(key); return value ? value : ""; }
void Check(bool ok) { if (!ok) throw std::runtime_error("isolated machine fixture failed"); }
std::string Read(const fs::path& file) { std::ifstream input(file, std::ios::binary); Check(bool(input)); return {std::istreambuf_iterator<char>(input), {}}; }
int main(int argc, char** argv) try {
  Check(Env("GITHUB_ACTIONS") == "true" && Env("RUNNER_ENVIRONMENT") == "github-hosted" && Env("CROSSDESK_514_TEST") == "disposable-hosted-v1");
  Check(argc == 2 && !Env("GITHUB_RUN_ID").empty() && crossdesk::IsAdministratorProcess());
  const auto state = fs::path(Env("RUNNER_TEMP")) / "machine-514";
  const auto root = crossdesk::UnattendedDataPath();
  const std::string phase = argv[1];
  if (phase == "prepare") {
    Check(!fs::exists(root) && !fs::exists(state));
    fs::create_directory(state);
    crossdesk::private_file::Write(state / "owner", Env("GITHUB_RUN_ID"));
    const auto cache = state / "seed", trusted = cache / "trusted-devices";
    crossdesk::private_file::EnsureDirectory(cache);
    crossdesk::private_file::EnsureDirectory(trusted);
    crossdesk::credential_cache::CacheV3 data{};
    data.magic = crossdesk::credential_cache::kMagic; data.version = 3;
    std::memcpy(data.base.client_id_with_password, "111222333@public", 17);
    std::memcpy(data.base.self_hosted_id, "123456789@abcd12", 17);
    data.checksum = crossdesk::credential_cache::Checksum(&data, offsetof(decltype(data), checksum));
    crossdesk::private_file::Write(cache / "secure_cache_v3.enc", {reinterpret_cast<const char*>(&data), sizeof(data)});
    crossdesk::private_file::Write(trusted / "identity.json", Json{{"version",1},{"trust_private_key",std::string(64,'1')}}.dump());
    crossdesk::private_file::Write(trusted / "devices.json", Json{{"version",2},{"devices",Json::array()}}.dump());
    const std::string config = "[Settings]\nshared_identity_config_version=1\nenable_self_hosted=true\nsignal_server_host=a.example\nsignal_server_port=443\nenable_ip_direct=false\nip_direct_only=false\n";
    std::string snapshot, error;
    Check(crossdesk::SharedHostIdentity::PrepareInitialSnapshot(cache, trusted, config, false, snapshot, error));
    Check(crossdesk::SharedHostIdentity::CommitInitialSnapshot(snapshot, error));
    auto original = Json::parse(Read(root / "shared-identity.json"));
    original.erase("server_identities");
    Check(crossdesk::unattended_detail::WritePrivateMachineFile(root, root / "shared-identity.json", original.dump()));
    crossdesk::private_file::Write(state / "original", original.dump());
    Check(crossdesk::SetUnattendedEnabled(false));
  } else {
    Check(Read(state / "owner") == Env("GITHUB_RUN_ID"));
    if (phase == "verify") {
      auto actual = Json::parse(Read(root / "shared-identity.json"));
      crossdesk::ServerIdentityStore store(actual.at("server_identities"));
      Check(store.LoginIdentity("a.example:443") == "123456789@abcd12");
      Check(store.Get("a.example:443").empty());
      actual.erase("server_identities");
      Check(actual == Json::parse(Read(state / "original")));
    } else if (phase != "owned") throw std::runtime_error("invalid fixture phase");
  }
  std::cout << "isolated machine fixture passed\n";
  return 0;
} catch (...) { std::cerr << "isolated machine fixture failed\n"; return 1; }
