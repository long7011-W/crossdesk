#ifdef NDEBUG
#undef NDEBUG
#endif

#include "common/server_identity_store.h"
#include "history_server_endpoint.h"

#include <cassert>
#include <iostream>

using crossdesk::ServerIdentityStore;

int main() {
  using crossdesk::HistoryServerEndpoint;
  assert(HistoryServerEndpoint("EXAMPLE.com.", 443) ==
         HistoryServerEndpoint("wss://example.com:443/", 9099));
  assert(HistoryServerEndpoint("https://example.com/path", 443) ==
         HistoryServerEndpoint("example.com/path", 443));
  assert(HistoryServerEndpoint("[0:0:0:0:0:0:0:1]", 443) ==
         HistoryServerEndpoint("[::1]", 443));
  assert(HistoryServerEndpoint("example.com/Path", 443) !=
         HistoryServerEndpoint("example.com/path", 443));
  const auto a = HistoryServerEndpoint("a.example", 443);
  const auto b = HistoryServerEndpoint("b.example", 443);
  const std::string alice = "123456789@abcdef", bob = "987654321@fedcba";
  ServerIdentityStore store;
  store.PreserveLegacy(alice);
  assert(store.Get(a).empty() && store.Get(b).empty());
  store.Put(a, alice);
  assert(store.Get(HistoryServerEndpoint("https://A.EXAMPLE.:443", 9099)) == alice);
  assert(store.Get(b).empty());  // B must register, rather than authenticate as A.
  store.Put(b, bob);
  // Serialize across restarts and the Windows shared identity snapshot.
  ServerIdentityStore restarted(nlohmann::json::parse(store.Data().dump()));
  assert(restarted.Get(a) == alice && restarted.Get(b) == bob);
  assert(restarted.Get(HistoryServerEndpoint("a.example", 444)).empty());
  assert(restarted.Get("a.example:443/other-route").empty());
  assert(restarted.Data().at("unscoped_identity") == alice);
  restarted.Put(a, "123456789@ghijkl");  // A password rotation leaves B untouched.
  assert(restarted.Get(b) == bob);
  const auto before = restarted.Data();
  for (const auto& invalid : {std::string{}, std::string("bad"),
                             std::string("abcdefghi@abcdef")}) {
    bool rejected = false;
    try { restarted.Put(a, invalid); } catch (const std::exception&) { rejected = true; }
    assert(rejected && restarted.Data() == before);
  }
  bool rejected = false;
  try {
    ServerIdentityStore corrupted({{"version", 1}, {"identities", {{a, "bad"}}}});
  } catch (const std::exception&) { rejected = true; }
  assert(rejected);
  rejected = false;
  try { restarted.Put(std::string(65536, 'x'), alice); }
  catch (const std::exception&) { rejected = true; }
  assert(rejected && restarted.Data() == before);
  std::cout << "server identity isolation, restart, migration and validation passed\n";
}
