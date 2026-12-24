package com.itamas;

import android.content.Context;
import android.content.SharedPreferences;

public final class AppConfig {
    public static final String MODE_REMOTE_SILENT = "remote_silent";
    public static final String MODE_LOCAL_AND_PUSH = "local_and_push";
    public static final String INCOMING_SCREEN_OFF = "off";
    public static final String INCOMING_SCREEN_ALWAYS = "always";
    public static final String INCOMING_SCREEN_LOCKSCREEN_ONLY = "lockscreen_only";
    private static final String FILE = "control";

    private AppConfig() {}

    public static String endpoint(Context context) {
        return "embedded://agent";
    }

    public static String token(Context context) {
        return "standalone-in-process";
    }

    public static String callAudioVolumeSelection(Context context) {
        String value = preferences(context).getString("call_audio_volume", "mute");
        return "minimum".equals(value) ? "minimum" : "mute";
    }

    public static void setCallAudioVolumeSelection(Context context, String value) {
        String normalized = "minimum".equals(value) ? "minimum" : "mute";
        preferences(context).edit().putString("call_audio_volume", normalized).apply();
    }

    public static String incomingCallScreenMode(Context context) {
        String value = preferences(context).getString("incoming_call_screen_mode", INCOMING_SCREEN_ALWAYS);
        if (INCOMING_SCREEN_OFF.equals(value)) return INCOMING_SCREEN_OFF;
        if (INCOMING_SCREEN_LOCKSCREEN_ONLY.equals(value)) return INCOMING_SCREEN_LOCKSCREEN_ONLY;
        return INCOMING_SCREEN_ALWAYS;
    }

    public static void setIncomingCallScreenMode(Context context, String value) {
        String normalized = INCOMING_SCREEN_OFF.equals(value) ? INCOMING_SCREEN_OFF
                : INCOMING_SCREEN_LOCKSCREEN_ONLY.equals(value) ? INCOMING_SCREEN_LOCKSCREEN_ONLY
                : INCOMING_SCREEN_ALWAYS;
        preferences(context).edit().putString("incoming_call_screen_mode", normalized).apply();
        BridgeLog.info("incoming_call_screen_mode_changed mode=" + normalized);
    }

    public static boolean isDeviceLockedOrScreenOff(Context context) {
        boolean screenOff = false;
        boolean locked = false;
        try {
            android.os.PowerManager pm = context.getSystemService(android.os.PowerManager.class);
            if (pm != null) screenOff = !pm.isInteractive();
        } catch (Throwable ignored) { }
        try {
            android.app.KeyguardManager km = context.getSystemService(android.app.KeyguardManager.class);
            if (km != null) locked = km.isKeyguardLocked();
        } catch (Throwable ignored) { }
        return screenOff || locked;
    }

    public static boolean keepScreenOffInCalls(Context context) {
        return preferences(context).getBoolean("keep_screen_off_in_calls", false);
    }

    public static void setKeepScreenOffInCalls(Context context, boolean enabled) {
        preferences(context).edit().putBoolean("keep_screen_off_in_calls", enabled).apply();
        BridgeLog.info("keep_screen_off_in_calls_changed enabled=" + enabled);
    }

    public static boolean shouldShowIncomingCallScreen(Context context) {
        if (keepScreenOffInCalls(context)) return false;
        String mode = incomingCallScreenMode(context);
        if (INCOMING_SCREEN_OFF.equals(mode)) return false;
        if (INCOMING_SCREEN_LOCKSCREEN_ONLY.equals(mode)) {
            return isDeviceLockedOrScreenOff(context);
        }
        return true;
    }

    static String callAudioVolumePolicy(Context context) {
        return LocalOutputMuteController.policyName(LocalOutputMuteController.configuredStrategy(
                callAudioVolumeSelection(context), android.os.Build.MANUFACTURER, android.os.Build.MODEL));
    }

    public static String mode(Context context) {
        return preferences(context).getString("mode", MODE_REMOTE_SILENT);
    }

    public static boolean configured(Context context) {
        return true;
    }

    public static boolean debugEnabled(Context context) {
        return preferences(context).getBoolean("debug_enabled", false);
    }

    public static void setDebugEnabled(Context context, boolean enabled) {
        preferences(context).edit().putBoolean("debug_enabled", enabled).apply();
    }

    public static boolean pinnedWidgetEnabled(Context context) {
        return preferences(context).getBoolean("pinned_status_widget_enabled", true);
    }

    public static void setPinnedWidgetEnabled(Context context, boolean enabled) {
        preferences(context).edit().putBoolean("pinned_status_widget_enabled", enabled).apply();
    }

    public static boolean pinnedWidgetCompact(Context context) {
        return preferences(context).getBoolean("pinned_status_widget_compact", false);
    }

    public static void setPinnedWidgetCompact(Context context, boolean compact) {
        preferences(context).edit().putBoolean("pinned_status_widget_compact", compact).apply();
    }

    public static void setMode(Context context, String mode) {
        String normalized = MODE_LOCAL_AND_PUSH.equals(mode) ? MODE_LOCAL_AND_PUSH : MODE_REMOTE_SILENT;
        preferences(context).edit().putString("mode", normalized).apply();
        StandaloneAgentService.start(context);
        BridgeLog.info("call_mode_changed mode=" + normalized);
    }

    public static void save(Context context, String endpoint, String token, String mode) {
        String normalizedMode = MODE_LOCAL_AND_PUSH.equals(mode) ? MODE_LOCAL_AND_PUSH : MODE_REMOTE_SILENT;
        preferences(context).edit().putString("mode", normalizedMode).apply();
        StandaloneAgentService.start(context);
    }

    private static SharedPreferences preferences(Context context) {
        return context.getSharedPreferences(FILE, Context.MODE_PRIVATE);
    }
}
