# Interface Platforms Contract

## Scope
This contract applies to `agent/lib/interfaces/platforms/`.

## Platform Lifecycle
- Every platform implements the common initialize, dispose, event stream, descriptor, and response-delivery boundary.
- Platform adapters remain asynchronous and non-blocking.
- A platform initialization or send failure is isolated from other adapters and the daemon event loop.
- Platform-specific auth, reconnect, framing, and capability advertisement stay in the adapter and do not leak into shared runtime orchestration.

## Gateway Routing
- `GatewayManager` routes exclusively from typed delivery policy and captured origin, never event-name switches or hardcoded platform ids.
- Origin delivery targets one known platform and fails closed when unknown.
- Platform-family delivery reaches every adapter in that family; local and cloud Sanad transports converge through this scope.
- Hardware delivery requires family plus target hardware and never falls back to family broadcast.
- External families remain origin-scoped and never enter Sanad-client synchronization.
- User echoes are runtime-authoritative and delivered only to platform adapters that explicitly accept them.

## Local and Cloud Independence
- The cloud Sanad platform is an outbound adapter responsible for cloud registration, refresh, reconnect, and remote capability advertisement.
- The local daemon platform is an inbound loopback server using a configured dynamic port.
- Keep local and cloud adapters independently startable and disposable.
- Preserve hardware id separately from backend-assigned device id on every cloud event.
- The local adapter tracks authenticated Local Client instance ids in memory only and always attempts Local dispatch. It never publishes Local membership to the cloud. The cloud adapter alone consumes the Gateway-authored Cloud-recipient lease; missing, invalid, stale, or expired state enables Cloud egress.
- Initial cloud pairing sends the UI-issued pairing token with an
  agent-generated durable device token. Persist the proposed durable token
  before registration, finalize it only after success, and never log either
  credential.
- Echo requested device/hardware identity on local responses so device-scoped client streams remain coherent.

## Suspension Delivery
- Suspension delivery derives from captured run origin and typed policy, not transient session channels.
- The first valid response claims resolution; late or concurrent responses receive an authoritative already-resolved outcome.
- Lost in-memory waiters fall back to persisted suspension recovery rather than dropping replies.
- Platform-owned tools execute through platform call/result contracts and never masquerade as local daemon tools.

## Voice Boundary
- Voice platforms delegate channel/provider/engine implementation to infrastructure owners.
- Voice-generated conversation events retain canonical run, model-step, tool-call, and event identity.
- Voice transport failure remains isolated from text command and delivery paths.

## Terminal Elicitation
- Interactive terminal surfaces share `CliElicitationPrompt` and `CliElicitationFieldParser` under this boundary: bounded plain-English rendering of server text, schema validation through `McpElicitationDecision`, re-prompt on invalid values without echoing rejected input, control words for decline/cancel, and EOF mapping to decline.
- Secret-marked fields use the terminal's hidden-input path; typed values are never echoed, written to history, or included in prompts/output. The interactive REPL's line reader must suppress redraw, history, and character echo for secret reads.
- Valid non-interactive headless and REPL requests stay pending and emit `cliElicitationPendingNotice` naming the request id, sanitized connector, session id, and `sanad session permission ... --elicitation-action accept|decline|cancel [--elicitation-content '<json>']`; they are never guessed or auto-declined. The notice goes to stderr when not `--quiet`, so one-shot `--json` keeps stdout as a single result envelope. The pending run stays attached: schema-valid enum/text content submitted through the session permission command resumes the MCP call and the run observes the completed tool and turn, while invalid content such as an unknown enum value is refused with a message naming the allowed values (never echoing the submitted value) and the request remains pending. Malformed requests decline fail-closed, and an unrenderable non-interactive in-process CLI request declines fail-closed without accepting because that legacy surface has no daemon/gateway intervention channel to make a pending request answerable.
- The daemon's full-access zero-field auto-accept is not decided here: terminal surfaces only present or defer validated requests and submit explicit `elicitation_action`/`elicitation_content` responses.
