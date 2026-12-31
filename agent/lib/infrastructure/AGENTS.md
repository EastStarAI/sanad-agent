# Agent Infrastructure Contract

## Scope
This contract applies to `agent/lib/infrastructure/`.

## Ownership
- Implement OS/platform and voice infrastructure behind domain-owned interfaces.
- Keep platform detection, filesystem permissions, process integration, and vendor transport details out of engine and presentation-neutral runtime owners.
- Infrastructure implementations must not become sources of provider, session, capability, or protocol truth.

## Platform Safety
- Normalize host-specific path, shell, permission, and service behavior behind typed abstractions.
- Preserve owner-only secret/auth permissions where the platform supports them and use equivalent user-restricted ACLs on Windows.
- Keep local services bound to configured loopback endpoints and dynamic ports.
- Do not infer remote filesystem roots or shell semantics from the client platform.

## Voice Infrastructure
- Keep transport channels separate from realtime voice-provider implementations and from the voice engine.
- Local and cloud channels carry equivalent audio/control semantics without embedding conversation ownership.
- Preserve canonical run, model-step, tool-call, and event identities when voice activity produces conversation events.
- Voice transport failure must not terminate text interfaces or the daemon event loop.
- Read-aloud (TTS) lives in `tts/`: one small `TtsEngine` boundary, the wire owner (`egyptian_tts_protocol.dart`: byte-capped lines and typed frame validation), the process owner (`egyptian_helper_session.dart`: spawn to reap with one teardown path), the pinned voice package catalog (`tts_voice_catalog.dart`: one row per target, address and digest empty until hosted), the package store (`tts_voice_store.dart`: resumable download through the shared `stt/artifact_transfer.dart`, hand-checked redirects to the pinned repository and its asset hosts, digest check before any unpack, post-unpack folder/link/size checks and required executables, free space, one change at a time with per-target staging and rollback restore, atomic replace, delete) and the Egyptian worker that runs the GPL-3.0 helper as a separate process. The worker has explicit states (`stopped`, `starting`, `ready`, `stopping`), waits every request on the shared ready future, drops a cancel of an unsent request locally, enforces the stdout line cap and the progress watchdog, and never sends inherited environment. The helper folder is `ModelAwareRuntimePolicy.ttsEgyptianHelperDir` (`tts.egyptian_helper_dir`) when typed, else the folder the installed package for this device lives in; a missing folder is the typed `not_installed` state. The daemon exit path calls `EgyptianTtsWorker.closeStarted()`, which closes only built workers and is bounded by `egyptianTtsExitCloseTimeout`; a package replace or delete instead calls `withPackageStopped`, which keeps the matching managed helper stopped during the file change and leaves the worker usable for the next sentence. Dictation and voice share the transfer/free-space owner, never a copy.
- Detailed codec, sampling, and channel design belongs to `docs/technical/voice_streaming.md`; the read-aloud helper protocol and licence border belong to `docs/technical/read_aloud.md`.
