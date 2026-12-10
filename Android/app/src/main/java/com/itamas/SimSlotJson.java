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

    public static void recordPreferredMode(int subscription, String mode) {
        if (subscription < 0 || mode == null) return;
        String label = switch (mode.toLowerCase(java.util.Locale.ROOT)) {
            case "5g", "auto" -> "NR";
            case "lte" -> "LTE";
            case "3g" -> "3G";
            case "2g" -> "2G";
            default -> "";
        };
        if (!label.isEmpty()) PREFERRED_MODES.put(subscription, label);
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

    private static String networkMode(Context context, int subscription) {
        if (subscription < 0) return "";
        try {
            android.telephony.TelephonyManager manager = context.getSystemService(android.telephony.TelephonyManager.class);
            android.telephony.TelephonyManager scoped = manager.createForSubscriptionId(subscription);
            int type = scoped.getDataNetworkType();
            String active = switch (type) {
                case 1 -> "GPRS";
                case 2 -> "EDGE";
                case 3 -> "UMTS";
                case 4 -> "CDMA";
                case 5 -> "EVDO_0";
                case 6 -> "EVDO_A";
                case 7 -> "1xRTT";
                case 8 -> "HSDPA";
                case 9 -> "HSUPA";
                case 10 -> "HSPA";
                case 11 -> "iDEN";
                case 12 -> "EVDO_B";
                case 13 -> "LTE";
                case 14 -> "eHRPD";
                case 15 -> "HSPA+";
                case 16 -> "GSM";
                case 17 -> "TD_SCDMA";
                case 18 -> "IWLAN";
                case 19 -> "LTE_CA";
                case 20 -> "NR";
                default -> "";
            };
            String preferred = PREFERRED_MODES.getOrDefault(subscription, "");
            if (preferred.isEmpty()) preferred = preferredModeLabel(scoped);
            if (!preferred.isEmpty()) {
                if ("NR".equals(preferred)) return "NR".equals(active) || active.isEmpty() ? "5G" : "5G (" + active + ")";
                if ("LTE".equals(preferred)) return active.isEmpty() ? "LTE" : "LTE".equals(active) || "LTE_CA".equals(active) ? "LTE" : "LTE (" + active + ")";
                if ("3G".equals(preferred)) return "3G";
                if ("2G".equals(preferred)) return "2G";
            }
            return active.isEmpty() ? "UNKNOWN" : active;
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
