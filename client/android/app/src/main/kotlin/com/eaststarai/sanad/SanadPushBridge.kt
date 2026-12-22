package com.eaststarai.sanad

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Pure-Kotlin state and engine-binding rules for [SanadPushBridge].
 *
 * Kept free of Android framework types so cold, warm, recreated (normal and
 * overlapping), and forged-intent guards are covered directly by JVM tests.
 */
internal class SanadPushBridgeCore<Engine : Any, Sink : Any> {
    class Binding<Engine : Any, Sink : Any>(
        val engine: Engine,
        val unbind: () -> Unit,
    ) {
        var sink: Sink? = null
    }

    private var activeBinding: Binding<Engine, Sink>? = null
    private var deviceToken: String? = null
    private var pendingLaunch: Map<String, String>? = null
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

    fun takeInitialMessage(): Map<String, String>? {
        val launch = pendingLaunch
        pendingLaunch = null
        return launch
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
     * Builds an interaction message, holding it for `takeInitialMessage` when no
     * listener is attached so a launch tap is delivered once and never queued.
     */
    fun buildInteraction(data: Map<String, String>, actionId: String): Map<String, String> =
        data + mapOf("type" to "interaction", "action_id" to actionId)

    fun activeSinkOrHoldLaunch(message: Map<String, String>): Sink? {
        val sink = activeBinding?.sink
        if (sink == null) {
            pendingLaunch = message
            return null
        }
        return sink
    }

    companion object {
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
 * message that launched the process.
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
         * Forwards a push notification tap delivered to [MainActivity] (background
         * `onNewIntent` or terminated launch in `configureFlutterEngine`).
         *
         * Limit: [MainActivity] is exported as the launcher, so another app can
         * send a forged intent with `sanad_envelope`. Only that extra is passed
         * on, `action_id` is forced to `"open"`, and unconfigured builds without
         * Firebase ignore it entirely; Dart ignores unknown sessions and taps
         * while signed out.
         */
        fun handleIntent(intent: Intent?) {
            val bridge = instance ?: return
            if (intent == null) return
            val extras = intent.extras ?: return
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

        /** Publishes a notification that arrived while the process was alive. */
        fun onDisplay(data: Map<String, String>) {
            val bridge = instance ?: return
            bridge.emitMessage(bridge.locked { core.displayMessage(data) })
        }

        /**
         * Publishes an interaction with a notification the system presented,
         * including one that started the process.
         *
         * A launch interaction is held for `takeInitialMessage` and never also
         * queued on the event stream: delivering it twice would authorize the
         * same decision twice.
         */
        fun onInteraction(data: Map<String, String>, actionId: String) {
            val bridge = instance ?: return
            val message = bridge.locked { core.buildInteraction(data, actionId) }
            bridge.emitInteraction(message)
        }
    }

    private val lock = Any()
    private val core = SanadPushBridgeCore<FlutterEngine, EventChannel.EventSink>()
    private val mainHandler = Handler(Looper.getMainLooper())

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

        methodChannel.setMethodCallHandler { call, result -> handleMethodCall(call, result) }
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

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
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

            "takeInitialMessage" -> result.success(locked { core.takeInitialMessage() })

            "setVisibleSession" -> {
                // Android decides foreground presentation in Dart; the mirror is
                // accepted so both platforms answer the same channel contract.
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

    private fun emitInteraction(message: Map<String, String>) {
        mainHandler.post {
            val sink = locked { core.activeSinkOrHoldLaunch(message) } ?: return@post
            sink.success(message)
        }
    }
}
