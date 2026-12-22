package com.eaststarai.sanad

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.assertFalse
import org.junit.Test

class SanadPushBridgeCoreTest {
    private class FakeSink {
        val events = mutableListOf<Map<String, String>>()
        fun success(event: Map<String, String>) {
            events.add(event)
        }
    }

    @Test
    fun coldStartHoldsLaunchTapForTakeInitialMessageAndNeverQueuesIt() {
        val core = SanadPushBridgeCore<Any, FakeSink>()
        val engine = Any()
        val binding = core.attach(engine) {}!!

        val interaction = core.buildInteraction(mapOf("sanad_envelope" to "{}"), actionId = "open")
        assertNull(core.activeSinkOrHoldLaunch(interaction))

        val sink = FakeSink()
        val flushed = core.onListen(binding, sink)!!
        assertTrue(flushed.isEmpty())

        val launch = core.takeInitialMessage()
        assertEquals("interaction", launch?.get("type"))
        assertEquals("open", launch?.get("action_id"))
        assertNull(core.takeInitialMessage())
    }

    @Test
    fun warmStartDeliversTapAndTokenDirectlyToActiveSink() {
        val core = SanadPushBridgeCore<Any, FakeSink>()
        val binding = core.attach(Any()) {}!!
        val sink = FakeSink()
        core.onListen(binding, sink)

        val interaction = core.buildInteraction(mapOf("sanad_envelope" to "{}"), actionId = "open")
        core.activeSinkOrHoldLaunch(interaction)?.success(interaction)
        val token = core.recordToken("tok-warm")
        core.activeSinkOrQueue(token)?.success(token)

        assertEquals(2, sink.events.size)
        assertEquals("interaction", sink.events[0]["type"])
        assertEquals("open", sink.events[0]["action_id"])
        assertEquals("token", sink.events[1]["type"])
        assertEquals("tok-warm", sink.events[1]["value"])
        assertEquals("tok-warm", core.currentToken())
        assertNull(core.takeInitialMessage())
    }

    @Test
    fun recreatedActivityRebindsChannelsAndPreservesQueuedTokenAndLaunchTap() {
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
        val tapDuringCreate = core.buildInteraction(mapOf("sanad_envelope" to "{\"a\":1}"), actionId = "open")
        assertNull(core.activeSinkOrHoldLaunch(tapDuringCreate))

        val sink2 = FakeSink()
        val flushed = core.onListen(binding2, sink2)!!
        assertEquals(1, flushed.size)
        assertEquals("tok-during-recreate", flushed[0]["value"])
        assertEquals("{\"a\":1}", core.takeInitialMessage()?.get("sanad_envelope"))

        val liveTap = core.buildInteraction(mapOf("sanad_envelope" to "{\"a\":2}"), actionId = "open")
        core.activeSinkOrHoldLaunch(liveTap)?.success(liveTap)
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

        // Late cleanup/cancel from old engine must be ignored.
        assertFalse(core.detach(engine1))
        assertFalse(engine2Unbound)
        assertFalse(core.onCancel(binding1))

        val token = core.recordToken("tok-engine2")
        core.activeSinkOrQueue(token)?.success(token)
        assertEquals(1, sink2.events.size)
        assertEquals("tok-engine2", sink2.events[0]["value"])
    }

    @Test
    fun forgedIntentGuardsIgnoreUnconfiguredHandledAndEnvelopeLessIntents() {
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

        val core = SanadPushBridgeCore<Any, FakeSink>()
        val forged = core.buildInteraction(
            mapOf("sanad_envelope" to "{}", "action_id" to "allow_once", "type" to "message"),
            actionId = "open",
        )
        assertEquals("open", forged["action_id"])
        assertEquals("interaction", forged["type"])
    }
}
