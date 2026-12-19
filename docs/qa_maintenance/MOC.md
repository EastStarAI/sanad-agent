---
title: "خارطة الجودة والدعم والصيانة"
description: "فهرس وخارطة خطط الفحص وحالات الاختبار، أدلة حل المشكلات التقنية، ودعم التشغيل وصيانة المنصة."
---

# QA, Support & Maintenance Map of Contents (MOC)

This directory owns the specifications of test cases, manual validation flows, troubleshooting checklists, and technical runbooks.

> [!IMPORTANT]
> **Strict Separation Rule:**
> - **No Coding Contracts:** Coding rules and subdirectory constraints reside exclusively inside `<subproject>/AGENTS.md` files.
> - **No Action Commands:** Terminal execution and testing commands reside exclusively inside `.agent/skills/` files.
> - This folder must strictly contain static QA scenarios, verification steps, and system recovery runbooks.

## Active Specifications

- [Test Suite Performance and Ownership QA](test_suite_performance_qa.md): Package boundaries, deterministic timer/event testing, hotspot thresholds, and subprocess/port integration classification for Agent, Client, and `sanad-dev` suites.
- [Client Incremental Assistant Markdown Rendering QA](client_incremental_markdown_rendering_qa.md): Block-rendered live Markdown contracts, symmetric probe, red-before evidence, focused verification, fallback/work accounting, and the open measurement merge gate.
- [Local Test Queue QA](local_test_queue_qa.md): Local merge-gate verification for FIFO state, lock reclaim, lane selection, candidate merge conflicts, CAS advance, flakes, and capacity-based concurrency.
- [Agent Turn Startup Performance QA](agent_turn_startup_performance_qa.md): Metadata-only admission, atomic root-message append, revision-validated history reuse, and Windows long-session latency coverage.
- [Flutter VM Driver CLI QA](flutter_vm_driver_cli_qa.md): Static, managed-runtime, live interaction, and platform compatibility coverage for agent-driven Flutter control.
- [Jev Sanad UI Automation](jev_sanad_ui_automation.md): Safety boundary and verification matrix for the Client Tester-owned conversation runner with narrow Jev verification.
- [Bundled Product Skills QA](bundled_product_skills_qa.md): Deterministic one-file embedding, SANAD_HOME install/update/remove, customization safety, fast startup, and release-artifact coverage.
- [Third-Party Skills Install QA](third_party_skills_install_qa.md): `sanad skills add/remove/update` source parsing, archive safety, provenance, bundled/hand-copied collisions, and scope precedence for user-installed skills.
- [Local Gateway and Sanad Home Security QA](local_gateway_and_sanad_home_security_qa.md): Authentication, Host/Origin rejection, secure writes, legacy migration, restart, Windows ACL, and worktree isolation coverage.
- [Memory Tool Reliability QA](memory_tool_reliability.md): Regression coverage for compact results, atomic batches, drift recovery, bounded retries, content safety, and frozen snapshots.
- [View Image Tool QA](view_image_tool_qa.md): Regression coverage for secure image loading, user attachment admission, composer/timeline/edit UX, local/remote media hydration, multimodal codecs, recovery, pruning, and binary-safe projections.
- [Runtime Source Switch QA](runtime_source_switch_qa.md): Regression coverage for requester-scoped pair selection, multi-runtime isolation, retained runtime identity, target conflicts, and full-pair rollback.
- [Agent Update Trust and Auto-Pairing QA](agent_update_trust_and_auto_pairing_qa.md): Typed trust stages, sanitized diagnostics, recovery guidance, stopped-agent compatibility, Client–Agent auto-pairing, and isolated Test Home live scenarios.
- [Release Verification Matrix](release_verification.md): Local and hosted evidence required for release identity, signing, installation, update, rollback, supply-chain safety, and post-release Production surface verification.
- [Community Governance QA](community_governance_qa.md): Static and live verification for labels, templates, skills, protected CI, Discord routing, and repository governance.
- [Conversation Cache Recovery QA](conversation_cache_recovery_qa.md): Local cache, draft, reconnect, and restart recovery coverage.
- [Cross-Transport Delivery Presence QA](cross_transport_delivery_presence_qa.md): Assertion-bound Local membership, fail-safe Agent Cloud-egress leases, route transitions, and canonical event-id deduplication.
- [Mobile Session and Resume Recovery QA](mobile_session_resume_recovery_qa.md): Typed refresh outcomes, foreground resume, stale-cache continuity, and authoritative mobile conversation resynchronization.
- [Desktop Authentication Exchange QA](desktop_authentication_exchange_qa.md): Bidirectional login, refresh, logout, reconnect, and credential-free Local Gateway exchange coverage.
- [Account Sessions and Devices QA](account_sessions_devices_qa.md): Account Client-session and Agent inventory presentation, hardware/account identity boundaries, cancellation, revocation, compact layout, and restart coverage.
- [Device Name Editing QA](device_name_editing_qa.md): Device rename validation, synchronization, and failure coverage.
- [Dictation Model Download Acceptance](dictation_download_acceptance.md): Bounded heap during a model install, install truth across a sheet reopen and a device switch, an interrupted Range resume, a joined second press, and a refused full volume.
- [Provider Account Usage Limits QA](provider_account_usage_limits_qa.md): Regression coverage for instance isolation, capability discovery, freshness, stale responses, and usage-card presentation.
- [Provider-Aware Thinking Mode QA](provider_aware_thinking_mode_qa.md): Model-scoped thinking controls, fail-closed unknown routes, payload parity, and composer selector states (Task 43).
- [LM Studio Native Reasoning Discovery QA](lm_studio_native_reasoning_discovery_qa.md): Exact native `GET /api/v1/models` reasoning discovery, declared-descriptor delivery, unchanged Chat `reasoning_effort` bodies, and fail-closed absent/malformed/ambiguous evidence.
- [NVIDIA NIM Native Thinking Wire QA](nvidia_thinking_wire_qa.md): Hosted NIM per-model thinking contracts, typed `chat_template_kwargs` toggles, wire-dialect boundaries, and the self-hosted-only Qwen declaration.
- [OpenRouter App Attribution QA](openrouter_app_attribution_qa.md): Exact app-attribution headers, sync/stream propagation, bearer-auth preservation, and provider-isolation coverage.
- [Provider-Compatible Projection QA](provider_projection_qa.md): Per-request reasoning/state projection across Chat, Codex Responses, Anthropic and Ollama, same-model replay, data-driven route echo policy, pre-dispatch history rejection, request-dump credential masking, and the pending DeepSeek live probes P1–P5.
- [Codex Prompt-Cache Affinity QA](codex_prompt_cache_affinity_qa.md): Codex Responses `prompt_cache_key` stability, GitHub-only host exclusion, xAI raw-body support, chatgpt.com affinity-header parity, and the owner-accepted live retention sample with routing and retention kept as separate criteria.
- [OpenRouter Reasoning Discovery QA](openrouter_reasoning_discovery_qa.md): Bounded aggregator finite-effort declaration discovery from documented model metadata into the declared descriptor and the exact Chat `reasoning` envelope, with provider-identity recognition and fail-closed missing/malformed/ambiguous evidence.
- [Message Edit and Retry QA](message_edit_retry_qa.md): Coverage for inline editing, idle-boundary ordering, side-effect and steer-drop confirmation, root-turn identity, navigation cancellation, and current route selection.
- [Conversation Fork QA](conversation_fork_qa.md): Coverage for materialized fork, lineage, parent/child independence, and delete behavior.
- [Remote Device Control QA](remote_device_control_qa.md): Gate-linked pass/fail coverage for remote Agent update, restart, managed workspaces, and redacted MCP management, starting from the current cloud freeze.
- [Remote Workspace Folder Management QA](workspace_folder_management_qa.md): Coverage for local native picker continuity and the confined remote workspace picker.
- [Remote MCP Management Boundary QA](remote_mcp_management_qa.md): Coverage for cloud MCP configuration admission, redaction, confirmation tickets, local continuity, and preserved MCP tool use in cloud-origin turns.
- [Workspace Identity and Change Path QA](workspace_identity_relocation_qa.md): Coverage for UUID migration, missing folders, scoped Settings routing, display rename, path repair, cache reconciliation, and live remote Change Path tooling notes.
- [Live Context Usage Indicator QA](live_context_usage_indicator_qa.md): Regression coverage for exact latest-provider values, cached-input visibility, tool-loop updates, session isolation, and history restoration.
- [Session Title Generation QA](session_title_generation_qa.md): Regression coverage for background first-exchange title generation, atomic placeholder ownership, stale-result rejection, and client synchronization.
- [Conversation Event Live/History Parity QA](conversation_event_parity_qa.md): Focused coverage for model-step segmentation, tool identity, opaque event IDs, and canonical history hydration.
- [Conversation Navigation Recovery Matrix](conversation_navigation_recovery_matrix.md): Recovery coverage for history, deep links, atomic loading, deletion fallback, stale responses, and restart restoration.
- [New Conversation, Composer, and App Bar QA](new_conversation_composer_app_bar_qa.md): Focused validation for Plan 32d composition, device-scoped draft recovery, canonical cleanup, responsive composer controls, iOS interactive keyboard dismissal, deliberate mobile tap-outside dismissal with desktop unchanged, keyboard-inset tail pinning, and atomic App Bar presentation.
- [Device Workspace Sidebar QA](device_workspace_sidebar_qa.md): Focused validation for the Plan 32c device-scoped sidebar including cache-first rendering, pagination, live ordering, responsive drawer behavior, and accessibility expectations.
- [Plan 29 Provider Setup Regression Matrix](provider_setup_plan29_regression_matrix.md): Regression coverage for instance-first provider setup, model refresh races, default-instance onboarding, shared cache/recent behavior, and runtime-ready signaling.
- [Plan 30 Runtime Recovery Matrix](plan30_runtime_recovery_matrix.md): Focused coverage for runtime notice hydration, daemon-authoritative provider/model confirmation, multi-client recovery synchronization, and never-trapped-session flows.
- [Plan 50 Cancellation Regression Matrix](plan50_cancellation_regression_matrix.md): Provider interruption, shell process-tree cleanup, durable cancelled terminals, and client live/history parity for Stop.
- [Task 31 Authoritative Session State QA Matrix](task31_authoritative_session_state_matrix.md): Coverage for the seven durable execution states, per-session attention isolation, reconnect ordering, stop/run races, and visible route failover deduplication.
- [Task 36 Authoritative Steer, Queue, and Stop Recovery QA Matrix](task36_authoritative_steer_queue_stop_recovery_matrix.md): Coverage for daemon-owned delivery classification, raw request-id parity, pending-steer cancellation races, queue mutations, lossless Stop draft recovery, and first-writer restart claims.
- [Agent State Database Maintenance QA](agent_state_database_maintenance_qa.md): Run/skip/fail matrix for startup orphan cleanup, 14-day terminal work-item prune, and thresholded VACUUM of state.db.
- [CLI Session Observability & Safe Intervention QA](cli_session_observability_intervention_qa.md): Regression and verification coverage for daemon-backed CLI session listing, authoritative inspection, explicit question answering, ordinary tool permission decisions, cross-session safety, and scoped termination.
- [Windows Client TLS Trust Troubleshooting](windows_client_tls_trust_troubleshooting.md): Diagnosis and remediation for a Windows Client whose release-host certificate chain is refused locally — interception roots, extra CA bundles, clock skew, out-of-band install, and the closed verification boundary.
