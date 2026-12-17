# Durable Runtime State Contract

## Scope
This contract applies to `agent/lib/evolution/db/runtime/`.

## Aggregate Owners
- `SessionWorkItemRepository` owns durable work-item CRUD, FIFO claim, transitions, route rewrites, orphan-row SQL, terminal-row prune SQL, and cancellation. It exposes identity discovery plus bounded conditional delete batches; post-ready timing, idle gating, and retention policy belong to `AgentStateMaintenanceService`, not this aggregate.
- `RuntimeNoticeRepository` owns persisted runtime notices and hydration.
- `PendingInputRepository` owns pending-steer lifecycle (including ordered `attachment_ids` and read-time public `attachments` descriptors projected from exact session/admission staged rows), durable send-now receipts (`session_pending_steer_send_now_receipts`), and durable stop draft-recovery outcomes (`user_stop`, `daemon_restart`, `pending_delete`); pending steers are not work items.
- `RuntimeStateCleanup` composes cross-table session cleanup through owning repositories on the shared connection.
- `LegacyRuntimeStateMigrator` is migration compatibility only; new production work never enters legacy suspended/pending tables.

## Transition Graph
- Validate explicit work transitions rather than accepting any matching current state.
- Queued may become running or resuming; running may become waiting, blocked, completed, or queued during restart recovery; waiting/blocked may become resuming; resuming may become completed, waiting, or blocked.
- Every non-terminal state may become cancelled through Stop or owned cleanup. Same-state writes are metadata-only idempotent transitions; terminal states cannot leave themselves.
- Waiting and blocked remain active recovery states and cannot transition directly to completed without a claimed resume owner.
- Terminal self-transitions may be idempotent only where the aggregate contract permits.

## Admission and Commit
- `SessionExecutionStateCoordinator` owns atomic running-or-queued admission and terminal commit.
- Admission reads active durable work and inserts the next work item in one transaction.
- Terminal commit validates session, work item, run id, generation, and expected running/resuming state before assistant persistence and completion.
- Cancelled tool terminalization validates the same owner and commits checkpoint output plus history message in one transaction; a completed tool or repeated/stale writer is a no-op.
- Rich-result promotion validates session/work/run/generation/tool identity and exact typed-result equality, then persists one canonical tool message, bumps history revision, removes the suspended checkpoint, and removes only that `completed_tool_results_v2` entry in one transaction. A retry succeeds idempotently only when the same typed result is already durable; stale owners, missing snapshots, or divergent results do not mutate history.
- Stop commits work cancellation before its acknowledgement, but may defer publishing the resulting idle/queued snapshot until cancelled tool terminals and `stopped` have been delivered.
- Suspended Ask User or permission decisions, their durable payload, and waiting/blocked-to-resuming ownership transition commit in one transaction. Startup may reclaim a `decision_ready` checkpoint exactly once under the same work owner.
- Stale claims and stale terminal commits are no-ops.

## Queue, Steer, and Recovery
- Queue promotion/deletion, route rewrite, pending-steer creation, and execution-snapshot recomputation commit through aggregate ownership.
- Every non-idle execution snapshot preserves the representative work item's accepted-turn start across queued, running, waiting, blocked, resuming, and stopping states; payload observations derive elapsed wall time from that stable start without revising authoritative state.
- Queue-to-steer promotion never creates a second active work item.
- Pending-steer revisions validate run and generation; history persistence, delivered message/turn identity, causal anchor, history revision, delivery mode, ordered attachment claim, and the delivered transition commit atomically. Only delivery failure may return delivering to pending. Attachment-bearing auto-intent steers claim staged `user_attachments` into the `root_turn` row inside the owning transaction; any claim mismatch rolls the whole transaction back, leaves the steer pending, and keeps the active turn answering while text-only semantics stay unchanged. Queue-to-steer copies ordered ids from the durable work-item `eventMetadata.payload.attachment_ids`. Active snapshots and lifecycle records project ordered public `attachments` descriptors from those staged rows without exposing paths or bytes.
- Admission allocates and persists a canonical pending-steer `message_id`; new deliveries stamp `delivery_mode = 'user_row'`, and atomic send-now promotion stamps `delivery_mode = 'user_row'` plus `send_now_request_id`. Pre-existing null-`message_id` rows are not backfilled: direct blank/unknown targeting resolves `not_found` without mutation, while sibling promotion allocates a fresh UUID and delivers them as ordinary root rows in the shared batch turn.
- `PendingSteerSendNowCoordinator` owns one transaction that composes checked cancelled tool terminals (`cancelled`/`user_stop`), active-work cancellation, FIFO sequence shifting, promotion of every pending steer into separate root user rows in `received_at ASC, request_id ASC` order sharing one fresh batch `turn_id` with `root_precommitted: true` and `history_revision` metadata, one anchor-owned promoted queued work item ahead of older queued work, execution-snapshot recomputation, and one durable `(session_id, request_id)` receipt. Any failure rolls back all of it so pending rows remain retryable; no-op/error outcomes mutate nothing and write no receipt. Its `finalizeInterruption` method commits cancelled tool terminals, cancels captured active work items, and recomputes the snapshot when promotion does not commit after an interruption; an unexpected cleanup failure retries minimal cancellation/recomputation in a fresh transaction so guards cannot stick. `PrecommittedRootRelease` clears the batch's `root_precommitted` markers in place (same row ids/order, one history-revision bump) whenever the batch work item is cancelled, deleted, transitioned terminal, or dropped by cleanup once no member request id retains non-terminal work, and later turns reconcile orphaned markers against durable non-terminal work.
- `StopDraftRecoveryCapture` owns atomic Stop draft-recovery capture and pending-steer delete capture: Stop excludes already-promoted batch roots from recovered items while still cancelling their work and releasing `root_precommitted`; `capturePendingSteerDelete` composes pending-steer cancel and, only for a winning `cancelled` outcome with a non-empty `recovery_owner_token`, saves a `pending_delete` outcome keyed by the cancel command request id with one `pending_steer` item and no outcome otherwise. `PendingInputRepository.acknowledgeStopOutcome` requires the private token for `user_stop` and `pending_delete`, and `findUnacknowledgedForSession` redelivers unacknowledged outcomes on history load. Stop, pending-delete, recovered-item append, and `reconcileAfterRestart` attach additive `attachments` descriptors from `recoveryAttachmentsForAdmission` (only `staged` rows, ordered `created_at` then `attachment_id`); recovered pending rows preserve `attachment_ids`, recovery never claims staged rows or resends input, and text-only outcomes omit the field.
- Exact send-now retries return the stored receipt without mutation; reusing a receipt request id for a different target returns `request_conflict`; receipts cascade with session deletion.
- Restart treats a delivering steer as delivered only when durable history contains its raw request id; otherwise pending/delivering becomes draft recovery. Promoted send-now rows are terminal delivered history and are never re-sent.
- Draft-recovery outcomes remain durable until the owning client acknowledges them; `pending_delete` outcomes survive restart as ordinary unacknowledged rows and are returned by history until token acknowledgement.
- Never log pending-steer text; stored receipts exclude text and secrets.

## Route and Failover
- Route rewrite covers every non-terminal work item.
- Automatic failover atomically validates current owner, notice, request, and expected provider before claiming resuming and rewriting session/work routes.
- Snapshot provider display names into durable route transitions so history remains readable after provider rename/delete.
- Automatic failover persists the caller-supplied `anchor_message_id` in the same transaction as the transition; the coordinator never reads the `messages` table itself.
