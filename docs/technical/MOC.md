---
title: "خارطة المعمارية والرمز التقني"
description: "فهرس وخارطة وثائق المعمارية البرمجية، تصميم قواعد البيانات، وواجهات برمجة التطبيقات."
---

# Technical & Code Map of Contents (MOC)

This directory owns the technical specifications of "HOW" the system is structured (REST APIs, socket events, database structures, and third-party SDK blueprints).

> [!IMPORTANT]
> **Strict Separation Rule:**
> - **No Coding Contracts:** Coding rules and subdirectory constraints reside exclusively inside `<subproject>/AGENTS.md` files.
> - **No Action Commands:** Terminal execution and testing commands reside exclusively inside `.agent/skills/` files.
> - This folder must strictly contain static architectural specifications and system interfaces.

## Active Specifications

- **[Flutter VM Driver CLI Architecture](flutter_vm_driver_cli.md):** Driver-enabled Client instrumentation, standalone CLI boundary, deterministic selectors, and VM Service safety.
- **[Local Gateway and Sanad Home Protection](user_data_protection_and_minimization.md):** Authenticated desktop-only loopback transport, credential delivery, secure filesystem roots, legacy migration, and worktree isolation.
- **[Agent Interface and Runtime Architecture](agent_interface_runtime.md):** Gateway routing, active-run orchestration, recovery, and Sanad protocol translation.
- **[Client Portal Authentication](client_authentication.md):** Portal-owned login, polling-token secrecy, refresh, and local credential persistence.
- **[Desktop Authentication Exchange](desktop_authentication_exchange.md):** Credential-free live reconciliation between a native Flutter client and its local daemon through the shared auth document.
- **[Hosted Services Boundary](hosted_services_boundary.md):** Public/private ownership, supported local and cloud modes, and compatibility rules for EastStar AI hosted services.
- **[Client Local Daemon Control](client_local_daemon_control.md):** Source/standalone lifecycle ownership and worktree-aware endpoint resolution.
- **[Release and Update Architecture](update_architecture.md):** Shared release manifest, agent replacement ownership, first-install bootstrap, client self-update, and Appcast trust boundaries.
- **[Client Conversation Navigation Runtime](client_conversation_navigation.md):** Device-scoped sidebar projection, atomic history swaps, and deletion fallback.
- **[Client Conversation Cache Schema](client_conversation_cache_schema.md):** Device-scoped local cache, drafts, destinations, and recovery data.
- **[Device Runtime Settings Protocol](device_runtime_settings_protocol.md):** Client/daemon settings commands, ownership, validation, and synchronization.
- **[Workspace Tool Control](tool_groups.md):** The agent-level baseline and per-workspace narrowing, the versioned document, catalog and executor enforcement, the tool-control protocol, and the device/workspace capability surfaces.
- **[Web Search Runtime](web_search_runtime.md):** Daemon-owned providers, DuckDuckGo redirect normalization, fallback behavior, and SSRF filtering.
- **[Image Generation Runtime](image_generation_runtime.md):** Agent-only Codex image binding, trial switch, `generate_image` contract, safe failures, recovery, and the owner live trial.
- **[Message Turn Replay Protocol](message_turn_replay_protocol.md):** Latest-root-turn identity, soft rewind, authoritative idle boundary, steer exclusion, and route payload contract.
- **[Session Fork Protocol](session_fork_protocol.md):** Daemon-authoritative materialized fork, lineage, atomic prefix copy, and idle child admission.
- **[Run Cancellation and Process Ownership](run_cancellation_and_process_ownership.md):** Run-scoped Stop, provider/tool interruption, process containment, bounded cleanup, and live/history terminal parity.
- **[Multimodal Tool Results and View Image](multimodal_tool_results_and_view_image.md):** Typed tool results, secure user attachments, tool-chosen image inspection, local/remote conversation media, provider translation, durability, and binary-safety boundaries.
- **[Background Terminal Task Runtime](background_terminal_task_runtime.md):** Durable task ownership, atomic shell handoff, PTY supervision, cursor replay, typed wake admission, secure input, and lifecycle recovery.
- **[Remote Device Control Protocol](remote_device_control_protocol.md):** Typed remote update, restart, admission errors, and correlation rules shared by local and cloud transports.
- **[Remote CLI Relay Protocol](remote_cli_relay_protocol.md):** Typed protocol commands, streamed output, execution seam, and boundaries for remote Sanad CLI relay.
- **[Remote Device Control Threat Model](remote_device_control_threat_model.md):** Trust boundaries, hosted ownership evidence, MCP payload handling, managed workspace roots, and gate-linked pass/fail tests for remote update, restart, workspaces, and MCP.
- **[Remote Workspace Folder Mutation Protocol](workspace_folder_mutation_protocol.md):** Managed-root remote workspace create, constrained browse, and confirmation-gated folder mutations.
- **[Workspace Identity, Rename, and Change Path Protocol](workspace_identity_protocol.md):** Stable UUID identity, missing-folder projection, scoped Settings routing, display rename, and path repair.
- **[Clarification Answer Payload](clarification_answer_payload.md):** The `answer` shape of a `system_ask_user` decision on the shared gateway envelope, its Client and CLI producers, the Client's tolerant render of every recorded shape, and the no-migration rule for stored rows.
- **Hosted data boundary:** The optional hosted service owns only the account, device-inventory, and usage data described in [Hosted Services Boundary](hosted_services_boundary.md); agent workspaces and conversations remain local.
- **[مواصفات قاعدة البيانات المحلية للوكيل | Local Agent Database Schema Spec](agent_database_schema.md):** تفاصيل وتصميم جداول قاعدة البيانات المحلية (SQLite - state.db) التابعة للوكيل sanad-agent لحفظ الجلسات وتفاصيل التعليق.
- **[بروتوكولات الاتصال ونظام نقل الأحداث | Communication Protocols & Event Flow Spec](communication_protocols.md):** توثيق شامل للاتصال الهجين وسوكت الأحداث، ومهام الانتظار والتوجيه والتعليق البرمجي.
- **[Context Compaction Architecture](context_compaction.md):** Durable goal-preserving compaction ownership, vocabulary, wire-safety rules, and prototype retirement boundary (Plan 53).
- **[معمارية تشغيل الوكيل المحلي | Local Agent Runtime & Prompt Assembly Spec](agent_runtime.md):** شرح معمارية تشغيل الوكيل المعتمد على لغة Dart، وترتيب موجه النظام والتحقق الأمني الذاتي.
- **[Experimental Realtime Voice](voice_streaming.md):** Current Gemini Realtime transport, audio, interruption, and capability boundaries.
- **[Read Aloud Spoken Text](read_aloud.md):** Pure-Dart conversion of a reply's drawn blocks into spoken sentences addressed by character offsets into one visible-text string per block (with skipped ranges, shared with the later highlighting), including what is read or skipped, sentence boundaries, and the linear cost.
- **[بروتوكول إعداد مزودي LLM والتخزين | Provider Protocol & Storage Spec](provider_protocol.md):** أوامر socket لإعداد المزودين، حالة المصادقة، التخزين المنفصل لـ OAuth tokens، وفصل configured عن runtime_ready.
- **[مواصفات نظام التصميم والمكونات المرئية للمشاريع | Design System & UI Spec](design_system.md):** توثيق شامل للألوان، الخطوط، الهيكل البنائي والواجهات التفاعلية المشتركة لمشاريع Sanad.
