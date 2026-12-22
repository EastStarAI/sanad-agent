---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 40
estimate_time: 60m
estimate_rationale: "S by one build-script/build-setting fix; weight 2 by the release-build proof on two architectures."
---

## Goal

A macOS release build of the Client completes again on this Mac (macOS 27,
Xcode 27, rustc 1.92): the Rust pod `super_native_extensions` (cargokit) no
longer fails with `error[E0463]: can't find crate for proc_macro_error_attr`
while compiling `proc-macro-error 1.0.4`.

## Locked decisions and scope

- Find and prove the real cause first; repair only after proving it by
  switching that one thing.
- Machine-only cause: an environment value inside
  `scripts/local_primary/build_macos.sh`. Cause shared by every machine with
  this Xcode: the place where the Client's release build is defined.
- No edit in `~/.cargo`, `~/.pub-cache`, or the Flutter SDK; no toolchain
  install or upgrade.
- Never sign, never touch the Keychain or `~/.sanad-signing`, never run the
  script's codesign steps, never print the environment.

## Gates

### G0 - Discovery
- [x] Read the failing build path: `scripts/local_primary/build_macos.sh` ->
      `client/release/macos/build_macos_dmg.sh` -> Xcode/cargokit.
- [x] Reproduce with the smallest command that still fails
      (`fvm flutter build macos --release` unsigned, or cargo alone).

### G1 - Cause proof
- [x] State the cause with the failing artifact and why only release fails.
- [x] Switch only that one thing and show the build passes.

### G2 - Repair
- [x] Apply the smallest repair at the owning place.
- [x] Document the durable reason where it belongs.

### G3 - Proof
- [x] Unsigned release build ends with its duration for both architectures
      the script needs.

## Acceptance Criteria

- [x] The unsigned release build completes, and a log records its duration.
- [x] Known limit, accepted by the coordinator: equivalent output on toolchains without this fault was not verified. The override only keeps symbols that Xcode strips itself; the GitHub release run is the first check there.
- [x] No signing, Keychain, `~/.sanad-signing`, running Sanad or `~/.sanad`
      access happened.

## Definition of Done

- [x] Analyzer only if Dart changed; landing checks run.
- [x] Owning documentation updated in the same commit.
- [x] One local commit, no push.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 17.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-257-release-build] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.3 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 21.3m wall; lines 40 vs 77; weight 2 vs -; review rounds 1
