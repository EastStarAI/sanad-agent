#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>

namespace sanad {

// Returns the registered window message used by a duplicate launch to ask the
// running Client window to reopen itself, or 0 when registration fails.
UINT ReopenRequestMessage();

// Owns the per-executable single-instance mutex for the current process.
//
// The mutex lives in the local session namespace and its name is derived from
// the case-folded canonical executable path, so launches of the same
// executable dedupe while builds from other paths (development, source, and
// worktree Clients) remain independent.
class SingleInstanceGuard {
 public:
  SingleInstanceGuard();
  ~SingleInstanceGuard();

  SingleInstanceGuard(const SingleInstanceGuard&) = delete;
  SingleInstanceGuard& operator=(const SingleInstanceGuard&) = delete;

  // False when another process already owns this executable's identity. In
  // that case the guard has already signaled the existing window to reopen and
  // the caller must exit successfully before creating any window or engine.
  bool IsPrimaryInstance() const { return is_primary_instance_; }

 private:
  HANDLE mutex_ = nullptr;
  bool is_primary_instance_ = true;
};

}  // namespace sanad

#endif  // RUNNER_SINGLE_INSTANCE_H_
