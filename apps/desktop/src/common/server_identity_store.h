#ifndef CROSSDESK_SERVER_IDENTITY_STORE_H_
#define CROSSDESK_SERVER_IDENTITY_STORE_H_

#include <nlohmann/json.hpp>
#include <stdexcept>
#include <string>
#include <utility>

namespace crossdesk {

// Keys are canonical signaling endpoints, including the WebSocket route.
class ServerIdentityStore {
 public:
  static constexpr const char* kFile = "server_identities.json";

  static bool ValidIdentity(const std::string& identity) {
    return identity.size() == 16 && identity[9] == '@' &&
        identity.substr(0, 9).find_first_not_of("0123456789") == std::string::npos &&
        identity.find('\0') == std::string::npos;
  }

  explicit ServerIdentityStore(const nlohmann::json& data =
      {{"version", 1}, {"identities", nlohmann::json::object()}}) : data_(data) {
    if (!data_.is_object() || data_.value("version", 0) != 1 ||
        !data_.at("identities").is_object())
      throw std::runtime_error("Invalid server identity store; existing data was kept");
    for (const auto& item : data_.at("identities").items()) {
      if (item.key().empty() || !item.value().is_string() ||
          !ValidIdentity(item.value().get<std::string>()))
        throw std::runtime_error("Invalid server identity entry; existing data was kept");
    }
    if (data_.dump().size() > 64 * 1024)
      throw std::runtime_error("Server identity store is too large");
  }

  std::string Get(const std::string& endpoint) const {
    return data_.at("identities").value(endpoint, std::string{});
  }
  void Put(const std::string& endpoint, const std::string& identity) {
    if (endpoint.empty() || !ValidIdentity(identity))
      throw std::runtime_error("Invalid server identity");
    auto next = data_;
    next["identities"][endpoint] = identity;
    if (next.dump().size() > 64 * 1024)
      throw std::runtime_error("Server identity store is full; existing data was kept");
    data_ = std::move(next);
  }
  void PreserveLegacy(const std::string& identity) {
    // Old caches cannot prove which server issued this credential.
    if (!identity.empty()) data_["unscoped_identity"] = identity;
  }
  const nlohmann::json& Data() const { return data_; }

 private:
  nlohmann::json data_;
};
}  // namespace crossdesk
#endif
