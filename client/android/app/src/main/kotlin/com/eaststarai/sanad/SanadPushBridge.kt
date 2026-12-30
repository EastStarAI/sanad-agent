package com.eaststarai.sanad

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.SecureRandom

/**
 * Pure-Kotlin state and engine-binding rules for [SanadPushBridge].
 *
 * Kept free of Android framework types so cold, warm, recreated (normal and
 * overlapping), FIFO acknowledgement, and mixed-intent guards are covered
 * directly by JVM tests.
 */
internal class SanadPushBridgeCore<Engine : Any, Sink : Any>(
    private val maxPendingTaps: Int = defaultMaxPendingTaps,
) {
    class Binding<Engine : Any, Sink : Any>(
        val engine: Engine,
        val unbind: () -> Unit,
    ) {
        var sink: Sink? = null
    }

    private var activeBinding: Binding<Engine, Sink>? = null
    private var deviceToken: String? = null
    private var nextTapId: Long = 1L
    private val pendingTaps = ArrayDeque<Map<String, String>>()
    private val pendingMessages = mutableListOf<Map<String, String>>()

    fun attach(engine: Engine, unbind: () -> Unit): Binding<Engine, Sink>? {
        val current = activeBinding
        if (current?.engine === engine) return null
        current?.let {
            it.sink = null
            it.unbind()
        }
        val next = Binding<Engine, Sink>(engine, unbind)
        activeBinding = next
        return next
    }

    /** Detaches [engine] only if it is still the active binding. */
    fun detach(engine: Engine): Boolean {
        val current = activeBinding ?: return false
        if (current.engine !== engine) return false
        current.sink = null
        current.unbind()
        activeBinding = null
        return true
    }

    fun onListen(binding: Binding<Engine, Sink>, sink: Sink?): List<Map<String, String>>? {
        if (binding !== activeBinding) return null
        binding.sink = sink
        if (sink == null) return emptyList()
        val drained = pendingMessages.toList()
        pendingMessages.clear()
        return drained
    }

    fun onCancel(binding: Binding<Engine, Sink>): Boolean {
        if (binding !== activeBinding) return false
        binding.sink = null
        return true
    }

    fun currentToken(): String = deviceToken ?: ""

    /** Non-destructive peek for callers that only query the first pending tap. */
    fun peekInitialMessage(binding: Binding<Engine, Sink>): Map<String, String>? {
        if (binding !== activeBinding) return null
        return pendingTaps.firstOrNull()
    }

    /** Returns unhandled taps in FIFO order without removing them until acknowledged. */
    fun takePendingInteractions(binding: Binding<Engine, Sink>): List<Map<String, String>>? {
        if (binding !== activeBinding) return null
        return pendingTaps.toList()
    }

    /** Acknowledges [tapId] only when called by the active engine binding. */
    fun ackInteraction(binding: Binding<Engine, Sink>, tapId: String): Boolean {
        if (binding !== activeBinding || tapId.isBlank()) return false
        return pendingTaps.removeAll { it[tapIdKey] == tapId }
    }

    fun recordToken(token: String, provider: String = "fcm"): Map<String, String> {
        deviceToken = token
        return mapOf(
            "type" to "token",
            "value" to token,
            "provider" to provider,
        )
    }

    fun displayMessage(data: Map<String, String>): Map<String, String> =
        data + mapOf("type" to "message")

    /**
     * Returns the sink to deliver [message] immediately, or queues it until the
     * next engine listens.
     */
    fun activeSinkOrQueue(message: Map<String, String>): Sink? {
        val sink = activeBinding?.sink
        if (sink == null) {
            pendingMessages.add(message)
            return null
        }
        return sink
    }

    /**
     * Records an interaction in the bounded FIFO and returns the active sink
     * for immediate delivery when one is listening. The tap stays queued until
     * the active engine acknowledges its generated [tapIdKey].
     */
    fun enqueueInteraction(
        data: Map<String, String>,
        actionId: String,
    ): Pair<Map<String, String>, Sink?> {
        val tapId = "tap-${nextTapId++}"
        val message = data + mapOf(
            "type" to "interaction",
            "action_id" to actionId,
            tapIdKey to tapId,
        )
        while (pendingTaps.size >= maxPendingTaps && pendingTaps.isNotEmpty()) {
            pendingTaps.removeFirst()
        }
        pendingTaps.addLast(message)
        return message to activeBinding?.sink
    }

    companion object {
        const val tapIdKey = "tap_id"

        /** Marks the silent provider message that removes a delivered notification. */
        const val instructionKey = "sanad_instruction"
        const val withdrawInstruction = "withdraw"

        private const val defaultMaxPendingTaps = 16

        /** Separates the ask identity from the `session:kind` replacement prefix. */
        private const val askSeparator = '@'

        fun isWithdraw(data: Map<String, String>): Boolean =
            data[instructionKey] == withdrawInstruction

        /** One ask's tray identity: the replacement prefix plus its request id. */
        data class AskIdentity(
            val sessionId: String,
            val kind: String,
            val requestId: String,
        )

        /**
         * The tray tag one ask's notification is posted with.
         *
         * `session:kind` stays the prefix so every step of one ask replaces the
         * previous one, and the request id names the exact ask so a late
         * withdrawal cannot match a newer ask of the same session and kind.
         * Both the relay (system notification) and the Client (local
         * presentation) post with this tag, so the native bridge can list and
         * remove either one.
         */
        fun notificationTag(sessionId: String?, kind: String?, requestId: String? = null): String? {
            val session = sessionId?.trim().orEmpty()
            val kindValue = kind?.trim().orEmpty()
            if (session.isEmpty() || kindValue.isEmpty()) return null
            val base = "$session:$kindValue"
            val ask = requestId?.trim().orEmpty()
            return if (ask.isEmpty()) base else "$base$askSeparator$ask"
        }

        /**
         * The tag a withdrawal may cancel, or `null` when it names no ask.
         *
         * Without a request id the withdrawal cannot prove which ask it means,
         * so it cancels nothing instead of the whole `session:kind` prefix.
         */
        fun withdrawTag(data: Map<String, String>): String? {
            if (data["request_id"]?.trim().isNullOrEmpty()) return null
            return notificationTag(data["session_id"], data["kind"], data["request_id"])
        }

        private const val handleSeparator = "\u0000"

        /** Opaque platform handle for one delivered tray entry. */
        fun deliveredHandle(tag: String, id: Int): String = "$tag$handleSeparator$id"

        fun parseDeliveredHandle(handle: String): Pair<String, Int>? {
            val index = handle.lastIndexOf(handleSeparator)
            if (index <= 0 || index == handle.length - 1) return null
            val id = handle.substring(index + 1).toIntOrNull() ?: return null
            return handle.substring(0, index) to id
        }

        /**
         * Delivered tray entries that carry a Sanad ask identity.
         *
         * Both a relay dispatch (posted by the system with `android.notification.tag`)
         * and a locally presented ask (posted by the Client under the same tag,
         * natively with id 0 or by the plugin fallback with a numeric id) are
         * listed; the handle keeps the exact tag and id so removal cancels the
         * entry it read.
         */
        fun deliveredAsks(context: Context): List<Map<String, String>> {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return emptyList()
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return emptyList()
            return manager.activeNotifications.mapNotNull { entry ->
                val tag = entry.tag ?: return@mapNotNull null
                val identity = splitNotificationTag(tag) ?: return@mapNotNull null
                mapOf(
                    "handle" to deliveredHandle(tag, entry.id),
                    "session_id" to identity.sessionId,
                    "kind" to identity.kind,
                    "request_id" to identity.requestId,
                )
            }
        }

        fun removeDeliveredAsks(context: Context, handles: List<String>) {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
            for (handle in handles) {
                val target = parseDeliveredHandle(handle) ?: continue
                manager.cancel(target.first, target.second)
            }
        }

        /** Splits the `session:kind@request_id` tag an ask was posted with. */
        fun splitNotificationTag(tag: String): AskIdentity? {
            val askIndex = tag.lastIndexOf(askSeparator)
            val prefix = if (askIndex >= 0) tag.substring(0, askIndex) else tag
            val requestId = if (askIndex >= 0) tag.substring(askIndex + 1).trim() else ""
            val index = prefix.lastIndexOf(':')
            if (index <= 0 || index == prefix.length - 1) return null
            val session = prefix.substring(0, index).trim()
            val kind = prefix.substring(index + 1).trim()
            if (session.isEmpty() || kind.isEmpty()) return null
            return AskIdentity(session, kind, requestId)
        }

        val pluginNotificationActions = setOf(
            "SELECT_NOTIFICATION",
            "SELECT_FOREGROUND_NOTIFICATION",
        )

        val pluginNotificationExtras = setOf(
            "payload",
            "actionId",
            "notificationId",
            "notificationTag",
            "cancelNotification",
            "input",
            "notificationResponseType",
        )

        fun sanitizeActionForPlugin(hasEnvelopeExtra: Boolean, action: String?): String? =
            if (hasEnvelopeExtra && action in pluginNotificationActions) null else action

        fun extrasToRemoveForPlugin(hasEnvelopeExtra: Boolean): Set<String> =
            if (hasEnvelopeExtra) pluginNotificationExtras else emptySet()

        /**
         * Accepts a launcher tap intent only when Firebase is configured, the
         * intent has not been handled, and it carries a non-blank `sanad_envelope`.
         * Other extras (`title`, `body`, `action_id`, etc.) are never forwarded.
         */
        fun extractPushEnvelope(
            isFirebaseConfigured: Boolean,
            alreadyHandled: Boolean,
            envelopeExtra: String?,
        ): String? {
            if (!isFirebaseConfigured || alreadyHandled) return null
            return envelopeExtra?.takeIf { it.isNotBlank() }
        }
    }
}

/**
 * The Android half of the mobile push boundary.
 *
 * The Dart side owns every notification rule; this class only moves bytes between
 * Firebase Cloud Messaging and the current Flutter engine, and holds the two
 * facts the engine needs before Dart can be involved: the device token and the
 * unacknowledged notification taps queued in process.
 *
 * `client/android/app/google-services.json` is supplied outside Git. When it is
 * absent, Firebase never initializes a default [FirebaseApp], this bridge answers
 * "no token", ignores push intents, and the Client never registers a device.
 */
class SanadPushBridge private constructor(private val appContext: Context) {

    companion object {
        const val methodChannelName = "com.eaststarai.sanad/mobilePush"
        const val eventChannelName = "com.eaststarai.sanad/mobilePushEvents"
        const val envelopeExtraKey = "sanad_envelope"
        private const val logTag = "SanadPushBridge"
        private const val extraPushHandled = "com.eaststarai.sanad.PUSH_HANDLED"

        /** The channel a copy keeps when Dart names none; created at startup. */
        private const val defaultAskChannelId = "sanad_default_high"

        private const val bridgePrefsName = "sanad_push_bridge"
        private const val askSecretKey = "ask_copy_secret_v1"

        @Volatile
        private var instance: SanadPushBridge? = null

        /** Binds the bridge channels to [engine], replacing any prior engine binding. */
        fun attach(engine: FlutterEngine, context: Context) {
            val bridge = instance ?: synchronized(this) {
                instance ?: SanadPushBridge(context.applicationContext).also { instance = it }
            }
            bridge.bindEngine(engine)
        }

        /** Unbinds [engine] when it is still the active engine, preserving process state. */
        fun detach(engine: FlutterEngine) {
            instance?.unbindEngine(engine)
        }

        /**
         * Strips `flutter_local_notifications` action and extras from any intent
         * carrying [envelopeExtraKey] before Android dispatches it to plugins.
         * Local-only intents without [envelopeExtraKey] are returned untouched.
         */
        fun sanitizeForPlugin(intent: Intent): Intent {
            val hasEnvelope = intent.hasExtra(envelopeExtraKey)
            if (!hasEnvelope) return intent
            intent.action = SanadPushBridgeCore.sanitizeActionForPlugin(true, intent.action)
            for (key in SanadPushBridgeCore.extrasToRemoveForPlugin(true)) {
                intent.removeExtra(key)
            }
            return intent
        }

        /**
         * Forwards a push notification tap delivered to [MainActivity] (background
         * `onNewIntent` or terminated launch in `configureFlutterEngine`), and
         * the Client's own ask-copy taps.
         *
         * Limit: [MainActivity] is exported as the launcher, so another app can
         * send a forged intent with `sanad_envelope` and the local ask flag. A
         * local ask-copy intent is taken only when it also carries this install's
         * private secret; a missing or wrong secret takes no action and at most
         * reaches the push path's plain `open`, which is additionally gated on
         * Firebase being configured and ignored when signed out.
         */
        fun handleIntent(intent: Intent?) {
            val bridge = instance ?: return
            if (intent == null) return
            val extras = intent.extras ?: return
            if (intent.getBooleanExtra(SanadAskCopyCore.localExtra, false)) {
                if (intent.getBooleanExtra(extraPushHandled, false)) return
                val expected = bridge.askSecret()
                val token = extras.getString(SanadAskCopyCore.secretExtra)
                if (SanadAskCopyCore.secretMatches(expected, token)) {
                    val actionId = extras.getString(SanadAskCopyCore.actionExtra)
                    val interaction = SanadAskCopyCore.localInteraction(
                        actionId = actionId,
                        envelope = extras.getString(envelopeExtraKey),
                        token = token,
                        expectedToken = expected,
                    ) ?: return
                    SanadAskCopyCore.actionCancelTag(
                        actionId = actionId,
                        tag = extras.getString(SanadAskCopyCore.tagExtra),
                        token = token,
                        expectedToken = expected,
                    )?.let(bridge::cancelAskCopy)
                    intent.putExtra(extraPushHandled, true)
                    onInteraction(mapOf(envelopeExtraKey to interaction.first), actionId = interaction.second)
                    return
                }
                // Forged or secret-less local intent: take no action; at most
                // the push path's plain open below.
            }
            val envelope = SanadPushBridgeCore.extractPushEnvelope(
                isFirebaseConfigured = bridge.isFirebaseConfigured(),
                alreadyHandled = intent.getBooleanExtra(extraPushHandled, false),
                envelopeExtra = extras.getString(envelopeExtraKey),
            ) ?: return
            intent.putExtra(extraPushHandled, true)
            onInteraction(mapOf(envelopeExtraKey to envelope), actionId = "open")
        }

        /**
         * Publishes a provider token. Called by the platform provider module, and
         * never persisted or logged here.
         */
        fun onToken(token: String, provider: String = "fcm") {
            val bridge = instance ?: return
            bridge.emitMessage(bridge.locked { core.recordToken(token, provider) })
        }

        /**
         * Cancels the delivered notification one silent withdrawal names.
         *
         * Runs without an engine: a data message can start the process in the
         * background. The target tag carries the ask's request id, so a late
         * withdrawal of an older ask never matches the newer ask displayed for
         * the same session and kind. Every active entry with that exact tag is
         * cancelled, which covers a system-posted dispatch (id 0), the Client's
         * native copy of it (also id 0), and a plugin fallback copy (numeric id);
         * a withdrawal that arrives first or twice simply finds nothing.
         */
        fun handleWithdraw(context: Context, data: Map<String, String>) {
            val target = SanadPushBridgeCore.withdrawTag(data) ?: return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                manager.cancel(target, SanadAskCopyCore.trayId)
                return
            }
            val entries = manager.activeNotifications.mapNotNull { entry ->
                val tag = entry.tag ?: return@mapNotNull null
                tag to entry.id
            }
            for ((tag, id) in SanadAskCopyCore.entriesForTag(entries, target)) {
                manager.cancel(tag, id)
            }
        }

        /** Publishes a notification that arrived while the process was alive. */
        fun onDisplay(data: Map<String, String>) {
            val bridge = instance ?: return
            bridge.emitMessage(bridge.locked { core.displayMessage(data) })
        }

        /**
         * Enqueues an interaction in the bounded FIFO and delivers it to the
         * active listener when attached. The entry stays queued until the active
         * engine acknowledges its `tap_id`.
         */
        fun onInteraction(data: Map<String, String>, actionId: String) {
            val bridge = instance ?: return
            val (message, sink) = bridge.locked { core.enqueueInteraction(data, actionId) }
            if (sink != null) {
                bridge.mainHandler.post { sink.success(message) }
            }
        }
    }

    private val lock = Any()
    private val core = SanadPushBridgeCore<FlutterEngine, EventChannel.EventSink>()
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var cachedAskSecret: String? = null

    /**
     * The per-install secret the ask copy's own `PendingIntent`s carry.
     *
     * Generated once with [SecureRandom] and kept in app-private storage;
     * never logged. The comparison happens in [SanadAskCopyCore.secretMatches].
     */
    private fun askSecret(): String {
        cachedAskSecret?.let { return it }
        synchronized(this) {
            cachedAskSecret?.let { return it }
            val prefs = appContext.getSharedPreferences(bridgePrefsName, Context.MODE_PRIVATE)
            val stored = prefs.getString(askSecretKey, null)?.takeIf { it.isNotEmpty() }
            val secret = stored ?: Base64.encodeToString(
                ByteArray(32).also { SecureRandom().nextBytes(it) },
                Base64.NO_WRAP,
            ).also { prefs.edit().putString(askSecretKey, it).commit() }
            cachedAskSecret = secret
            return secret
        }
    }

    private fun cancelAskCopy(tag: String) {
        try {
            NotificationManagerCompat.from(appContext).cancel(tag, SanadAskCopyCore.trayId)
        } catch (error: SecurityException) {
            Log.w(logTag, "ask copy cancel refused: ${error.javaClass.simpleName}")
        }
    }

    private fun <T> locked(block: SanadPushBridge.() -> T): T = synchronized(lock) { block() }

    private fun isFirebaseConfigured(): Boolean = FirebaseApp.getApps(appContext).isNotEmpty()

    private fun bindEngine(engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger
        val methodChannel = MethodChannel(messenger, methodChannelName)
        val eventChannel = EventChannel(messenger, eventChannelName)
        val binding = locked {
            core.attach(engine) {
                methodChannel.setMethodCallHandler(null)
                eventChannel.setStreamHandler(null)
            }
        } ?: return

        methodChannel.setMethodCallHandler { call, result -> handleMethodCall(binding, call, result) }
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink?) {
                val pending = locked { core.onListen(binding, eventSink) } ?: return
                for (message in pending) {
                    emitMessage(message)
                }
            }

            override fun onCancel(arguments: Any?) {
                locked { core.onCancel(binding) }
            }
        })
    }

    private fun unbindEngine(engine: FlutterEngine) {
        locked { core.detach(engine) }
    }

    private fun handleMethodCall(
        binding: SanadPushBridgeCore.Binding<FlutterEngine, EventChannel.EventSink>,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "currentToken" -> result.success(
                mapOf(
                    "value" to locked { core.currentToken() },
                    "provider" to "fcm",
                )
            )

            "ensureRegistration" -> {
                if (isFirebaseConfigured()) {
                    FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                        if (!task.isSuccessful) {
                            Log.w(
                                logTag,
                                "FCM token fetch failed: ${task.exception?.javaClass?.simpleName}"
                            )
                            return@addOnCompleteListener
                        }
                        val token = task.result
                        if (!token.isNullOrEmpty()) {
                            onToken(token)
                        }
                    }
                }
                result.success(null)
            }

            "takeInitialMessage" -> result.success(locked { core.peekInitialMessage(binding) })

            "takePendingInteractions" -> result.success(
                locked { core.takePendingInteractions(binding) } ?: emptyList<Map<String, String>>()
            )

            "ackInteraction" -> {
                val tapId = call.argument<String>(SanadPushBridgeCore.tapIdKey) ?: ""
                result.success(locked { core.ackInteraction(binding, tapId) })
            }

            "setVisibleSession" -> {
                // Android decides foreground presentation in Dart; the mirror is
                // accepted so both platforms answer the same channel contract.
                result.success(null)
            }

            "deliveredAsks" -> result.success(
                SanadPushBridgeCore.deliveredAsks(appContext)
            )

            "postAskCopy" -> result.success(postAskCopy(call))

            "removeDeliveredAsks" -> {
                val handles = call.argument<List<String>>("handles") ?: emptyList()
                SanadPushBridgeCore.removeDeliveredAsks(appContext, handles)
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun emitMessage(message: Map<String, String>) {
        mainHandler.post {
            val sink = locked { core.activeSinkOrQueue(message) } ?: return@post
            sink.success(message)
        }
    }

    /**
     * Posts the Client's own copy of an ask under the identity the relay's copy
     * already has: `(tag = session:kind@request_id, id = 0)`.
     *
     * Every ask and action gets its own `PendingIntent` request code derived
     * from that identity, so a tap or an Allow/Deny press always names the ask
     * it was shown for. Each intent also carries the per-install secret, so
     * only intents this app made can name an action; a press cancels its own
     * `(tag, 0)` entry at once. The copy is `onlyAlertOnce`, so replacing an
     * existing entry never raises a second alert. Returns `posted` or `failed`;
     * a failure lets Dart fall back to the plugin presentation.
     */
    private fun postAskCopy(call: MethodCall): String {
        val values = (call.arguments as? Map<*, *>)?.entries
            ?.associate { it.key?.toString().orEmpty() to it.value }
            ?: emptyMap()
        val copy = SanadAskCopyCore.parse(values) ?: return "failed"
        val builder = NotificationCompat.Builder(appContext, copy.channelId ?: defaultAskChannelId)
            .setSmallIcon(askSmallIcon())
            .setContentTitle(copy.title)
            .setContentText(copy.body)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(askPendingIntent(copy, actionId = null))
        copy.group?.let(builder::setGroup)
        if (copy.sound) builder.setDefaults(NotificationCompat.DEFAULT_ALL)
        for (action in copy.actions) {
            builder.addAction(0, action.label, askPendingIntent(copy, action.id))
        }
        return try {
            NotificationManagerCompat.from(appContext)
                .notify(copy.tag, SanadAskCopyCore.trayId, builder.build())
            "posted"
        } catch (error: SecurityException) {
            Log.w(logTag, "ask copy refused: ${error.javaClass.simpleName}")
            "failed"
        }
    }

    private fun askPendingIntent(copy: AskCopy, actionId: String?): PendingIntent {
        val intent = Intent(appContext, MainActivity::class.java).apply {
            action = if (actionId == null) SanadAskCopyCore.openIntentAction else SanadAskCopyCore.actionIntentAction
            putExtra(envelopeExtraKey, copy.envelope)
            putExtra(SanadAskCopyCore.localExtra, true)
            putExtra(SanadAskCopyCore.secretExtra, askSecret())
            putExtra(SanadAskCopyCore.tagExtra, copy.tag)
            if (actionId != null) putExtra(SanadAskCopyCore.actionExtra, actionId)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            flags = flags or PendingIntent.FLAG_IMMUTABLE
        }
        return PendingIntent.getActivity(
            appContext,
            SanadAskCopyCore.requestCode(copy.tag, actionId),
            intent,
            flags,
        )
    }

    private fun askSmallIcon(): Int {
        // The white Sanad mark vector, never the launcher icon (Android keeps
        // only its alpha in a small icon, leaving an empty disc). The name is
        // looked up, so res/raw/keep.xml pins the drawable against shrinking.
        val id = appContext.resources.getIdentifier(
            "ic_stat_sanad",
            "drawable",
            appContext.packageName,
        )
        if (id != 0) return id
        return android.R.drawable.ic_dialog_info
    }
}
