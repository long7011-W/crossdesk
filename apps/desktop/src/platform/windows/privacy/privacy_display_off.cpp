/*
 * @Author: DI JUNKUN
 * @Date: 2026-12-03
 * Copyright (c) 2026 by DI JUNKUN, All Rights Reserved.
 */

#include "privacy_display_off.h"

#include <algorithm>
#include <charconv>
#include <cstring>
#include <thread>
#include <vector>

#include "../virtual_display/usbmmidd_virtual_display.h"
#include "../virtual_display/virtual_display_provisioner.h"
#include "privacy_cursor_process.h"
#include "privacy_display_layout.h"
#include "rd_log.h"

namespace crossdesk {
namespace {
constexpr wchar_t kIsolationEvent[] = L"Local\\CrossDesk.PrivacyIsolatedOutput";
using privacy_display_detail::Layout;
using privacy_display_detail::SameTarget;

struct Handle {
  HANDLE value = nullptr;
  ~Handle() { if (value) CloseHandle(value); }
};
HANDLE ParseHandle(const char* arg) {
  uintptr_t value = 0;
  const char* end = arg + strlen(arg);
  const auto parsed = std::from_chars(arg, end, value);
  return parsed.ec == std::errc{} && parsed.ptr == end ? reinterpret_cast<HANDLE>(value) : nullptr;
}
}  // namespace

PrivacyOutputState GetWindowsPrivacyOutputState() {
  Handle state{OpenEventW(SYNCHRONIZE, FALSE, kIsolationEvent)};
  if (!state.value) return PrivacyOutputState::inactive;
  return WaitForSingleObject(state.value, 0) == WAIT_OBJECT_0
      ? PrivacyOutputState::isolated : PrivacyOutputState::transitioning;
}

int RunWindowsPrivacyDisplayGuard(int argc, char** argv) {
  if (argc != 5) return ERROR_INVALID_PARAMETER;
  HANDLE watched[] = {ParseHandle(argv[2]), ParseHandle(argv[3])};
  HANDLE ready = ParseHandle(argv[4]);
  if (!ready || WaitForMultipleObjects(2, watched, FALSE, 0) != WAIT_TIMEOUT)
    return ERROR_INVALID_HANDLE;
  Handle owner{CreateMutexW(nullptr, TRUE, L"Local\\CrossDesk.PrivacyDisplayOff")};
  if (!owner.value || GetLastError() == ERROR_ALREADY_EXISTS) return ERROR_BUSY;
  Layout original;
  if (!original.Read()) return ERROR_BAD_CONFIGURATION;
  Handle state{CreateEventW(nullptr, TRUE, FALSE, kIsolationEvent)};
  if (!state.value || GetLastError() == ERROR_ALREADY_EXISTS) return ERROR_BUSY;
  VirtualDisplayProvisioner display;
  std::string error;
  const auto usable_target = [](const auto& path) {
    return path.targetInfo.targetAvailable && IsUsbmmiddDisplayTarget(path.targetInfo);
  };
  // The capture host or the user may already own an attached IDD. A second
  // helper acquisition could release their display during privacy recovery.
  const bool needs_display = std::none_of(original.paths.begin(), original.paths.end(), usable_target);
  LOG_INFO("Privacy display: {} usbmmidd target, saved {} active paths",
           needs_display ? "provisioning" : "borrowing", original.paths.size());
  VirtualDisplayMode requested{};
  if (needs_display) {
    requested = ResolveVirtualDisplayMode();
    Handle finished{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    if (!finished.value) return GetLastError();
    std::thread cancellation([&] {
      HANDLE handles[] = {finished.value, watched[0], watched[1]};
      if (WaitForMultipleObjects(3, handles, FALSE, INFINITE) != WAIT_OBJECT_0)
        display.RequestCancel();
    });
    const bool acquired = display.Acquire(requested, &error);
    SetEvent(finished.value);
    cancellation.join();
    if (!acquired) {
      LOG_ERROR("Privacy virtual display: {}", error);
      return ERROR_DEVICE_NOT_AVAILABLE;
    }
  }
  Layout active;
  DISPLAYCONFIG_PATH_INFO selected{};
  const auto deadline = GetTickCount64() + 5000;
  do {
    if (active.Read()) {
      const auto target = std::find_if(active.paths.begin(), active.paths.end(), usable_target);
      if (target != active.paths.end()) { selected = *target; break; }
    }
    if (WaitForMultipleObjects(2, watched, FALSE, 100) != WAIT_TIMEOUT)
      return ERROR_CANCELLED;
  } while (GetTickCount64() < deadline);
  if (!(selected.flags & DISPLAYCONFIG_PATH_ACTIVE)) return ERROR_NOT_FOUND;
  const auto* current_mode = active.SourceMode(selected);
  if (!current_mode) return ERROR_BAD_CONFIGURATION;
  auto mode = *current_mode;
  auto& source = mode.sourceMode;
  // Preserve a borrowed display's desktop size. A freshly plugged IDD may
  // still be at its driver default while a physical output is active.
  if (needs_display && (source.width != static_cast<UINT32>(requested.width) ||
                        source.height != static_cast<UINT32>(requested.height))) {
    DISPLAYCONFIG_SOURCE_DEVICE_NAME name{};
    name.header = {DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, sizeof(name),
                   selected.sourceInfo.adapterId, selected.sourceInfo.id};
    VirtualDisplayMode chosen{};
    if (DisplayConfigGetDeviceInfo(&name.header) == ERROR_SUCCESS &&
        ChooseUsbmmiddDisplayMode(name.viewGdiDeviceName, requested, &chosen)) {
      source.width = chosen.width;
      source.height = chosen.height;
    } else {
      LOG_WARN("Privacy display modes unavailable; keeping the active {}x{} mode",
               source.width, source.height);
    }
  }
  // With a single output the desktop starts at (0, 0). Supplying its source
  // mode stops Windows from substituting the IDD's preferred resolution.
  source.position = {0, 0};
  privacy_display_detail::SetSingleSourceMode(selected);
  if (WaitForMultipleObjects(2, watched, FALSE, 0) != WAIT_TIMEOUT) return ERROR_CANCELLED;
  if (SetDisplayConfig(1, &selected, 1, &mode,
      SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES |
          SDC_VIRTUAL_MODE_AWARE) != ERROR_SUCCESS)
    return ERROR_BAD_CONFIGURATION;
  DWORD result = ERROR_SUCCESS;
  bool announced = false;
  do {
    if (!active.Read() || active.paths.size() != 1 || !active.paths[0].targetInfo.targetAvailable ||
        !SameTarget(active.paths.front().targetInfo, selected.targetInfo)) {
      result = ERROR_INVALID_STATE;
      break;
    }
    if (!announced) {
      const auto* applied = active.SourceMode(active.paths.front());
      if (!applied || applied->sourceMode.width != source.width ||
          applied->sourceMode.height != source.height) {
        LOG_ERROR("Privacy display did not apply the requested {}x{} source mode",
                  source.width, source.height);
        result = ERROR_BAD_CONFIGURATION;
        break;
      }
      if (!SetEvent(state.value) || !SetEvent(ready)) { result = GetLastError(); break; }
      announced = true;
    }
  } while (WaitForMultipleObjects(2, watched, FALSE, 100) == WAIT_TIMEOUT);
  ResetEvent(state.value);
  SetEvent(watched[1]);
  // Release an owned IDD while the driver can still enumerate it as attached.
  // Its removal may change the default monitor. Reapply the saved topology last.
  display.Release();
  bool restored = original.Apply();
  for (int attempt = 0; !restored && attempt < 10; ++attempt) {
    Sleep(100);
    restored = original.Apply();
  }
  while (!restored) {
    // A removed connector can invalidate the snapshot. The display database
    // selects Windows' saved topology for the devices currently attached.
    if (SetDisplayConfig(0, nullptr, 0, nullptr, SDC_APPLY | SDC_USE_DATABASE_CURRENT)
        == ERROR_SUCCESS) {
      LOG_WARN("Privacy display: restored Windows saved topology after the original layout became unavailable");
      break;
    }
    Sleep(1000);
    restored = original.Apply();
  }
  if (restored) LOG_INFO("Privacy display: restored and verified {} saved active paths", original.paths.size());
  return result;
}

WindowsPrivacyDisplayOff::~WindowsPrivacyDisplayOff() {
  Stop();
  if (process_) {
    CloseHandle(process_);
    CloseHandle(stop_);
    CloseHandle(ready_);
  }
}

bool WindowsPrivacyDisplayOff::Start(std::string& error) {
  Handle parent, stop, ready;
  SECURITY_ATTRIBUTES security{sizeof(security), nullptr, TRUE};
  stop.value = CreateEventW(&security, TRUE, FALSE, nullptr);
  ready.value = CreateEventW(&security, TRUE, FALSE, nullptr);
  if (!stop.value || !ready.value || !DuplicateHandle(GetCurrentProcess(), GetCurrentProcess(),
      GetCurrentProcess(), &parent.value, SYNCHRONIZE, TRUE, 0)) {
    error = "Cannot create display recovery channel";
    return false;
  }
  std::vector<wchar_t> path(32768);
  DWORD length = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!length || length >= path.size()) { error = "Cannot locate the display guard"; return false; }
  HANDLE inherited[] = {parent.value, stop.value, ready.value};
  SIZE_T bytes = 0;
  InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
  std::vector<BYTE> storage(bytes);
  STARTUPINFOEXW startup{};
  startup.StartupInfo.cb = sizeof(startup);
  startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
  if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &bytes)) {
    error = "Cannot prepare display recovery channel";
    return false;
  }
  std::wstring command = L"\"" + std::wstring(path.data()) + L"\" --windows-privacy-display-guard";
  for (auto handle : inherited) command += L" " + std::to_wstring(reinterpret_cast<uintptr_t>(handle));
  PROCESS_INFORMATION child{};
  bool fallback = false;
  bool ok = UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
      inherited, sizeof(inherited), nullptr, nullptr) &&
      CreatePrivacyCursorProcess(path.data(), command, startup, child, fallback);
  DeleteProcThreadAttributeList(startup.lpAttributeList);
  if (!ok) { error = "Cannot start Windows display recovery guard"; return false; }
  CloseHandle(child.hThread);
  process_ = child.hProcess;
  stop_ = stop.value;
  ready_ = ready.value;
  stop.value = ready.value = nullptr;
  return true;
}

PrivacyHealth WindowsPrivacyDisplayOff::Poll() const {
  DWORD code = 0;
  if (!GetExitCodeProcess(process_, &code) || code != STILL_ACTIVE)
    return {"Cannot maintain virtual display isolation (Windows error " + std::to_string(code) + ")", false};
  if (WaitForSingleObject(stop_, 0) == WAIT_OBJECT_0)
    return {"Windows display isolation interrupted", false};
  return {{}, false, WaitForSingleObject(ready_, 0) == WAIT_OBJECT_0};
}

void WindowsPrivacyDisplayOff::Stop() {
  if (!process_) return;
  SetEvent(stop_);
  if (WaitForSingleObject(process_, 100) != WAIT_OBJECT_0) return;
  CloseHandle(process_); process_ = nullptr;
  CloseHandle(stop_); stop_ = nullptr;
  CloseHandle(ready_); ready_ = nullptr;
}
}  // namespace crossdesk
