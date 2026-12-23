package com.eaststarai.sanad

import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var permissionsChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        sanitizeActivityIntent()
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        sanitizeActivityIntent()
        super.configureFlutterEngine(flutterEngine)
        // The push bridge binds to each engine: it is the channel the Client uses
        // to read its device token and to receive notifications. Without
        // google-services.json, Firebase stays uninitialized and no token exists.
        SanadPushBridge.attach(flutterEngine, applicationContext)
        SanadPushBridge.handleIntent(intent)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.eaststarai.sanad/permissions",
        )
        channel.setMethodCallHandler { call, result ->
            if (call.method == "checkNotificationAuthorization") {
                val enabled = NotificationManagerCompat.from(applicationContext).areNotificationsEnabled()
                // Android 13+ reports disabled both before the first prompt and
                // after refusal; Dart pairs this with the stored asked flag so
                // Android 12 and earlier stay unchanged.
                val answer = when {
                    enabled -> "granted"
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> "notDetermined"
                    else -> "denied"
                }
                result.success(answer)
            } else {
                result.notImplemented()
            }
        }
        permissionsChannel = channel
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        permissionsChannel?.setMethodCallHandler(null)
        permissionsChannel = null
        SanadPushBridge.detach(flutterEngine)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        val sanitized = SanadPushBridge.sanitizeForPlugin(intent)
        super.onNewIntent(sanitized)
        setIntent(sanitized)
        SanadPushBridge.handleIntent(sanitized)
    }

    private fun sanitizeActivityIntent() {
        intent?.let { setIntent(SanadPushBridge.sanitizeForPlugin(it)) }
    }
}
