package com.eaststarai.sanad

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The push bridge binds to each engine: it is the channel the Client uses
        // to read its device token and to receive notifications. Without
        // google-services.json, Firebase stays uninitialized and no token exists.
        SanadPushBridge.attach(flutterEngine, applicationContext)
        SanadPushBridge.handleIntent(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        SanadPushBridge.detach(flutterEngine)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        SanadPushBridge.handleIntent(intent)
    }
}
