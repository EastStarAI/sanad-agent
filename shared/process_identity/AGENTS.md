# Process Identity Contract

## Scope
This contract applies to `shared/process_identity/`.

## Ownership
- Own the pure OS process primitives shared by the Agent and `sanad-dev`:
  existence liveness, start-time plus command identity reading, and the single
  classification of a Sanad Agent runtime command.
- `isAgentRuntimeCommand` is the only Agent-command classifier. It recognizes
  source runs (`bin/sanad_agent.dart` with the daemon role, or
  `bin/daemon.dart`) and compiled Agent binaries in use (`sanad`, `sanad-<sha>`,
  release names, and the app's bundled Agent under an app bundle) carrying the
  daemon/start role.
- `isProcessAlive` answers only whether a process exists; callers that require
  an Agent owner combine it through `isAgentProcessAlive`.
- When a process command cannot be read, `isAgentProcessAlive` keeps today's
  answer (alive for a live PID): a false stale record would let a second Agent
  start on the same Home, which is worse than a wait.
- Keep the package Pure Dart and independent of presentation, Home state, and
  agent execution domains. Never read a Sanad Home or spawn a Sanad runtime.

## Platform Boundary
- POSIX reads `ps -ww -p <pid> -o lstart= -o command=` under `LC_ALL=C`.
- Windows reads the process command line through one CIM query.
- Unsupported or failing platform reads return null (identity unreadable)
  rather than a fabricated command.
