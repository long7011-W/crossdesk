"""Compile the actual identity-writing source block against controlled boundary doubles.

This is a focused interleaving regression, not a GUI/network integration test.
The hook changes configuration while the endpoint comparison returns, after its
arguments have been captured. No production source is rewritten by this tool.
"""
from pathlib import Path
import argparse

p = argparse.ArgumentParser()
p.add_argument('--source', type=Path, required=True)
p.add_argument('--output', type=Path, required=True)
a = p.parse_args()
source = a.source.read_text(encoding='utf-8')
start = source.index("  if (const char* at_pos =", source.index('void PeerEventHandler::OnNetStatusReport('))
end = source.index('  std::string remote_id =', start)
block = source[start:end]
assert 'PersistSelfHostedIdentity' in block and 'settings_.Save()' in block
prefix = r'''
#include <cstring>
#include <functional>
#include <iostream>
#include <stdexcept>
#include <string>
#include <tuple>
using std::strchr;
using std::memset;
using std::strncpy;
#define LOG_DEBUG(...) ((void)0)
struct Config { bool self_hosted = true; bool IsSelfHosted() const { return self_hosted; } };
struct Settings {
  int self_writes = 0, public_writes = 0;
  std::string endpoint;
  void PersistSelfHostedIdentity(const char*, const std::string& target) { ++self_writes; endpoint = target; }
  void Save() { ++public_writes; }
};
struct Runtime {
  Config config;
  Config* config_center_ = &config;
  Settings settings_;
  char client_id_[10]{}, password_saved_[7]{}, self_hosted_id_[17]{};
  char client_id_with_password_[17] = "111222333@public";
};
struct Handler {
  bool self_hosted_;
  std::string server_endpoint_ = "server-a.invalid:9099";
  bool direct = false;
  bool IsDirect() const { return direct; }
};
std::function<void()> after_snapshot;
auto GetSignalServerSettings(const Config& config) {
  return std::make_tuple(config.self_hosted, std::string("server-a.invalid"), 9099);
}
std::string HistoryServerEndpoint(const std::string& address, int port) {
  const auto result = address + ":" + std::to_string(port);
  if (after_snapshot) { auto hook = std::move(after_snapshot); after_snapshot = {}; hook(); }
  return result;
}
void Invoke(Runtime* runtime, Handler* handler, const char* client_id, const char* user_id) {
'''
suffix = r'''
}
void Check(bool ok, const char* message) { if (!ok) throw std::runtime_error(message); }
int main() try {
  for (bool origin : {true, false}) {
    Runtime runtime;
    runtime.config.self_hosted = origin;
    Handler handler{origin};
    after_snapshot = [&] { runtime.config.self_hosted = !origin; };
    Invoke(&runtime, &handler, "123456789@abcdef", "123456789");
    Check(runtime.config.self_hosted != origin, "Interleaving hook was not reached");
    Check(runtime.settings_.self_writes == int(origin), "Wrong scoped identity destination");
    Check(runtime.settings_.public_writes == int(!origin), "Wrong public identity destination");
    if (origin) {
      Check(std::string(runtime.client_id_with_password_) == "111222333@public", "Old self-hosted callback overwrote public identity");
      Check(runtime.settings_.endpoint == handler.server_endpoint_, "Callback identity changed endpoint");
    }
  }
  Runtime runtime;
  Handler stale{false};
  Invoke(&runtime, &stale, "123456789@abcdef", "123456789");
  Check(runtime.settings_.self_writes == 0 && runtime.settings_.public_writes == 0, "Stale mode was accepted");
  Handler wrong_server{true};
  wrong_server.server_endpoint_ = "server-b.invalid:9099";
  Invoke(&runtime, &wrong_server, "123456789@abcdef", "123456789");
  Check(runtime.settings_.self_writes == 0 && runtime.settings_.public_writes == 0, "Stale endpoint was accepted");
  std::cout << "actual identity-writing block: controlled mode switches and stale scope rejection passed\n";
  return 0;
} catch (const std::exception& error) { std::cerr << error.what() << '\n'; return 1; }
'''
a.output.write_text(prefix + block + suffix, encoding='utf-8')
