package com.eaststarai.sanad

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SanadAskCopyCoreTest {
    private fun parsed(values: Map<String, Any?> = emptyMap()) = SanadAskCopyCore.parse(
        mapOf(
            "tag" to "sess-1:permission_request@req-1",
            "title" to "Approve",
            "body" to "Run ls",
            "channel_id" to "sanad_permission_request_high",
            "group" to "sess-1",
            "sound" to true,
            "actions" to listOf(
                mapOf("id" to "allow_once", "label" to "Allow"),
                mapOf("id" to "deny", "label" to "Deny"),
            ),
            "envelope" to """{"event":"notification.dispatch"}""",
        ) + values,
    )

    @Test
    fun askCopySharesTheRelayTrayIdentity() {
        // FCM posts the relay's notification message under id 0, so the Client
        // copy must take the same id or the two entries stack.
        assertEquals(0, SanadAskCopyCore.trayId)

        val copy = parsed()!!
        assertEquals("sess-1:permission_request@req-1", copy.tag)
        assertEquals("sanad_permission_request_high", copy.channelId)
        assertEquals("sess-1", copy.group)
        assertTrue(copy.sound)
        assertEquals(
            listOf(AskCopyAction("allow_once", "Allow"), AskCopyAction("deny", "Deny")),
            copy.actions,
        )
        assertEquals("""{"event":"notification.dispatch"}""", copy.envelope)
    }

    @Test
    fun askCopyNeedsATagAndAnEnvelope() {
        // Without a tag the copy could not be withdrawn by ask identity; without
        // the envelope its own tap could not route.
        assertNull(parsed(mapOf("tag" to " ")))
        assertNull(parsed(mapOf("envelope" to "")))
        assertNull(parsed(mapOf("tag" to null)))
    }

    @Test
    fun askCopyKeepsOneIntentPerActionId() {
        val copy = parsed(
            mapOf(
                "actions" to listOf(
                    mapOf("id" to "allow_once", "label" to "Allow"),
                    mapOf("id" to "allow_once", "label" to "Allow again"),
                    mapOf("id" to "deny", "label" to "Deny"),
                    mapOf("id" to " ", "label" to "Nameless"),
                    mapOf("id" to "open", "label" to ""),
                ),
            ),
        )!!
        assertEquals(listOf("allow_once", "deny"), copy.actions.map { it.id })
    }

    @Test
    fun askIntentRequestCodesAreStableAndDistinctPerAskAndAction() {
        val tag = "sess-1:permission_request@req-1"
        val tap = SanadAskCopyCore.requestCode(tag)
        val allow = SanadAskCopyCore.requestCode(tag, "allow_once")
        val deny = SanadAskCopyCore.requestCode(tag, "deny")

        // Stable across calls and process restarts: the system keeps a pending
        // intent longer than the app process.
        assertEquals(tap, SanadAskCopyCore.requestCode(tag))
        assertEquals(allow, SanadAskCopyCore.requestCode(tag, "allow_once"))
        assertTrue(tap > 0 && allow > 0 && deny > 0)
        // Another ask, or another action of the same ask, never retargets.
        assertNotEquals(tap, allow)
        assertNotEquals(allow, deny)
        assertNotEquals(tap, SanadAskCopyCore.requestCode("sess-1:permission_request@req-2"))
        assertNotEquals(tap, SanadAskCopyCore.requestCode("sess-2:permission_request@req-1"))
    }

    @Test
    fun withdrawSelectsEveryIdUnderTheAskTag() {
        val tag = "sess-1:permission_request@req-1"
        val entries = listOf(
            tag to SanadAskCopyCore.trayId,
            tag to 4711,
            "sess-1:permission_request@req-2" to SanadAskCopyCore.trayId,
            "sess-2:permission_request@req-1" to SanadAskCopyCore.trayId,
        )

        // Whichever copy is shown, and whichever order they arrived in, one
        // withdrawal retires every entry under the ask's own tag.
        assertEquals(listOf(tag to 0, tag to 4711), SanadAskCopyCore.entriesForTag(entries, tag))
        assertTrue(SanadAskCopyCore.entriesForTag(entries, "sess-9:permission_request@req-9").isEmpty())
    }

    @Test
    fun localInteractionDefaultsToOpenAndDropsAMissingEnvelope() {
        val secret = "install-secret"
        assertEquals("{}" to "open", SanadAskCopyCore.localInteraction(null, "{}", secret, secret))
        assertEquals("{}" to "open", SanadAskCopyCore.localInteraction(" ", "{}", secret, secret))
        assertEquals("{}" to "allow_once", SanadAskCopyCore.localInteraction("allow_once", "{}", secret, secret))
        assertNull(SanadAskCopyCore.localInteraction("allow_once", " ", secret, secret))
        assertNull(SanadAskCopyCore.localInteraction("allow_once", null, secret, secret))
    }

    @Test
    fun forgedLocalIntentWithoutTheInstallSecretCannotChooseAnAction() {
        val secret = "install-secret"
        val forgery = "forged-secret"
        assertTrue(!SanadAskCopyCore.secretMatches(secret, forgery))
        // An intent another app sent is at most a plain open, never an answer.
        assertEquals("{}" to "open", SanadAskCopyCore.localInteraction("allow_once", "{}", forgery, secret))
        assertEquals("{}" to "open", SanadAskCopyCore.localInteraction("deny", "{}", forgery, secret))
        assertNull(SanadAskCopyCore.actionCancelTag("allow_once", "sess-1:permission_request@req-1", forgery, secret))
    }

    @Test
    fun localIntentMissingTheInstallSecretCannotChooseAnAction() {
        val secret = "install-secret"
        assertTrue(!SanadAskCopyCore.secretMatches(secret, null))
        assertTrue(!SanadAskCopyCore.secretMatches(secret, " "))
        assertTrue(!SanadAskCopyCore.secretMatches(null, secret))
        assertEquals("{}" to "open", SanadAskCopyCore.localInteraction("allow_once", "{}", null, secret))
        assertEquals("{}" to "open", SanadAskCopyCore.localInteraction("allow_once", "{}", "", secret))
        assertNull(SanadAskCopyCore.actionCancelTag("allow_once", "sess-1:permission_request@req-1", null, secret))
    }

    @Test
    fun rightSecretLocalIntentCarriesItsActionAndCancelsItsOwnTag() {
        val secret = "install-secret"
        val tag = "sess-1:permission_request@req-1"
        assertTrue(SanadAskCopyCore.secretMatches(secret, secret))
        assertEquals("{}" to "allow_once", SanadAskCopyCore.localInteraction("allow_once", "{}", secret, secret))
        assertEquals("{}" to "deny", SanadAskCopyCore.localInteraction("deny", "{}", secret, secret))
        // An Allow/Deny press retires its own entry at once; a plain tap does not.
        assertEquals(tag, SanadAskCopyCore.actionCancelTag("allow_once", tag, secret, secret))
        assertEquals(tag, SanadAskCopyCore.actionCancelTag("deny", tag, secret, secret))
        assertNull(SanadAskCopyCore.actionCancelTag(null, tag, secret, secret))
        assertNull(SanadAskCopyCore.actionCancelTag("allow_once", " ", secret, secret))
    }
}
