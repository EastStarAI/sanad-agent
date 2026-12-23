package com.eaststarai.sanad

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * Forwards official FCM callbacks into [SanadPushBridge].
 *
 * Background and terminated notification messages are rendered by Android from
 * the relay's `notification` block and reach [MainActivity] as intent extras on
 * tap; foreground and data-only messages arrive here.
 */
class SanadFirebaseMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        SanadPushBridge.onToken(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val data = message.data.toMutableMap()
        // A withdrawal is silent: cancel the delivered notification and never
        // forward it as something to display.
        if (SanadPushBridgeCore.isWithdraw(data)) {
            SanadPushBridge.handleWithdraw(applicationContext, data)
            return
        }
        // The relay sends display copy in `notification` rather than `data`;
        // copy it in so Dart's single parser keeps the Agent copy in foreground.
        message.notification?.let { notification ->
            notification.title?.takeIf { it.isNotEmpty() && !data.containsKey("title") }
                ?.let { data["title"] = it }
            notification.body?.takeIf { it.isNotEmpty() && !data.containsKey("body") }
                ?.let { data["body"] = it }
        }
        SanadPushBridge.onDisplay(data)
    }
}
