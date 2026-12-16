#include "single_instance.h"

#include <cstdint>
#include <cstdio>
#include <cwchar>
#include <string>

namespace sanad {
namespace {

constexpr wchar_t kMutexNamePrefix[] = L"Local\\SanadClient.SingleInstance.";
constexpr wchar_t kReopenMessageName[] = L"SanadClient.ReopenRequested";
constexpr wchar_t kRunnerWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

struct WindowSearch {
  std::wstring case_folded_executable_path;
  HWND window = nullptr;
  DWORD process_id = 0;
};

std::wstring CaseFoldPath(const std::wstring& path) {
  if (path.empty()) {
    return path;
  }
  const int source_length = static_cast<int>(path.size());
  std::wstring folded(path.size(), L'\0');
  const int mapped_length = ::LCMapStringEx(
      LOCALE_NAME_INVARIANT, LCMAP_LOWERCASE, path.c_str(), source_length,
      folded.data(), source_length, nullptr, nullptr, 0);
  if (mapped_length <= 0) {
    // Deterministic ASCII fallback if locale mapping is unavailable.
    for (size_t i = 0; i < path.size(); ++i) {
      const wchar_t character = path[i];
      folded[i] = (character >= L'A' && character <= L'Z')
                      ? static_cast<wchar_t>(character + (L'a' - L'A'))
                      : character;
    }
    return folded;
  }
  folded.resize(static_cast<size_t>(mapped_length));
  return folded;
}

uint64_t HashPath(const std::wstring& folded_path) {
  constexpr uint64_t kFnvOffsetBasis = 14695981039346656037ULL;
  constexpr uint64_t kFnvPrime = 1099511628211ULL;
  uint64_t hash = kFnvOffsetBasis;
  for (const wchar_t character : folded_path) {
    hash ^= static_cast<uint64_t>(static_cast<uint16_t>(character));
    hash *= kFnvPrime;
  }
  return hash;
}

std::wstring BuildMutexName(const std::wstring& executable_path) {
  wchar_t hash_hex[17] = {};
  swprintf_s(hash_hex, L"%016llX",
             static_cast<unsigned long long>(
                 HashPath(CaseFoldPath(executable_path))));
  return std::wstring(kMutexNamePrefix) + hash_hex;
}

std::wstring GetExecutablePath() {
  std::wstring path(MAX_PATH, L'\0');
  for (;;) {
    const DWORD capacity = static_cast<DWORD>(path.size());
    const DWORD length =
        ::GetModuleFileNameW(nullptr, path.data(), capacity);
    if (length == 0) {
      return std::wstring();
    }
    if (length < capacity) {
      path.resize(length);
      return path;
    }
    path.resize(path.size() * 2);
  }
}

std::wstring QueryProcessPath(DWORD process_id) {
  HANDLE process =
      ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process_id);
  if (process == nullptr) {
    return std::wstring();
  }
  std::wstring path(32768, L'\0');
  DWORD size = static_cast<DWORD>(path.size());
  const BOOL ok =
      ::QueryFullProcessImageNameW(process, 0, path.data(), &size);
  ::CloseHandle(process);
  if (!ok || size == 0) {
    return std::wstring();
  }
  path.resize(size);
  return path;
}

BOOL CALLBACK FindExistingWindowProc(HWND window, LPARAM lparam) {
  auto* search = reinterpret_cast<WindowSearch*>(lparam);
  wchar_t class_name[64] = {};
  if (::GetClassNameW(window, class_name, 64) == 0 ||
      ::wcscmp(class_name, kRunnerWindowClassName) != 0) {
    return TRUE;
  }
  DWORD process_id = 0;
  ::GetWindowThreadProcessId(window, &process_id);
  if (process_id == 0 || process_id == ::GetCurrentProcessId()) {
    return TRUE;
  }
  if (CaseFoldPath(QueryProcessPath(process_id)) !=
      search->case_folded_executable_path) {
    return TRUE;
  }
  if (::IsWindowVisible(window)) {
    search->window = window;
    search->process_id = process_id;
    return FALSE;
  }
  if (search->window == nullptr) {
    search->window = window;
    search->process_id = process_id;
  }
  return TRUE;
}

void SignalExistingInstance(const std::wstring& executable_path) {
  WindowSearch search;
  search.case_folded_executable_path = CaseFoldPath(executable_path);
  ::EnumWindows(FindExistingWindowProc, reinterpret_cast<LPARAM>(&search));
  if (search.window == nullptr) {
    // The first instance may still be starting before its window exists. The
    // duplicate still exits without creating a second window, and the first
    // instance's own startup shows its window.
    return;
  }
  ::AllowSetForegroundWindow(search.process_id);
  const UINT reopen_message = ReopenRequestMessage();
  if (reopen_message != 0) {
    ::PostMessageW(search.window, reopen_message, 0, 0);
  }
}

}  // namespace

UINT ReopenRequestMessage() {
  return ::RegisterWindowMessageW(kReopenMessageName);
}

SingleInstanceGuard::SingleInstanceGuard() {
  const std::wstring executable_path = GetExecutablePath();
  if (executable_path.empty()) {
    return;
  }
  const std::wstring mutex_name = BuildMutexName(executable_path);
  ::SetLastError(0);
  HANDLE mutex = ::CreateMutexW(nullptr, FALSE, mutex_name.c_str());
  const DWORD create_error = ::GetLastError();
  if (mutex == nullptr) {
    // Fail open on unexpected mutex errors so the user can still launch.
    return;
  }
  if (create_error == ERROR_ALREADY_EXISTS) {
    ::CloseHandle(mutex);
    is_primary_instance_ = false;
    SignalExistingInstance(executable_path);
    return;
  }
  mutex_ = mutex;
}

SingleInstanceGuard::~SingleInstanceGuard() {
  if (mutex_ != nullptr) {
    ::CloseHandle(mutex_);
  }
}

}  // namespace sanad
