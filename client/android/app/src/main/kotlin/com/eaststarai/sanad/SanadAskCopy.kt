package com.eaststarai.sanad

/** One button on the Client's own copy of an ask notification. */
internal data class AskCopyAction(val id: String, val label: String)

/** The Client's own copy of one ask notification, as the bridge presents it. */
internal data class AskCopy(
    val tag: String,
    val title: String,
    val body: String,
    val channelId: String?,
    val group: String?,
    val sound: Boolean,
    val actions: List<AskCopyAction>,
    val envelope: String,
)

/**
 * Pure rules for the Android ask copy, kept free of Android framework types so
 * the JVM tests cover the identity and intent-request-code contract directly.
 *
 * The relay posts an ask as a system notification under
 * `(tag = session:kind@request_id, id = 0)`: it sets `android.notification.tag`
 * and FCM posts the message with id 0. The Client posts its own copy of the same
 * ask under exactly that identity, so whichever copy arrives later replaces the
 * earlier one instead of stacking beside it, and one withdrawal by tag retires
 * both.
 *
 * `flutter_local_notifications` cannot express this safely: it accepts the tag
 * but derives the tap `PendingIntent` request code from the numeric tray id and
 * the action request codes from `id * 16 + index`, so every ask posted with id 0
 * would share one intent and retarget the newest payload. The bridge therefore
 * builds the copy itself and keys each ask's intents by its own tag.
 */
internal object SanadAskCopyCore {
    /** The tray id every copy of one ask shares: FCM's default notification id. */
    const val trayId = 0

    /** Marks an intent this Client built for its own ask copy. */
    const val localExtra = "sanad_local_ask"

    /** The approval action an ask-copy intent was pressed for. */
    const val actionExtra = "sanad_action_id"

    /** Intent action of a plain tap on the Client's ask copy. */
    const val openIntentAction = "com.eaststarai.sanad.ASK_OPEN"

    /** Intent action of an approval button on the Client's ask copy. */
    const val actionIntentAction = "com.eaststarai.sanad.ASK_ACTION"

    private const val actionSeparator = "\u0000"

    /**
     * Reads one `postAskCopy` call, or `null` when it names no presentable ask.
     *
     * A copy without a tag could not be withdrawn by ask identity, and a copy
     * without the canonical envelope could not route its own tap, so both are
     * rejected instead of posted with a weaker identity.
     */
    fun parse(values: Map<String, Any?>): AskCopy? {
        val tag = (values["tag"] as? String)?.trim().orEmpty()
        val envelope = (values["envelope"] as? String)?.trim().orEmpty()
        if (tag.isEmpty() || envelope.isEmpty()) return null
        val actions = (values["actions"] as? List<*>).orEmpty()
            .mapNotNull { raw ->
                val action = raw as? Map<*, *> ?: return@mapNotNull null
                val id = (action["id"] as? String)?.trim().orEmpty()
                val label = (action["label"] as? String)?.trim().orEmpty()
                if (id.isEmpty() || label.isEmpty()) null else AskCopyAction(id, label)
            }
            .distinctBy { it.id }
        return AskCopy(
            tag = tag,
            title = (values["title"] as? String).orEmpty(),
            body = (values["body"] as? String).orEmpty(),
            channelId = (values["channel_id"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
            group = (values["group"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
            sound = values["sound"] as? Boolean ?: true,
            actions = actions,
            envelope = envelope,
        )
    }

    /**
     * A stable, positive request code for one ask's tap or action intent.
     *
     * `PendingIntent` identity ignores extras, so every copy of an ask must get
     * its own request code or the intents retarget each other; the tag (which
     * carries the request id) plus the action id is that identity. FNV-1a keeps
     * it deterministic across process restarts, because the system keeps a
     * pending intent longer than the app process.
     */
    fun requestCode(tag: String, actionId: String? = null): Int {
        var hash = -0x7ee3623b // FNV-1a offset basis 2166136261
        fun mix(value: String) {
            for (char in value) {
                hash = hash xor char.code
                hash *= 16777619
            }
        }
        mix(tag)
        if (actionId != null) {
            mix(actionSeparator)
            mix(actionId)
        }
        val positive = hash and 0x7fffffff
        return if (positive == 0) 1 else positive
    }

    /**
     * Routes a local ask-copy intent to its interaction, or `null` when the
     * intent carries no envelope.
     *
     * The action id defaults to `open`, so a plain tap can never answer an ask,
     * and an action id this build does not know is dropped by the Dart router
     * rather than forwarded.
     */
    fun localInteraction(actionId: String?, envelope: String?): Pair<String, String>? {
        val presentable = envelope?.takeIf { it.isNotBlank() } ?: return null
        val action = actionId?.takeIf { it.isNotBlank() } ?: "open"
        return presentable to action
    }

    /** Every tray entry under [targetTag], whatever id it was posted with. */
    fun entriesForTag(
        entries: List<Pair<String, Int>>,
        targetTag: String,
    ): List<Pair<String, Int>> = entries.filter { it.first == targetTag }
}
