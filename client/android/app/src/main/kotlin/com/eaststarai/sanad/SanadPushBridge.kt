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
 * The Android half of the mobile push boundary.
 *
 * The Dart side owns every notification rule; this class only moves bytes between
 * Firebase Cloud Messaging and the Flutter engine, and holds the two facts the
 * engine needs before Dart can be involved: the device token and the message that
 * launched the process.
 *
 * `client/android/app/google-services.json` is supplied outside Git. When it is
 * absent, Firebase never initializes a default [FirebaseApp], this bridge answers
 * "no token", and the Client never registers a device — the honest state for an
 * unconfigured build.
 */
class SanadPushBridge private constructor(private val appContext: Context) :
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        const val methodChannelName = "com.eaststarai.sanad/mobilePush"
        const val eventChannelName = "com.eaststarai.sanad/mobilePushEvents"
        private const val logTag = "SanadPushBridge"
        private const val extraPushHandled = "com.eaststarai.sanad.PUSH_HANDLED"

        @Volatile
        private var instance: SanadPushBridge? = null

        /** Registers the bridge on [engine]; called once per process. */
        fun attach(engine: FlutterEngine, context: Context) {
            if (instance != null) return
            val bridge = SanadPushBridge(context.applicationContext)
            instance = bridge
            val messenger = engine.dartExecutor.binaryMessenger
            MethodChannel(messenger, methodChannelName).setMethodCallHandler(bridge)
            EventChannel(messenger, eventChannelName).setStreamHandler(bridge)
        }

        /**
         * Forwards a push notification tap delivered to [MainActivity] (background
         * `onNewIntent` or terminated launch in `configureFlutterEngine`).
         */
        fun handleIntent(intent: Intent?) {
            if (intent == null || intent.getBooleanExtra(extraPushHandled, false)) return
            val extras = intent.extras ?: return
            val isPushIntent = extras.containsKey("google.message_id") ||
                extras.containsKey("sanad_envelope")
            if (!isPushIntent) return
            val data = mutableMapOf<String, String>()
            for (key in extras.keySet()) {
                if (key == extraPushHandled) continue
                val value = extras.getString(key)
                if (value != null) data[key] = value
            }
            if (data.isEmpty()) return
            intent.putExtra(extraPushHandled, true)
            onInteraction(data, actionId = "open")
        }

        /**
         * Publishes a provider token. Called by the platform provider module, and
         * never persisted or logged here.
         */
        fun onToken(token: String, provider: String = "fcm") {
            val bridge = instance ?: return
            bridge.deviceToken = token
            bridge.emit(
                mapOf(
                    "type" to "token",
                    "value" to token,
                    "provider" to provider,
                )
            )
        }

        /** Publishes a notification that arrived while the process was alive. */
        fun onDisplay(data: Map<String, String>) {
            instance?.emit(data + mapOf("type" to "message"))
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
            val message = data + mapOf("type" to "interaction", "action_id" to actionId)
            if (bridge.events == null) {
                bridge.pendingLaunch = message
                return
            }
            bridge.emit(message)
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var events: EventChannel.EventSink? = null
    @Volatile
    private var deviceToken: String? = null
    private var pendingLaunch: Map<String, String>? = null
    private val pendingMessages = mutableListOf<Map<String, String>>()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "currentToken" -> result.success(
                mapOf(
                    "value" to (deviceToken ?: ""),
                    "provider" to "fcm",
                )
            )

            "ensureRegistration" -> {
                if (FirebaseApp.getApps(appContext).isNotEmpty()) {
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

            "takeInitialMessage" -> {
                val launch = pendingLaunch
                pendingLaunch = null
                result.success(launch)
            }

            "setVisibleSession" -> {
                // Android decides foreground presentation in Dart; the mirror is
                // accepted so both platforms answer the same channel contract.
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink?) {
        events = eventSink
        val pending = pendingMessages.toList()
        pendingMessages.clear()
        for (message in pending) {
            emit(message)
        }
    }

    override fun onCancel(arguments: Any?) {
        events = null
    }

    private fun emit(message: Map<String, String>) {
        mainHandler.post {
            val sink = events
            if (sink == null) {
                pendingMessages.add(message)
                return@post
            }
            sink.success(message)
        }
    }
}
