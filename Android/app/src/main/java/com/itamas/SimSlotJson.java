package com.itamas;

import android.content.Context;
import android.telephony.SmsManager;
import org.json.JSONArray;
import org.json.JSONObject;

/**
 * Android-only JSON adapter for the paired iPhone's SIM selector. Kept separate
 * from DefaultCallAccount so the JVM account tests do not need org.json.
 * The list is display metadata only; identifiers are opaque Telecom handles and
 * numbers are never logged or persisted by this class.
 */
public final class SimSlotJson {
    private static final java.util.concurrent.ConcurrentHashMap<Integer, String> PREFERRED_MODES =
            new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ConcurrentHashMap<Integer, Long> PREFERRED_MODES_AT =
            new java.util.concurrent.ConcurrentHashMap<>();

    public static void recordPreferredMode(int subscription, String mode) {
        if (subscription < 0 || mode == null) return;
        String label = switch (mode.toLowerCase(java.util.Locale.ROOT)) {
            case "5g", "auto" -> "5G";
            case "lte" -> "LTE";
            case "3g" -> "3G";
            case "2g" -> "2G";
            default -> "";
        };
        if (!label.isEmpty()) {
            PREFERRED_MODES.put(subscription, label);
            PREFERRED_MODES_AT.put(subscription, android.os.SystemClock.elapsedRealtime());
        }
    }

    private SimSlotJson() {}

    public static JSONArray radioSlots(Context context) {
        JSONArray values = new JSONArray();
        try {
            android.telephony.SubscriptionManager manager = context.getSystemService(android.telephony.SubscriptionManager.class);
            java.util.List<android.telephony.SubscriptionInfo> active = manager.getActiveSubscriptionInfoList();
            if (active == null) return values;
            for (android.telephony.SubscriptionInfo info : active) {
                int sub = info.getSubscriptionId();
                values.put(new JSONObject()
                        .put("id", "radio:" + sub)
                        .put("label", "SIM " + (info.getSimSlotIndex() + 1))
                        .put("carrier_name", info.getCarrierName() == null ? "" : info.getCarrierName().toString())
                        .put("slot_index", info.getSimSlotIndex())
                        .put("sub_id", sub)
                        .put("signal_level", strength(context, sub))
                        .put("signal_dbm", signalDbm(context, sub))
                        .put("network_mode", networkMode(context, sub))
                        .put("default_data", sub == android.telephony.SubscriptionManager.getDefaultDataSubscriptionId()));
            }
        } catch (RuntimeException | org.json.JSONException ignored) { }
        return values;
    }

    private static Integer strength(Context context, int subscription) {
        if (android.os.Build.VERSION.SDK_INT < 28 || subscription < 0) return null;
        try {
            android.telephony.TelephonyManager manager = context.getSystemService(android.telephony.TelephonyManager.class);
            android.telephony.SignalStrength signal = manager.createForSubscriptionId(subscription).getSignalStrength();
            return signal == null ? null : signal.getLevel();
        } catch (RuntimeException unavailable) { return null; }
    }

    private static Integer signalDbm(Context context, int subscription) {
        if (android.os.Build.VERSION.SDK_INT < 29 || subscription < 0) return null;
        try {
            android.telephony.TelephonyManager manager = context.getSystemService(android.telephony.TelephonyManager.class);
            android.telephony.SignalStrength signal = manager.createForSubscriptionId(subscription).getSignalStrength();
            if (signal == null) return null;
            for (android.telephony.CellSignalStrength cell : signal.getCellSignalStrengths()) {
                int dbm = cell.getDbm();
                if (dbm < -1) return dbm;
            }
            return null;
        } catch (RuntimeException unavailable) { return null; }
    }

    private static String normalizeTech(int type) {
        return switch (type) {
            case 20 -> "5G";
            case 13, 19 -> "LTE";
            case 3, 5, 6, 8, 9, 10, 12, 14, 15, 17 -> "3G";
            case 1, 2, 4, 7, 11, 16 -> "2G";
            case 18 -> "Wi-Fi";
            default -> "";
        };
    }

    private static String networkMode(Context context, int subscription) {
        if (subscription < 0) return "";
        try {
            android.telephony.TelephonyManager manager = context.getSystemService(android.telephony.TelephonyManager.class);
            android.telephony.TelephonyManager scoped = manager.createForSubscriptionId(subscription);
            // 1. Check live 5G NSA/SA via ServiceState on Android 11+
            String live = "";
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                try {
                    android.telephony.ServiceState ss = scoped.getServiceState();
                    if (ss != null) {
                        for (android.telephony.NetworkRegistrationInfo nri : ss.getNetworkRegistrationInfoList()) {
                            if (nri == null) continue;
                            String s = nri.toString();
                            if (s.contains("nrState=CONNECTED")) {
                                live = "5G";
                                break;
                            }
                            if (live.isEmpty() && nri.isRegistered()) {
                                String t = normalizeTech(nri.getAccessNetworkTechnology());
                                if (!t.isEmpty()) live = t;
                            }
                        }
                    }
                } catch (Throwable ignored) { }
            }
            // 2. Live data network type (authoritative for internet SIM)
            if (live.isEmpty()) {
                live = normalizeTech(scoped.getDataNetworkType());
            }
            // 3. Fallback to voice network type for non-data SIM slots
            if (live.isEmpty()) {
                try { live = normalizeTech(scoped.getVoiceNetworkType()); } catch (Throwable ignored) { }
            }
            // 4. Short-lived (8s) optimistic hint right after user switched mode from iPhone
            Long setAt = PREFERRED_MODES_AT.get(subscription);
            if (setAt != null && (android.os.SystemClock.elapsedRealtime() - setAt) < 8_000L) {
                String recent = PREFERRED_MODES.getOrDefault(subscription, "");
                if (!recent.isEmpty() && live.isEmpty()) return recent;
            } else if (setAt != null) {
                PREFERRED_MODES.remove(subscription);
                PREFERRED_MODES_AT.remove(subscription);
            }
            if (!live.isEmpty()) return live;
            // 5. Fallback to user's live allowed network mode if radio is idle
            String pref = preferredModeLabel(scoped);
            if ("NR".equals(pref)) return "5G";
            if (!pref.isEmpty()) return pref;
            return "";
        } catch (RuntimeException unavailable) { return ""; }
    }

    private static String preferredModeLabel(android.telephony.TelephonyManager scoped) {
        if (android.os.Build.VERSION.SDK_INT >= 31) {
            try {
                long mask = scoped.getAllowedNetworkTypesForReason(
                        android.telephony.TelephonyManager.ALLOWED_NETWORK_TYPES_REASON_USER);
                if (mask > 0) {
                    boolean hasNr = (mask & android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_NR) != 0;
                    boolean hasLte = (mask & android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_LTE) != 0;
                    boolean hasUmts = (mask & android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_UMTS) != 0;
                    if (hasNr) return "NR";
                    if (hasLte) return "LTE";
                    if (hasUmts) return "3G";
                }
            } catch (Throwable ignored) { }
        }
        return "";
    }

    public static JSONArray slots(Context context) {
        JSONArray values = new JSONArray();
        try {
            DefaultCallAccount.Snapshot snapshot = DefaultCallAccount.snapshot(context);
            if (!snapshot.error().isEmpty()) return values;
            String selected = DefaultCallAccount.selectedKey(context);
            for (DefaultCallAccount.Account account : snapshot.accounts()) {
                int subscription = account.subscriptionId();
                values.put(new JSONObject()
                        .put("id", account.key())
                        .put("label", account.label())
                        .put("number", account.number())
                        .put("default", account.key().equals(selected))
                        .put("signal_level", strength(context, subscription))
                        .put("signal_dbm", signalDbm(context, subscription))
                        .put("network_mode", networkMode(context, subscription))
                        .put("default_data", subscription >= 0 && subscription == android.telephony.SubscriptionManager.getDefaultDataSubscriptionId())
                        .put("slot_index", account.slotIndex())
                        .put("sub_id", account.subscriptionId())
                        .put("carrier_name", account.carrierName())
                        .put("is_embedded", account.embedded())
                        .put("is_default_voice", account.defaultVoice())
                        .put("is_default_sms", account.defaultSms()
                                || account.subscriptionId() == SmsManager.getDefaultSmsSubscriptionId()));
            }
        } catch (RuntimeException | org.json.JSONException ignored) {
            // A missing permission or OEM restriction leaves the selector hidden.
        }
        return values;
    }
}
