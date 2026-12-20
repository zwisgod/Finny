package com.finny.finny;

import android.app.Notification;
import android.content.Context;
import android.content.SharedPreferences;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

public final class PaymentListener extends NotificationListenerService {
    private static final String PREFIX = "payment:";
    private static boolean connected;
    static Runnable changed;

    static SharedPreferences prefs(Context context) {
        return context.getSharedPreferences("finny_payment_inbox", Context.MODE_PRIVATE);
    }

    static boolean isReady() { return connected; }

    static void enable(Context context, boolean enabled) {
        SharedPreferences.Editor edit = prefs(context).edit();
        if (!enabled) edit.clear();
        else edit.putLong("since", System.currentTimeMillis());
        edit.apply();
    }

    static List<String> pending(Context context) {
        List<String> rows = new ArrayList<>();
        for (Map.Entry<String, ?> row : prefs(context).getAll().entrySet()) {
            if (row.getKey().startsWith(PREFIX)) rows.add(row.getKey() + "|" + row.getValue());
        }
        return rows;
    }

    static void ack(Context context, String id) {
        if (id == null || !id.startsWith(PREFIX)) return;
        SharedPreferences store = prefs(context);
        if (!store.contains(id)) return;
        store.edit().remove(id).putLong("seen:" + id, System.currentTimeMillis()).apply();
    }

    @Override public void onListenerConnected() {
        connected = true;
        if (!prefs(this).contains("since")) return;
        SharedPreferences store = prefs(this);
        SharedPreferences.Editor edit = store.edit();
        long cutoff = System.currentTimeMillis() - 7L * 86400000L;
        for (String key : store.getAll().keySet()) {
            if (key.startsWith("seen:") && store.getLong(key, 0) < cutoff) edit.remove(key);
        }
        edit.apply();
        try {
            StatusBarNotification[] active = getActiveNotifications();
            if (active != null) for (StatusBarNotification item : active) onNotificationPosted(item);
        } catch (SecurityException ignored) {
            connected = false;
        }
    }

    @Override public void onListenerDisconnected() { connected = false; }

    @Override public void onNotificationPosted(StatusBarNotification item) {
        if (item == null) return;
        String pkg = item.getPackageName();
        if (!PaymentNotice.WX.equals(pkg) && !PaymentNotice.ALI.equals(pkg)) return;
        SharedPreferences store = prefs(this);
        long when = item.getPostTime();
        if (when < store.getLong("since", Long.MAX_VALUE)) return;
        Notification n = item.getNotification();
        if (n == null || n.extras == null || (n.flags & Notification.FLAG_GROUP_SUMMARY) != 0 ||
            n.extras.containsKey(Notification.EXTRA_MESSAGES)) return;
        CharSequence title = n.extras.getCharSequence(Notification.EXTRA_TITLE);
        CharSequence body = n.extras.getCharSequence(Notification.EXTRA_TEXT);
        if (title == null || body == null) return;
        PaymentNotice p = PaymentNotice.parse(pkg, title.toString(), body.toString());
        if (p == null) return;
        // OS keys may be reused. A repost at another time is checked again in SQLite.
        String id = PREFIX + digest(item.getKey() + "|" + when);
        if (store.contains("seen:" + id) || store.contains(id)) return;
        store.edit().putString(id, when + "|" + p.channel + "|" + p.cents + "|" + p.merchant).apply();
        if (changed != null) changed.run();
    }

    private static String digest(String value) {
        try {
            byte[] bytes = MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8));
            StringBuilder output = new StringBuilder();
            for (byte b : bytes) output.append(Integer.toHexString((b & 255) | 256).substring(1));
            return output.toString();
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}
