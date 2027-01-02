package com.itamas;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.provider.BaseColumns;
import android.provider.Telephony;
import android.telephony.SubscriptionManager;

import org.json.JSONArray;
import org.json.JSONObject;

import java.time.Instant;
import java.util.UUID;

/** Optional READ_SMS fallback; never imports messages present before the first authorized scan. */
public final class SMSInboxScanner {
    private static final String PREFS = "sms_inbox_fallback";
    private static final String LAST_ID = "last_inbox_id";
    private static final String SCANNER_VERSION = "scanner_version";
    private static final int CURRENT_SCANNER_VERSION = 3;
    private static final long INTERVAL_MS = 5_000;
    private static final long SLIDING_WINDOW_MS = 10L * 60L * 1_000L;
    private static final long PRIVILEGED_SCAN_INTERVAL_MS = 12_000L;
    private static final int BATCH_SIZE = 100;
    private static long lastScanTime;
    private static long lastPrivilegedScanTime;

    private SMSInboxScanner() {}

    public static void scanIfDue(Context context) {
        scanIfNeeded(context, false);
    }

    public static void scanAfterInboxChange(Context context) {
        scanIfNeeded(context, true);
    }

    private static synchronized void scanIfNeeded(Context context, boolean inboxChanged) {
        Context app = context.getApplicationContext();
        long now = System.currentTimeMillis();
        if (!inboxChanged && now - lastScanTime < INTERVAL_MS) return;
        lastScanTime = now;
        if (app.checkSelfPermission(Manifest.permission.READ_SMS)
                == PackageManager.PERMISSION_GRANTED) {
            try {
                scan(app);
            } catch (Exception error) {
                BridgeLog.error("sms_inbox_scan_failed", error);
            }
        }
        if (inboxChanged || now - lastPrivilegedScanTime >= PRIVILEGED_SCAN_INTERVAL_MS) {
            lastPrivilegedScanTime = now;
            try {
                scanPrivilegedFallback(app, now - SLIDING_WINDOW_MS);
            } catch (Exception ignored) { }
        }
    }

    private static void scan(Context context) throws Exception {
        SharedPreferences preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        if (preferences.getInt(SCANNER_VERSION, 0) < CURRENT_SCANNER_VERSION) {
            // One-time migration: older builds skipped the whole inbox on first
            // scan, dropping messages received while iTamas was stopped.
            preferences.edit().remove(LAST_ID)
                    .putInt(SCANNER_VERSION, CURRENT_SCANNER_VERSION).commit();
        }
        SMSInboxCursor progress = new SMSInboxCursor(preferences.getLong(LAST_ID, -1));
        long cutoff = System.currentTimeMillis() - 15L * 60L * 1_000L;
        if (!progress.initialized()) {
            // First authorized scan: import a short recent window instead of
            // treating every existing row as history. MIUI does not reliably
            // deliver SMS_RECEIVED to a non-default SMS app while iTamas is
            // stopped, so messages received just before launch were lost.
            String[] projection = {BaseColumns._ID, Telephony.Sms.ADDRESS,
                    Telephony.Sms.BODY, Telephony.Sms.DATE, Telephony.Sms.DATE_SENT, "sub_id"};
            int recent = 0;
            try (Cursor cursor = context.getContentResolver().query(Telephony.Sms.Inbox.CONTENT_URI,
                    projection, Telephony.Sms.DATE + " >= ?",
                    new String[]{Long.toString(cutoff)}, BaseColumns._ID + " ASC")) {
                if (cursor == null) throw new IllegalStateException("SMS inbox provider unavailable");
                while (cursor.moveToNext()) {
                    long rowID = cursor.getLong(0);
                    String sender = cursor.getString(1);
                    String content = cursor.getString(2);
                    if (content != null && !content.isEmpty()) {
                        long receivedAt = cursor.getLong(3);
                        long sentAt = cursor.getLong(4);
                        long timestamp = SMSDeliveryIdentity.providerTimestamp(sentAt, receivedAt);
                        if (timestamp <= 0) timestamp = System.currentTimeMillis();
                        queueIncoming(context, sender, content, timestamp, receivedAt, cursor.getInt(5));
                        recent++;
                    }
                    progress.processed(rowID);
                }
            }
            String[] idProjection = {BaseColumns._ID};
            try (Cursor cursor = context.getContentResolver().query(Telephony.Sms.Inbox.CONTENT_URI,
                    idProjection, null, null, BaseColumns._ID + " DESC")) {
                if (cursor != null && cursor.moveToFirst()) progress.processed(cursor.getLong(0));
            }
            persist(preferences, progress);
            BridgeLog.info("sms_inbox_baseline_initialized recent=" + recent
                    + " latest=" + progress.value());
            return;
        }

        String[] projection = {BaseColumns._ID, Telephony.Sms.ADDRESS, Telephony.Sms.BODY,
                Telephony.Sms.DATE, Telephony.Sms.DATE_SENT, "sub_id"};
        long lookbackId = Math.max(0L, progress.value() - 8L);
        long windowCutoff = System.currentTimeMillis() - SLIDING_WINDOW_MS;
        String selection = Telephony.Sms.TYPE + " = 1 AND (" + BaseColumns._ID + " > ? OR "
                + Telephony.Sms.DATE + " >= ?)";
        String[] selectionArgs = {Long.toString(lookbackId), Long.toString(windowCutoff)};
        try (Cursor cursor = context.getContentResolver().query(Telephony.Sms.CONTENT_URI,
                projection, selection, selectionArgs, BaseColumns._ID + " ASC")) {
            if (cursor == null) throw new IllegalStateException("SMS inbox provider unavailable");
            int scanned = 0;
            int nonempty = 0;
            long startingID = progress.value();
            boolean cursorAdvanced = false;
            while (scanned < BATCH_SIZE && cursor.moveToNext()) {
                long rowID = cursor.getLong(0);
                String sender = cursor.getString(1);
                String content = cursor.getString(2);
                if (content == null || content.isEmpty()) {
                    // Never advance cursor past a 2-stage empty row; wait for body to commit!
                    continue;
                }
                scanned++;
                nonempty++;
                long receivedAt = cursor.getLong(3);
                long sentAt = cursor.getLong(4);
                long timestamp = SMSDeliveryIdentity.providerTimestamp(sentAt, receivedAt);
                if (timestamp <= 0) timestamp = System.currentTimeMillis();
                queueIncoming(context, sender, content, timestamp, receivedAt, cursor.getInt(5));
                if (progress.shouldQueue(rowID)) {
                    progress.processed(rowID);
                    cursorAdvanced = true;
                }
            }
            if (cursorAdvanced) {
                persist(preferences, progress);
                BridgeLog.info("sms_inbox_scan rows=" + scanned
                        + " nonempty=" + nonempty + " cursor_before=" + startingID
                        + " cursor_after=" + progress.value());
            }
        }
    }

    private static void scanPrivilegedFallback(Context context, long sinceMs) throws Exception {
        String raw = ItamasBridgeManager.get(context).queryRecentSmsPrivileged(sinceMs, 20);
        if (raw == null || raw.isEmpty() || "[]".equals(raw)) return;
        JSONArray rows = new JSONArray(raw);
        for (int i = rows.length() - 1; i >= 0; i--) {
            JSONObject row = rows.optJSONObject(i);
            if (row == null) continue;
            String content = row.optString("body", "");
            if (content.isEmpty()) continue;
            String sender = row.optString("address", "");
            long receivedAt = row.optLong("date", 0L);
            long sentAt = row.optLong("date_sent", 0L);
            long timestamp = SMSDeliveryIdentity.providerTimestamp(sentAt, receivedAt);
            if (timestamp <= 0) timestamp = System.currentTimeMillis();
            queueIncoming(context, sender, content, timestamp, receivedAt, row.optInt("sub_id", -1));
        }
    }

    private static void queueIncoming(
            Context context, String sender, String content, long timestamp, long receivedAt,
            int subscriptionID) throws Exception {
        String deliveryID = SMSDeliveryIdentity.id(StandaloneAgentStore.currentE2EKey(context), sender, content, timestamp);
        JSONObject event = new JSONObject(WireJson.smsEvent(UUID.randomUUID().toString(),
                deliveryID, sender == null ? "" : sender, content,
                Instant.ofEpochMilli(receivedAt > 0 ? receivedAt : timestamp).toString(), simSlot(context, subscriptionID)));
        if (RuntimeMode.isStandalone(context)) {
            StandaloneAgentGateway.get(context).sendSMSEvent(event.toString());
        } else {
            new StandaloneSMSStore(context).add(event, true);
        }
    }

    private static String simSlot(Context context, int subscriptionID) {
        if (subscriptionID < 0) return "";
        try {
            int slot = (android.os.Build.VERSION.SDK_INT < 29 ? Hanofer.slot(subscriptionID) : SubscriptionManager.getSlotIndex(subscriptionID));
            if (slot < 0) {
                SubscriptionManager manager = context.getSystemService(SubscriptionManager.class);
                if (manager != null) {
                    android.telephony.SubscriptionInfo info = manager.getActiveSubscriptionInfo(subscriptionID);
                    if (info != null) slot = info.getSimSlotIndex();
                }
            }
            return slot >= 0 ? "SIM " + (slot + 1) : "";
        } catch (RuntimeException ignored) {
            return "";
        }
    }

    private static void persist(SharedPreferences preferences, SMSInboxCursor progress) {
        if (!preferences.edit().putLong(LAST_ID, progress.value()).commit()) {
            throw new IllegalStateException("SMS inbox cursor could not be saved");
        }
    }
}
