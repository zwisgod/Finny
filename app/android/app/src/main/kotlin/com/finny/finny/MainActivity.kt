package com.finny.finny

import io.flutter.embedding.android.FlutterActivity
import android.content.Intent
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "finny/payments")
        PaymentListener.changed = Runnable { channel.invokeMethod("changed", null) }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "enabled" -> result.success(PaymentListener.prefs(this).contains("since"))
                "connected" -> result.success(PaymentListener.isReady())
                "enable" -> {
                    PaymentListener.enable(this, call.arguments == true)
                    result.success(null)
                }
                "settings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(null)
                    } catch (_: android.content.ActivityNotFoundException) {
                        result.error("settings", "请手动打开通知使用权设置", null)
                    }
                }
                "pending" -> result.success(PaymentListener.pending(this))
                "ack" -> {
                    PaymentListener.ack(this, call.arguments as? String)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        PaymentListener.changed = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
