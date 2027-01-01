package com.eaststarai.sanad

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SanadPushBridgeCoreTest {
    private class FakeSink {
        val events = mutableListOf<Map<String, String>>()
        fun success(event: Map<String, String>) {
            events.add(event)
        }
    }

    @Test
    fun boundedTapFifoPreservesUnackedTapsAcrossDetachAndIgnoresStaleAck() {
        val core = SanadPushBridgeCore<Any, FakeSink>(maxPendingTaps = 2)
        val engine1 = Any()
        val binding1 = core.attach(engine1) {}!!
        val sink1 = FakeSink()
        core.onListen(binding1, sink1)

        val (tap1, liveSink1) = core.enqueueInteraction(
            mapOf("sanad_envelope" to """{"n":1}"""),
            actionId = "open",
        )
        liveSink1?.success(tap1)
        val (tap2, liveSink2) = core.enqueueInteraction(
            mapOf("sanad_envelope" to """{"n":2}"""),
            actionId = "open",
        )
        liveSink2?.success(tap2)

        assertEquals(2, sink1.events.size)
        val tap1Id = tap1[SanadPushBridgeCore.tapIdKey]!!
        val tap2Id = tap2[SanadPushBridgeCore.tapIdKey]!!

        // Detach after first is delivered but before acknowledgement.
        assertTrue(core.detach(engine1))
        assertFalse(core.ackInteraction(binding1, tap1Id))

        val engine2 = Any()
        val binding2 = core.attach(engine2) {}!!
        assertTrue(core.onListen(binding2, FakeSink())!!.isEmpty())

        // Stale ack from old engine cannot remove an unhandled tap.
        assertFalse(core.ackInteraction(binding1, tap1Id))
        val drained = core.takePendingInteractions(binding2)!!
        assertEquals(listOf("""{"n":1}""", """{"n":2}"""), drained.map { it["sanad_envelope"] })
        assertEquals(listOf(tap1Id, tap2Id), drained.map { it[SanadPushBridgeCore.tapIdKey] })

        assertTrue(core.ackInteraction(binding2, tap1Id))
        assertTrue(core.ackInteraction(binding2, tap2Id))
        assertTrue(core.takePendingInteractions(binding2)!!.isEmpty())

        // Replacement engine sees no replay of acknowledged taps.
        val engine3 = Any()
        val binding3 = core.attach(engine3) {}!!
        assertTrue(core.takePendingInteractions(binding3)!!.isEmpty())

        // Bound drops oldest when capacity is exceeded.
        core.enqueueInteraction(mapOf("sanad_envelope" to """{"n":3}"""), actionId = "open")
        core.enqueueInteraction(mapOf("sanad_envelope" to """{"n":4}"""), actionId = "open")
        core.enqueueInteraction(mapOf("sanad_envelope" to """{"n":5}"""), actionId = "open")
        assertEquals(
            listOf("""{"n":4}""", """{"n":5}"""),
            core.takePendingInteractions(binding3)!!.map { it["sanad_envelope"] },
        )
    }

    @Test
    fun warmStartDeliversTapAndTokenDirectlyToActiveSinkAndKeepsTapUntilAck() {
        val core = SanadPushBridgeCore<Any, FakeSink>()
        val binding = core.attach(Any()) {}!!
        val sink = FakeSink()
        core.onListen(binding, sink)

        val (interaction, tapSink) = core.enqueueInteraction(
            mapOf("sanad_envelope" to "{}"),
            actionId = "open",
        )
        tapSink?.success(interaction)
        val token = core.recordToken("tok-warm")
        core.activeSinkOrQueue(token)?.success(token)

        assertEquals(2, sink.events.size)
        assertEquals("interaction", sink.events[0]["type"])
        assertEquals("open", sink.events[0]["action_id"])
        assertEquals("token", sink.events[1]["type"])
        assertEquals("tok-warm", sink.events[1]["value"])
        assertEquals("tok-warm", core.currentToken())
        assertEquals(1, core.takePendingInteractions(binding)!!.size)
        assertTrue(core.ackInteraction(binding, interaction[SanadPushBridgeCore.tapIdKey]!!))
        assertTrue(core.takePendingInteractions(binding)!!.isEmpty())
    }

    @Test
    fun recreatedActivityRebindsChannelsAndPreservesQueuedTokenAndUnackedTap() {
        val core = SanadPushBridgeCore<Any, FakeSink>()
        val engine1 = Any()
        val engine2 = Any()
        var engine1Unbound = false
        val binding1 = core.attach(engine1) { engine1Unbound = true }!!
        val sink1 = FakeSink()
        core.onListen(binding1, sink1)

        assertTrue(core.detach(engine1))
        assertTrue(engine1Unbound)

        val rotated = core.recordToken("tok-during-recreate")
        assertNull(core.activeSinkOrQueue(rotated))

        var engine2Unbound = false
        val binding2 = core.attach(engine2) { engine2Unbound = true }!!
        val (_, tapDuringCreateSink) = core.enqueueInteraction(
            mapOf("sanad_envelope" to "{\"a\":1}"),
            actionId = "open",
        )
        assertNull(tapDuringCreateSink)

        val sink2 = FakeSink()
        val flushed = core.onListen(binding2, sink2)!!
        assertEquals(1, flushed.size)
        assertEquals("tok-during-recreate", flushed[0]["value"])
        assertEquals("{\"a\":1}", core.takePendingInteractions(binding2)!!.single()["sanad_envelope"])

        val (liveTap, liveSink) = core.enqueueInteraction(
            mapOf("sanad_envelope" to "{\"a\":2}"),
            actionId = "open",
        )
        liveSink?.success(liveTap)
        assertEquals(1, sink2.events.size)
        assertTrue(sink1.events.isEmpty())
        assertFalse(engine2Unbound)
    }

    @Test
    fun overlappingEngineRecreationDoesNotDetachOrCancelNewEngine() {
        val core = SanadPushBridgeCore<Any, FakeSink>()
        val engine1 = Any()
        val engine2 = Any()
        var engine1Unbound = false
        var engine2Unbound = false

        val binding1 = core.attach(engine1) { engine1Unbound = true }!!
        core.onListen(binding1, FakeSink())

        val binding2 = core.attach(engine2) { engine2Unbound = true }!!
        assertTrue(engine1Unbound)
        val sink2 = FakeSink()
        assertNotNull(core.onListen(binding2, sink2))

        // Late cleanup/cancel/drain from old engine must be ignored.
        assertFalse(core.detach(engine1))
        assertFalse(engine2Unbound)
        assertFalse(core.onCancel(binding1))
        assertNull(core.takePendingInteractions(binding1))

        val token = core.recordToken("tok-engine2")
        core.activeSinkOrQueue(token)?.success(token)
        assertEquals(1, sink2.events.size)
        assertEquals("tok-engine2", sink2.events[0]["value"])
    }

    @Test
    fun withdrawCancelsTheTagTheDispatchUsed() {
        val dispatchTag = SanadPushBridgeCore.notificationTag("sess-1", "permission_request", "req-1")
        val withdrawTag = SanadPushBridgeCore.withdrawTag(
            mapOf(
                "session_id" to "sess-1",
                "kind" to "permission_request",
                "request_id" to "req-1",
            ),
        )

        assertEquals("sess-1:permission_request@req-1", dispatchTag)
        assertEquals(dispatchTag, withdrawTag)
        // Another session or kind is a different notification.
        assertEquals(
            "sess-2:permission_request@req-1",
            SanadPushBridgeCore.notificationTag("sess-2", "permission_request", "req-1"),
        )
        assertEquals(
            "sess-1:user_question@req-1",
            SanadPushBridgeCore.notificationTag("sess-1", "user_question", "req-1"),
        )
        assertNull(SanadPushBridgeCore.notificationTag(null, "permission_request", "req-1"))
        assertNull(SanadPushBridgeCore.notificationTag("sess-1", " ", "req-1"))
        // Without an ask identity nothing is cancelled: a shared prefix could
        // still belong to a newer ask.
        assertNull(SanadPushBridgeCore.withdrawTag(mapOf("session_id" to "sess-1", "kind" to "permission_request")))

        assertTrue(SanadPushBridgeCore.isWithdraw(mapOf("sanad_instruction" to "withdraw")))
        assertFalse(SanadPushBridgeCore.isWithdraw(mapOf("sanad_instruction" to "dispatch")))
        assertFalse(SanadPushBridgeCore.isWithdraw(emptyMap()))
    }

    @Test
    fun lateWithdrawOfAnOlderAskCannotMatchTheNewerAskTag() {
        val first = SanadPushBridgeCore.notificationTag("sess-1", "permission_request", "req-1")!!
        val second = SanadPushBridgeCore.notificationTag("sess-1", "permission_request", "req-2")!!
        assertNotEquals(first, second)

        val lateWithdraw = SanadPushBridgeCore.withdrawTag(
            mapOf(
                "session_id" to "sess-1",
                "kind" to "permission_request",
                // ask-1 resolved after ask-2 was already displayed
                "request_id" to "req-1",
            ),
        )
        assertEquals(first, lateWithdraw)
        assertNotEquals(second, lateWithdraw)
    }

    @Test
    fun deliveredHandlesRoundTripTheTrayTagAndId() {
        val tag = SanadPushBridgeCore.notificationTag("sess-1", "permission_request", "req-1")!!
        val handle = SanadPushBridgeCore.deliveredHandle(tag, 7)

        assertEquals(tag to 7, SanadPushBridgeCore.parseDeliveredHandle(handle))
        val identity = SanadPushBridgeCore.splitNotificationTag(tag)!!
        assertEquals("sess-1", identity.sessionId)
        assertEquals("permission_request", identity.kind)
        assertEquals("req-1", identity.requestId)
        assertNull(SanadPushBridgeCore.parseDeliveredHandle("no-separator"))
        assertNull(SanadPushBridgeCore.parseDeliveredHandle("tag\u0000not-a-number"))
        assertNull(SanadPushBridgeCore.splitNotificationTag("no-kind"))
        assertNull(SanadPushBridgeCore.splitNotificationTag(":permission_request"))
    }

    @Test
    fun deliveredFinishedWorkTagsRoundTripTheirResultKind() {
        // Tray reconciliation reads finished work back by the same tag: a
        // completed result posted while the app slept keeps its kind and
        // request id, so the seen owner can register it on open.
        for (kind in listOf("completed", "failed", "scheduled_result")) {
            val tag = SanadPushBridgeCore.notificationTag("sess-1", kind, "req-9")!!
            val identity = SanadPushBridgeCore.splitNotificationTag(tag)!!
            assertEquals("sess-1", identity.sessionId)
            assertEquals(kind, identity.kind)
            assertEquals("req-9", identity.requestId)
        }
    }

    @Test
    fun locallyPresentedAskIsListedByItsTaggedHandle() {
        // A locally presented ask is listed by its tagged handle whatever id it
        // was posted with: the shared relay id 0 for the native copy, or a
        // numeric id for the plugin fallback. The tag is what a withdrawal
        // cancels.
        val tag = SanadPushBridgeCore.notificationTag("sess-1", "permission_request", "req-1")!!
        val handle = SanadPushBridgeCore.deliveredHandle(tag, 4711)

        val parsed = SanadPushBridgeCore.parseDeliveredHandle(handle)!!
        assertEquals(4711, parsed.second)
        assertEquals(tag, parsed.first)
        assertEquals("req-1", SanadPushBridgeCore.splitNotificationTag(parsed.first)!!.requestId)
    }

    @Test
    fun mixedPushAndPluginActionIngressMatrix() {
        // Mixed push + plugin notification action (cold & warm): action cleared and plugin extras removed.
        for (action in listOf("SELECT_NOTIFICATION", "SELECT_FOREGROUND_NOTIFICATION")) {
            assertNull(
                SanadPushBridgeCore.sanitizeActionForPlugin(hasEnvelopeExtra = true, action = action),
            )
        }
        assertEquals(
            SanadPushBridgeCore.pluginNotificationExtras,
            SanadPushBridgeCore.extrasToRemoveForPlugin(hasEnvelopeExtra = true),
        )
        // Non-plugin launcher action on push intent stays intact.
        assertEquals(
            "android.intent.action.MAIN",
            SanadPushBridgeCore.sanitizeActionForPlugin(
                hasEnvelopeExtra = true,
                action = "android.intent.action.MAIN",
            ),
        )
        // Local-only intents (no sanad_envelope) are untouched.
        assertEquals(
            "SELECT_FOREGROUND_NOTIFICATION",
            SanadPushBridgeCore.sanitizeActionForPlugin(
                hasEnvelopeExtra = false,
                action = "SELECT_FOREGROUND_NOTIFICATION",
            ),
        )
        assertTrue(SanadPushBridgeCore.extrasToRemoveForPlugin(hasEnvelopeExtra = false).isEmpty())

        // Envelope extraction guards: unconfigured Firebase, already handled, and blank envelope drop.
        assertNull(
            SanadPushBridgeCore.extractPushEnvelope(
                isFirebaseConfigured = false,
                alreadyHandled = false,
                envelopeExtra = """{"event":"notification.dispatch"}""",
            )
        )
        assertNull(
            SanadPushBridgeCore.extractPushEnvelope(
                isFirebaseConfigured = true,
                alreadyHandled = true,
                envelopeExtra = """{"event":"notification.dispatch"}""",
            )
        )
        assertNull(
            SanadPushBridgeCore.extractPushEnvelope(
                isFirebaseConfigured = true,
                alreadyHandled = false,
                envelopeExtra = "   ",
            )
        )
        assertEquals(
            """{"event":"notification.dispatch"}""",
            SanadPushBridgeCore.extractPushEnvelope(
                isFirebaseConfigured = true,
                alreadyHandled = false,
                envelopeExtra = """{"event":"notification.dispatch"}""",
            )
        )

        // Forged extras cannot override action_id, type, or tap_id.
        val core = SanadPushBridgeCore<Any, FakeSink>()
        val (forged, _) = core.enqueueInteraction(
            mapOf(
                "sanad_envelope" to "{}",
                "action_id" to "allow_once",
                "type" to "message",
                SanadPushBridgeCore.tapIdKey to "forged-id",
            ),
            actionId = "open",
        )
        assertEquals("open", forged["action_id"])
        assertEquals("interaction", forged["type"])
        assertEquals("tap-1", forged[SanadPushBridgeCore.tapIdKey])
    }
}
