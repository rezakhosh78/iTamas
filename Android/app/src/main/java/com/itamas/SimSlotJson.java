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
    private static final java.util.concurrent.ConcurrentHashMap<Integer, Long> LIVE_DISPLAY_MODES_AT =
            new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ConcurrentHashMap<Integer, Long> LAST_5G_AT =
            new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ConcurrentHashMap<Integer, String> LAST_5G_LABEL =
            new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ConcurrentHashMap<Integer, String> LIVE_SERVICE_STATES =
            new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ConcurrentHashMap<Integer, Integer> LIVE_SIGNAL_LEVELS =
            new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ConcurrentHashMap<Integer, Integer> LIVE_SIGNAL_DBMS =
            new java.util.concurrent.ConcurrentHashMap<>();
    private static final long NR_NSA_HOLD_MS = 3_000L;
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
            implements android.telephony.TelephonyCallback.DisplayInfoListener,
                       android.telephony.TelephonyCallback.ServiceStateListener,
                       android.telephony.TelephonyCallback.SignalStrengthsListener {
        private final int subscription;
        private final Runnable onChange;
        DisplayInfoCallback(int subscription, Runnable onChange) {
            this.subscription = subscription;
            this.onChange = onChange;
        }
        @Override
        public void onSignalStrengthsChanged(android.telephony.SignalStrength signalStrength) {
            recordSignalStrength(subscription, signalStrength);
            if (onChange != null) {
                try { onChange.run(); } catch (Throwable ignored) { }
            }
        }
        @Override
        public void onServiceStateChanged(android.telephony.ServiceState serviceState) {
            recordServiceState(subscription, serviceState);
            if (onChange != null) {
                try { onChange.run(); } catch (Throwable ignored) { }
            }
        }
        @Override
        public void onDisplayInfoChanged(android.telephony.TelephonyDisplayInfo info) {
            String label = labelForDisplayInfo(info);
            String prev = LIVE_DISPLAY_MODES.get(subscription);
            long now = android.os.SystemClock.elapsedRealtime();
            if ("5G".equals(label) || "5G+".equals(label)) {
                LAST_5G_AT.put(subscription, now);
                LAST_5G_LABEL.put(subscription, label);
            } else if ("3G".equals(label) || "2G".equals(label)) {
                LAST_5G_AT.remove(subscription);
                LAST_5G_LABEL.remove(subscription);
            }
            if (label != null && !label.isEmpty()) {
                LIVE_DISPLAY_MODES.put(subscription, label);
                LIVE_DISPLAY_MODES_AT.put(subscription, now);
            } else {
                LIVE_DISPLAY_MODES.remove(subscription);
                LIVE_DISPLAY_MODES_AT.remove(subscription);
            }
            // Suppress transient 5G -> LTE RRC_IDLE flaps while within the 5G NSA hold window.
            boolean transientLteDip = ("LTE".equals(label) || "LTE+".equals(label))
                    && ("5G".equals(prev) || "5G+".equals(prev))
                    && LAST_5G_AT.containsKey(subscription)
                    && (now - LAST_5G_AT.get(subscription)) < NR_NSA_HOLD_MS;
            if (!transientLteDip && !java.util.Objects.equals(prev, label) && onChange != null) {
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

    public static void recordSignalStrength(int subscription, android.telephony.SignalStrength signal) {
        if (subscription < 0 || signal == null) return;
        try {
            if (android.os.Build.VERSION.SDK_INT >= 28) {
                int level = signal.getLevel();
                if (level > 0) {
                    LIVE_SIGNAL_LEVELS.put(subscription, Math.min(4, level));
                }
            }
            if (android.os.Build.VERSION.SDK_INT >= 29) {
                for (android.telephony.CellSignalStrength cell : signal.getCellSignalStrengths()) {
                    int dbm = cell.getDbm();
                    if (dbm < -1) {
                        LIVE_SIGNAL_DBMS.put(subscription, dbm);
                        if (!LIVE_SIGNAL_LEVELS.containsKey(subscription)) {
                            int derived = dbm >= -85 ? 4 : dbm >= -98 ? 3 : dbm >= -110 ? 2 : 1;
                            LIVE_SIGNAL_LEVELS.put(subscription, derived);
                        }
                        break;
                    }
                }
            }
        } catch (Throwable ignored) { }
    }

    public static void recordServiceState(int subscription, android.telephony.ServiceState ss) {
        if (subscription < 0 || ss == null) return;
        String classified = classifyServiceState(ss);
        if (classified != null && !classified.isEmpty()) {
            LIVE_SERVICE_STATES.put(subscription, classified);
            if (!"in_service".equals(classified)) {
                LIVE_SIGNAL_LEVELS.remove(subscription);
                LIVE_SIGNAL_DBMS.remove(subscription);
            }
        }
    }

    private static String classifyServiceState(android.telephony.ServiceState ss) {
        if (ss == null) return "";
        int state = ss.getState();
        if (state == android.telephony.ServiceState.STATE_IN_SERVICE) {
            return "in_service";
        }
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            try {
                for (android.telephony.NetworkRegistrationInfo nri : ss.getNetworkRegistrationInfoList()) {
                    if (nri != null
                            && nri.getTransportType() == android.telephony.AccessNetworkConstants.TRANSPORT_TYPE_WWAN
                            && nri.isRegistered()) {
                        return "in_service";
                    }
                }
            } catch (Throwable ignored) { }
        }
        if (state == android.telephony.ServiceState.STATE_POWER_OFF) return "power_off";
        if (state == android.telephony.ServiceState.STATE_EMERGENCY_ONLY) return "emergency_only";
        return "no_service";
    }

    private static boolean isAirplaneModeOn(Context context) {
        try {
            return android.provider.Settings.Global.getInt(
                    context.getContentResolver(),
                    android.provider.Settings.Global.AIRPLANE_MODE_ON, 0) != 0;
        } catch (Throwable ignored) {
            return false;
        }
    }

    static String resolveServiceState(Context context, int subscription) {
        if (isAirplaneModeOn(context)) return "airplane";
        if (subscription >= 0) {
            try {
                android.telephony.TelephonyManager manager = context.getSystemService(android.telephony.TelephonyManager.class);
                if (manager != null) {
                    android.telephony.ServiceState ss = manager.createForSubscriptionId(subscription).getServiceState();
                    if (ss != null) {
                        String live = classifyServiceState(ss);
                        if (!live.isEmpty()) {
                            LIVE_SERVICE_STATES.put(subscription, live);
                            return live;
                        }
                    }
                }
            } catch (Throwable ignored) { }
            String cached = LIVE_SERVICE_STATES.get(subscription);
            if (cached != null && !cached.isEmpty()) return cached;
        }
        return "in_service";
    }

    public static String preferredMode(int subscription) {
        if (subscription < 0) return "";
        String v = PREFERRED_MODES.get(subscription);
        return v == null ? "" : v;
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
            if (!"5G".equals(label)) {
                LAST_5G_AT.remove(subscription);
                LAST_5G_LABEL.remove(subscription);
                LIVE_DISPLAY_MODES.remove(subscription);
            }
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
                String svcState = resolveServiceState(context, sub);
                boolean inService = "in_service".equals(svcState);
                values.put(new JSONObject()
                        .put("id", "radio:" + sub)
                        .put("label", "SIM " + (info.getSimSlotIndex() + 1))
                        .put("carrier_name", DefaultCallAccount.cleanCarrierName(context, info, sub, ""))
                        .put("slot_index", info.getSimSlotIndex())
                        .put("sub_id", sub)
                        .put("in_service", inService)
                        .put("service_state", svcState)
                        .put("signal_level", inService ? strength(context, sub) : 0)
                        .put("signal_dbm", inService ? signalDbm(context, sub) : JSONObject.NULL)
                        .put("network_mode", inService ? networkMode(context, sub) : "")
                        .put("default_data", sub == android.telephony.SubscriptionManager.getDefaultDataSubscriptionId()));
            }
        } catch (RuntimeException | org.json.JSONException ignored) { }
        return values;
    }

    private static Integer strength(Context context, int subscription) {
        if (android.os.Build.VERSION.SDK_INT < 28 || subscription < 0) return null;
        try {
            android.telephony.TelephonyManager manager = context.getSystemService(android.telephony.TelephonyManager.class);
            android.telephony.SignalStrength signal = manager == null ? null
                    : manager.createForSubscriptionId(subscription).getSignalStrength();
            if (signal != null) {
                recordSignalStrength(subscription, signal);
                int level = signal.getLevel();
                if (level > 0) return Math.min(4, level);
            }
        } catch (RuntimeException ignored) { }
        // While SIM is registered in_service, MediaTek/Android 14-15 can transiently return
        // null or level=0 from getSignalStrength() during screen-off/Doze; use live callback cache.
        Integer cached = LIVE_SIGNAL_LEVELS.get(subscription);
        if (cached != null && cached > 0) return cached;
        Integer dbm = LIVE_SIGNAL_DBMS.get(subscription);
        if (dbm != null && dbm < -1) {
            return dbm >= -85 ? 4 : dbm >= -98 ? 3 : dbm >= -110 ? 2 : 1;
        }
        return 1;
    }

    private static Integer signalDbm(Context context, int subscription) {
        if (android.os.Build.VERSION.SDK_INT < 29 || subscription < 0) return null;
        try {
            android.telephony.TelephonyManager manager = context.getSystemService(android.telephony.TelephonyManager.class);
            android.telephony.SignalStrength signal = manager == null ? null
                    : manager.createForSubscriptionId(subscription).getSignalStrength();
            if (signal != null) {
                recordSignalStrength(subscription, signal);
                for (android.telephony.CellSignalStrength cell : signal.getCellSignalStrengths()) {
                    int dbm = cell.getDbm();
                    if (dbm < -1) return dbm;
                }
            }
        } catch (RuntimeException ignored) { }
        return LIVE_SIGNAL_DBMS.get(subscription);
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
            long now = android.os.SystemClock.elapsedRealtime();
            String pref = preferredModeLabel(scoped);
            boolean nrExplicitlyDisabled = "LTE".equals(pref) || "3G".equals(pref) || "2G".equals(pref);

            // 1. Check live DisplayInfo (Android 12+ status bar signal).
            // When screen is OFF, Android pauses DisplayInfo callbacks; ignore stale entries (>5s old)
            // so live ServiceState / DataNetworkType updates SIM Manager immediately without waking the screen!
            boolean screenInteractive = true;
            try {
                android.os.PowerManager pm = context.getSystemService(android.os.PowerManager.class);
                if (pm != null) screenInteractive = pm.isInteractive();
            } catch (Throwable ignored) { }
            String displayLive = LIVE_DISPLAY_MODES.get(subscription);
            if (!screenInteractive && displayLive != null) {
                Long dispAt = LIVE_DISPLAY_MODES_AT.get(subscription);
                if (dispAt == null || (now - dispAt) > 5_000L) {
                    displayLive = null;
                }
            }
            if (!nrExplicitlyDisabled && ("5G+".equals(displayLive) || "5G".equals(displayLive))) {
                LAST_5G_AT.put(subscription, now);
                LAST_5G_LABEL.put(subscription, displayLive);
                return displayLive;
            }

            // 2. Check live ServiceState for 5G SA/NSA (CONNECTED or NOT_RESTRICTED upper-layer indication)
            String ssLive = "";
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                try {
                    android.telephony.ServiceState ss = scoped.getServiceState();
                    if (ss != null) {
                        for (android.telephony.NetworkRegistrationInfo nri : ss.getNetworkRegistrationInfoList()) {
                            if (nri == null) continue;
                            String s = nri.toString();
                            if (!nrExplicitlyDisabled
                                    && (s.contains("nrState=CONNECTED") || s.contains("nrState=NOT_RESTRICTED"))) {
                                ssLive = "5G";
                                break;
                            }
                            if (nri.isRegistered()) {
                                String t = normalizeTech(nri.getAccessNetworkTechnology());
                                if ("5G".equals(t) && !nrExplicitlyDisabled) { ssLive = "5G"; break; }
                                if ("LTE".equals(t) && s.contains("isUsingCarrierAggregation=true")) {
                                    ssLive = "LTE+";
                                } else if (ssLive.isEmpty() && !t.isEmpty()) {
                                    ssLive = t;
                                }
                            }
                        }
                    }
                } catch (Throwable ignored) { }
            }
            if ("5G".equals(ssLive)) {
                String label = "5G+".equals(LAST_5G_LABEL.get(subscription)) ? "5G+" : "5G";
                LAST_5G_AT.put(subscription, now);
                LAST_5G_LABEL.put(subscription, label);
                return label;
            }

            // 3. Resolve best non-5G live tech (DisplayInfo > ServiceState > DataType > VoiceType)
            String live = (displayLive != null && !displayLive.isEmpty()) ? displayLive : ssLive;
            if (live.isEmpty()) {
                live = normalizeTech(scoped.getDataNetworkType());
            }
            if (live.isEmpty()) {
                try { live = normalizeTech(scoped.getVoiceNetworkType()); } catch (Throwable ignored) { }
            }

            // 4. 5G NSA RRC_IDLE hysteresis: if the anchor cell is LTE/LTE+ and NR is enabled,
            // hold the 5G icon for 45s just like Android SystemUI so SIM Manager never flaps 5G <-> LTE!
            if (!nrExplicitlyDisabled && ("LTE".equals(live) || "LTE+".equals(live))) {
                Long last5g = LAST_5G_AT.get(subscription);
                if (last5g != null && (now - last5g) < NR_NSA_HOLD_MS) {
                    String held = LAST_5G_LABEL.get(subscription);
                    return (held != null && !held.isEmpty()) ? held : "5G";
                }
            } else if ("3G".equals(live) || "2G".equals(live)) {
                LAST_5G_AT.remove(subscription);
                LAST_5G_LABEL.remove(subscription);
            }

            // 5. Short-lived (8s) optimistic hint right after user switched mode from iPhone
            Long setAt = PREFERRED_MODES_AT.get(subscription);
            if (setAt != null && (now - setAt) < 8_000L) {
                String recent = PREFERRED_MODES.getOrDefault(subscription, "");
                if (!recent.isEmpty() && live.isEmpty()) return recent;
            } else if (setAt != null) {
                PREFERRED_MODES.remove(subscription);
                PREFERRED_MODES_AT.remove(subscription);
            }
            if (!live.isEmpty()) return live;

            // 6. Fallback to user's live allowed network mode if radio is idle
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
                String svcState = resolveServiceState(context, subscription);
                boolean inService = "in_service".equals(svcState);
                values.put(new JSONObject()
                        .put("id", account.key())
                        .put("label", account.label())
                        .put("number", account.number())
                        .put("default", account.key().equals(selected))
                        .put("in_service", inService)
                        .put("service_state", svcState)
                        .put("signal_level", inService ? strength(context, subscription) : 0)
                        .put("signal_dbm", inService ? signalDbm(context, subscription) : JSONObject.NULL)
                        .put("network_mode", inService ? networkMode(context, subscription) : "")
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
