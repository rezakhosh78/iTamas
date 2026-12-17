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
    private static final java.util.concurrent.ConcurrentHashMap<Integer, String> LIVE_DISPLAY_MODES =
            new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, Object> REGISTERED_CALLBACKS = new java.util.HashMap<>();
    private static android.telephony.TelephonyManager registeredTelephonyRoot;

    public static synchronized void startDisplayListeners(Context context, Runnable onChange) {
        stopDisplayListeners();
        if (context == null || android.os.Build.VERSION.SDK_INT < 31) return;
        try {
            android.telephony.SubscriptionManager sm = context.getSystemService(android.telephony.SubscriptionManager.class);
            android.telephony.TelephonyManager tm = context.getSystemService(android.telephony.TelephonyManager.class);
            if (sm == null || tm == null) return;
            java.util.List<android.telephony.SubscriptionInfo> active = sm.getActiveSubscriptionInfoList();
            if (active == null) return;
            registeredTelephonyRoot = tm;
            java.util.concurrent.Executor exec = context.getMainExecutor();
            for (android.telephony.SubscriptionInfo info : active) {
                final int sub = info.getSubscriptionId();
                if (sub < 0) continue;
                android.telephony.TelephonyManager scoped = tm.createForSubscriptionId(sub);
                android.telephony.TelephonyCallback cb = new DisplayInfoCallback(sub, onChange);
                try {
                    scoped.registerTelephonyCallback(exec, cb);
                    REGISTERED_CALLBACKS.put(sub, cb);
                } catch (Throwable ignored) { }
            }
        } catch (Throwable ignored) { }
    }

    public static synchronized void stopDisplayListeners() {
        if (android.os.Build.VERSION.SDK_INT >= 31 && registeredTelephonyRoot != null) {
            for (java.util.Map.Entry<Integer, Object> entry : REGISTERED_CALLBACKS.entrySet()) {
                try {
                    registeredTelephonyRoot.createForSubscriptionId(entry.getKey())
                            .unregisterTelephonyCallback((android.telephony.TelephonyCallback) entry.getValue());
                } catch (Throwable ignored) { }
            }
        }
        REGISTERED_CALLBACKS.clear();
        registeredTelephonyRoot = null;
    }

    @androidx.annotation.RequiresApi(31)
    private static final class DisplayInfoCallback extends android.telephony.TelephonyCallback
            implements android.telephony.TelephonyCallback.DisplayInfoListener {
        private final int subscription;
        private final Runnable onChange;
        DisplayInfoCallback(int subscription, Runnable onChange) {
            this.subscription = subscription;
            this.onChange = onChange;
        }
        @Override
        public void onDisplayInfoChanged(android.telephony.TelephonyDisplayInfo info) {
            String label = labelForDisplayInfo(info);
            String prev = LIVE_DISPLAY_MODES.get(subscription);
            if (label != null && !label.isEmpty()) {
                LIVE_DISPLAY_MODES.put(subscription, label);
            } else {
                LIVE_DISPLAY_MODES.remove(subscription);
            }
            if (!java.util.Objects.equals(prev, label) && onChange != null) {
                try { onChange.run(); } catch (Throwable ignored) { }
            }
        }
    }

    @androidx.annotation.RequiresApi(30)
    private static String labelForDisplayInfo(android.telephony.TelephonyDisplayInfo info) {
        if (info == null) return "";
        int override = info.getOverrideNetworkType();
        if (override == android.telephony.TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED) return "5G+";
        if (override == android.telephony.TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA
                || override == 4 /* OVERRIDE_NETWORK_TYPE_NR_NSA_MMWAVE */) return "5G";
        if (override == android.telephony.TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_ADVANCED_PRO
                || override == android.telephony.TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_CA) return "LTE+";
        return normalizeTech(info.getNetworkType());
    }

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
            // 0. Exact live Android status-bar DisplayInfo (5G+, 5G, LTE+, LTE, 3G, 2G)
            String displayLive = LIVE_DISPLAY_MODES.get(subscription);
            if (displayLive != null && !displayLive.isEmpty()) {
                return displayLive;
            }
            // 1. Check live 5G NSA/SA and LTE+ via ServiceState on Android 11+
            String live = "";
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                try {
                    android.telephony.ServiceState ss = scoped.getServiceState();
                    if (ss != null) {
                        for (android.telephony.NetworkRegistrationInfo nri : ss.getNetworkRegistrationInfoList()) {
                            if (nri == null) continue;
                            String s = nri.toString();
                            if (s.contains("nrState=CONNECTED") || s.contains("nrState=NOT_RESTRICTED")) {
                                live = "5G";
                                break;
                            }
                            if (nri.isRegistered()) {
                                String t = normalizeTech(nri.getAccessNetworkTechnology());
                                if ("5G".equals(t)) { live = "5G"; break; }
                                if ("LTE".equals(t) && s.contains("isUsingCarrierAggregation=true")) {
                                    live = "LTE+";
                                } else if (live.isEmpty() && !t.isEmpty()) {
                                    live = t;
                                }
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
