package com.itamas;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.provider.CallLog;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import android.util.Base64;
import org.json.JSONObject;
import java.io.File;
import java.io.RandomAccessFile;
import java.io.BufferedWriter;
import java.io.OutputStreamWriter;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/** On-demand history snapshots carried by the existing authenticated BLE channel. */
public final class AndroidHistoryExport {
    private record Snapshot(String owner, File file, long expiresAt) {}
    private static final Map<String, Snapshot> snapshots = new HashMap<>();
    private AndroidHistoryExport() {}

    public static synchronized JSONObject execute(Context context, String owner, String action, JSONObject input) throws Exception {
        expire();
        if ("history_begin".equals(action)) return begin(context, owner, input.optString("kind"));
        String token = input.getString("token");
        Snapshot snapshot = snapshots.get(token);
        if (snapshot == null || !snapshot.owner().equals(owner)) throw new SecurityException("history_transfer_expired");
        if ("history_end".equals(action)) {
            snapshots.remove(token);
            snapshot.file().delete();
            return new JSONObject().put("ok", true);
        }
        long offset = Long.parseLong(String.valueOf(input.get("offset")).trim());
        if (offset < 0 || offset > snapshot.file().length()) throw new IllegalArgumentException("invalid_offset");
        byte[] bytes = new byte[(int) Math.min(1500, snapshot.file().length() - offset)];
        try (RandomAccessFile file = new RandomAccessFile(snapshot.file(), "r")) {
            file.seek(offset);
            file.readFully(bytes);
        }
        return new JSONObject().put("offset", offset).put("data", Base64.encodeToString(bytes, Base64.NO_WRAP));
    }

    private static JSONObject begin(Context context, String owner, String kind) throws Exception {
        boolean sms = "sms".equals(kind);
        if (!sms && !"calls".equals(kind)) throw new IllegalArgumentException("invalid_history_kind");
        String permission = sms ? Manifest.permission.READ_SMS : Manifest.permission.READ_CALL_LOG;
        if (context.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
            throw new SecurityException(sms ? "Allow SMS access in Android settings" : "Allow call log access in Android settings");
        }
        // One snapshot per paired iPhone. Bounded lifetime also cleans up interrupted transfers.
        Iterator<Snapshot> previous = snapshots.values().iterator();
        while (previous.hasNext()) {
            Snapshot value = previous.next();
            if (value.owner().equals(owner)) { value.file().delete(); previous.remove(); }
        }
        if (snapshots.size() >= 4) throw new IllegalStateException("history_transfer_busy");
        File directory = new File(context.getCacheDir(), "history-export");
        if (!directory.isDirectory() && !directory.mkdirs()) throw new IllegalStateException("history_storage_unavailable");
        // Stale files from a killed process have no live tokens and can be discarded.
        File[] oldFiles = directory.listFiles();
        if (oldFiles != null) for (File file : oldFiles) {
            if (System.currentTimeMillis() - file.lastModified() > 60 * 60 * 1000L) file.delete();
        }
        File output = File.createTempFile("history-", ".json", directory);
        int count = 0;
        boolean complete = false;
        Uri uri = sms ? Uri.parse("content://sms") : CallLog.Calls.CONTENT_URI;
        String[] smsColumnsWithSub = new String[]{"_id", "address", "body", "date", "type", "sub_id"};
        String[] smsColumnsBase = new String[]{"_id", "address", "body", "date", "type"};
        String[] callColumns = new String[]{"_id", "number", "date", "duration", "type"};
        Map<Integer, String> subSlots = sms ? buildSubSlotMap(context) : null;
        boolean hasSubId = false;
        Cursor rawCursor;
        if (sms) {
            try {
                rawCursor = context.getContentResolver().query(uri, smsColumnsWithSub, "type IN (1,2)", null, "date DESC");
                hasSubId = true;
            } catch (IllegalArgumentException ignored) {
                rawCursor = context.getContentResolver().query(uri, smsColumnsBase, "type IN (1,2)", null, "date DESC");
            }
        } else {
            rawCursor = context.getContentResolver().query(uri, callColumns, null, null, "date DESC");
        }
        final int maxRecords = 500;
        try (Cursor cursor = rawCursor;
             BufferedWriter writer = new BufferedWriter(new OutputStreamWriter(new FileOutputStream(output), StandardCharsets.UTF_8))) {
            if (cursor == null) throw new IllegalStateException("history_provider_unavailable");
            writer.write("[");
            while (cursor.moveToNext() && count < maxRecords) {
                long id = cursor.getLong(0);
                long rawMillis = cursor.getLong(sms ? 3 : 2);
                Instant start = Instant.ofEpochMilli(Math.max(0L, rawMillis));
                int type = cursor.getInt(4);
                JSONObject row = new JSONObject();
                if (sms) {
                    String sender = cursor.isNull(1) ? "" : cursor.getString(1);
                    String body = cursor.isNull(2) ? "" : cursor.getString(2);
                    if (body.length() > 4000) body = body.substring(0, 4000);
                    row.put("sender", sender)
                        .put("content", body)
                        .put("timestamp", start.toString()).put("direction", type == 2 ? "outgoing" : "incoming")
                        .put("delivery_id", "android-history-sms:" + id).put("imported_from_android", true);
                    if (hasSubId && !cursor.isNull(5)) {
                        String slot = resolveSimSlot(subSlots, cursor.getInt(5));
                        if (!slot.isEmpty()) row.put("sim_slot", slot);
                    }
                } else {
                    long duration = Math.max(0, cursor.getLong(3));
                    Instant end = start.plusSeconds(duration);
                    row.put("id", "android-history-call:" + id).put("index", 0)
                        .put("android_id", "android-history-call:" + id)
                        .put("number", cursor.isNull(1) ? "" : cursor.getString(1))
                        .put("direction", type == CallLog.Calls.OUTGOING_TYPE ? "outgoing" : "incoming")
                        .put("state", "ended").put("started_at", start.toString()).put("updated_at", end.toString())
                        .put("ended_at", end.toString()).put("missed", type == CallLog.Calls.MISSED_TYPE)
                        .put("imported_from_android", true);
                    if (duration > 0) row.put("connected_at", start.toString());
                }
                if (count > 0) writer.write(",");
                writer.write(row.toString());
                count++;
            }
            writer.write("]");
            writer.flush();
            complete = true;
        } finally {
            if (!complete) output.delete();
        }
        String token = UUID.randomUUID().toString();
        snapshots.put(token, new Snapshot(owner, output, System.currentTimeMillis() + 60 * 60 * 1000L));
        BridgeLog.info("voble_history_export_begin kind=" + kind + " count=" + count + " bytes=" + output.length());
        return new JSONObject().put("token", token).put("total_bytes", output.length()).put("count", count);
    }

    private static Map<Integer, String> buildSubSlotMap(Context context) {
        Map<Integer, String> map = new HashMap<>();
        try {
            SubscriptionManager manager = context.getSystemService(SubscriptionManager.class);
            List<SubscriptionInfo> active = manager == null ? null : manager.getActiveSubscriptionInfoList();
            if (active != null) {
                for (SubscriptionInfo info : active) {
                    if (info == null) continue;
                    int slot = info.getSimSlotIndex();
                    if (slot >= 0) map.put(info.getSubscriptionId(), "SIM " + (slot + 1));
                }
            }
        } catch (RuntimeException ignored) { }
        return map;
    }

    private static String resolveSimSlot(Map<Integer, String> cache, int subId) {
        if (cache == null || subId < 0) return "";
        String cached = cache.get(subId);
        if (cached != null) return cached;
        String resolved = "";
        try {
            int slot = (android.os.Build.VERSION.SDK_INT < 29 ? Hanofer.slot(subId) : SubscriptionManager.getSlotIndex(subId));
            if (slot >= 0) resolved = "SIM " + (slot + 1);
        } catch (RuntimeException ignored) { }
        cache.put(subId, resolved);
        return resolved;
    }

    private static void expire() {
        Iterator<Snapshot> iterator = snapshots.values().iterator();
        while (iterator.hasNext()) {
            Snapshot snapshot = iterator.next();
            if (snapshot.expiresAt() < System.currentTimeMillis()) { snapshot.file().delete(); iterator.remove(); }
        }
    }
}
