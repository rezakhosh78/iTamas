package com.itamas;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.net.Uri;
import android.os.Build;
import android.os.SystemClock;
import android.widget.RemoteViews;

public final class BridgeNotification {
    public static final String CHANNEL = "airsim_bridge_status";
    public static final String CHANNEL_PINNED_WIDGET = "itamas_pinned_status_widget_v1";
    public static final String GROUP = "airsim_services";
    private static final String CALL_CHANNEL = "airsim_incoming_calls_v2";
    public static final int WATCHDOG_ID = 5071;
    public static final int RECOVERY_ID = 5074;
    private static final int CALL_ID = 5072;
    public static final int VOWLAN_ID = 5073;

    private static volatile String lastWidgetSignature = "";
    private static volatile long lastWidgetPostedAtMs = 0L;

    private BridgeNotification() {}

    public static void createChannel(Context context) {
        NotificationManager nm = context.getSystemService(NotificationManager.class);
        if (nm == null) return;
        NotificationChannel channel = new NotificationChannel(CHANNEL, AppLocalization.t("iTamas Call Bridge"), NotificationManager.IMPORTANCE_LOW);
        channel.setSound(null, null);
        channel.enableVibration(false);
        nm.createNotificationChannel(channel);
    }

    public static void createPinnedWidgetChannel(Context context) {
        NotificationManager nm = context.getSystemService(NotificationManager.class);
        if (nm == null) return;
        boolean fa = AppLocalization.isPersian();
        // IMPORTANCE_DEFAULT with sound/vibration disabled keeps the summary pinned
        // at the top of Android's notification shade using Android's own native theme!
        NotificationChannel pinned = new NotificationChannel(
                CHANNEL_PINNED_WIDGET,
                fa ? "خلاصه ثابت اتصال آی‌تماس" : "iTamas Pinned Status Summary",
                NotificationManager.IMPORTANCE_DEFAULT);
        pinned.setSound(null, null);
        pinned.enableVibration(false);
        pinned.enableLights(false);
        pinned.setShowBadge(false);
        pinned.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
        nm.createNotificationChannel(pinned);
    }

    private static void createCallChannel(Context context) {
        NotificationChannel channel = new NotificationChannel(
                CALL_CHANNEL, AppLocalization.t("iTamas Incoming Calls (Full Screen)"), NotificationManager.IMPORTANCE_MAX);
        // The iPhone is the primary ringer in remote_silent mode. Android still
        // needs a visible, actionable call surface when the phone is locked.
        channel.setSound(null, null);
        channel.enableVibration(false);
        context.getSystemService(NotificationManager.class).createNotificationChannel(channel);
    }

    /** Fast startup notification before FGS promotion; uses top-pinned channel if enabled. */
    public static Notification startup(Context context, String detail) {
        boolean pinnedOn = true;
        try { pinnedOn = AppConfig.pinnedWidgetEnabled(context); } catch (Throwable ignored) { }
        String ch;
        if (pinnedOn) {
            createPinnedWidgetChannel(context);
            ch = CHANNEL_PINNED_WIDGET;
        } else {
            createChannel(context);
            ch = CHANNEL;
        }
        Notification.Builder builder = new Notification.Builder(context, ch)
                .setSmallIcon(context.getResources().getIdentifier("itamas_notification", "drawable", context.getPackageName()))
                .setContentTitle(AppLocalization.isPersian() ? "آی‌تماس" : "iTamas")
                .setContentText(AppLocalization.t(detail))
                .setCategory(Notification.CATEGORY_SERVICE)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setShowWhen(false)
                .setOnlyAlertOnce(true)
                .setOngoing(true);
        if (pinnedOn) {
            builder.setSortKey("0000_itamas_top");
            if (Build.VERSION.SDK_INT >= 31) {
                builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
            }
        } else {
            builder.setGroup(GROUP);
        }
        return builder.build();
    }

    private static boolean isBluetoothEnabled(Context context) {
        try {
            BluetoothManager manager = context.getSystemService(BluetoothManager.class);
            BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
            return adapter != null
                    && (Build.VERSION.SDK_INT < 31
                        || context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED)
                    && adapter.isEnabled();
        } catch (Throwable ignored) {
            return false;
        }
    }

    private static String qualityWord(int level, boolean fa) {
        if (level >= 4) return fa ? "عالی" : "Excellent";
        if (level == 3) return fa ? "خوب" : "Good";
        if (level == 2) return fa ? "متوسط" : "Fair";
        return fa ? "ضعیف" : "Weak";
    }

    /**
     * Builds a clean, native Android-themed connection summary notification pinned at
     * the top of the notification shade (automatically adapts to system Light/Dark theme).
     */
    public static Notification status(Context context, String detail) {
        Context app = context.getApplicationContext();
        boolean fa = AppLocalization.isPersian();
        boolean widgetEnabled = AppConfig.pinnedWidgetEnabled(app);
        boolean compactOnly = AppConfig.pinnedWidgetCompact(app);

        PendingIntent openApp = PendingIntent.getActivity(
                app, 0,
                new Intent(app, MainActivity.class)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);

        boolean wlan = BridgeConnectionState.wlanConnected();
        boolean ble = com.itamas.voble.VoBLEGatewayService.isAuthenticated();
        RemoteRelayClient relay = RemoteRelayClient.get(app);
        boolean remoteOnline = relay.isEnabled() && relay.isPartnerOnline();
        boolean remoteServerUp = relay.isEnabled() && relay.isConnected() && !remoteOnline;
        boolean bridgeConnected = wlan || ble || remoteOnline;

        if (!widgetEnabled) {
            createChannel(app);
            String minimalText = bridgeConnected
                    ? (fa ? "متصل به آیفون · سرویس در پس‌زمینه فعال است" : "Connected to iPhone · Background service active")
                    : (fa ? "سرویس آی‌تماس در پس‌زمینه فعال است" : "iTamas background service active");
            return new Notification.Builder(app, CHANNEL)
                    .setSmallIcon(app.getResources().getIdentifier("itamas_notification", "drawable", app.getPackageName()))
                    .setContentTitle(fa ? "آی‌تماس" : "iTamas")
                    .setContentText(minimalText)
                    .setContentIntent(openApp)
                    .setGroup(GROUP)
                    .setShowWhen(false)
                    .setOngoing(true)
                    .setOnlyAlertOnce(true)
                    .build();
        }

        createPinnedWidgetChannel(app);
        boolean btOn = isBluetoothEnabled(app);
        boolean bluetoothOff = !btOn && !bridgeConnected && !remoteServerUp;

        boolean callsOk = bridgeConnected
                && app.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED;
        boolean smsOk = bridgeConnected
                && app.checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED;
        ItamasBridgeManager bridgeMgr = ItamasBridgeManager.get(app);
        boolean pcmOk = bridgeMgr.bridgeRunning();
        boolean adbOk = bridgeMgr.privilegeConnected();

        String simLabel = "";
        try {
            simLabel = DefaultCallAccount.selectedLabel(app);
        } catch (Throwable ignored) { }
        if (simLabel == null) simLabel = "";

        String titleText;
        String badgeText;
        String headerSub;
        int accentColor;
        int mainDotRes;
        int badgeBgRes;
        int badgeTextColorRes;

        if (ble && remoteOnline) {
            com.itamas.voble.VoBLEGatewayService.LiveLinkTelemetry btT = com.itamas.voble.VoBLEGatewayService.liveLinkTelemetry();
            int rPing = relay.lastPingMs();
            titleText = fa ? "متصل به آیفون" : "Connected to iPhone";
            badgeText = rPing > 0
                    ? ((fa ? "دوگانه · " : "Dual · ") + AppLocalization.localizedDigits(rPing + "ms"))
                    : (fa ? "بلوتوث + ریموت" : "BT + Remote");
            String btPart = btT.latencyMs() > 0 ? AppLocalization.localizedDigits(btT.latencyMs() + " ms") : qualityWord(btT.qualityLevel(), fa);
            headerSub = (fa ? "بلوتوث " : "BT ") + btPart + (simLabel.isEmpty() ? "" : (" · " + simLabel));
            accentColor = Color.rgb(16, 185, 129);
            mainDotRes = R.drawable.notif_dot_ok;
            badgeBgRes = R.drawable.notif_badge_ok;
            badgeTextColorRes = R.color.notif_ok_text;
        } else if (remoteOnline) {
            int rPing = relay.lastPingMs();
            int lvl = Math.max(1, relay.pingQualityLevel());
            titleText = fa ? "متصل به آیفون" : "Connected to iPhone";
            badgeText = rPing > 0
                    ? ((fa ? "ریموت · " : "Remote · ") + AppLocalization.localizedDigits(rPing + "ms"))
                    : (fa ? "سرور ریموت" : "Remote");
            headerSub = qualityWord(lvl, fa) + (simLabel.isEmpty() ? "" : (" · " + simLabel));
            accentColor = Color.rgb(37, 99, 235);
            mainDotRes = R.drawable.notif_dot_info;
            badgeBgRes = R.drawable.notif_badge_info;
            badgeTextColorRes = R.color.notif_info_text;
        } else if (ble) {
            com.itamas.voble.VoBLEGatewayService.LiveLinkTelemetry btT = com.itamas.voble.VoBLEGatewayService.liveLinkTelemetry();
            int lvl = Math.max(1, btT.qualityLevel());
            titleText = fa ? "متصل به آیفون" : "Connected to iPhone";
            badgeText = btT.latencyMs() > 0
                    ? ((fa ? "بلوتوث · " : "BT · ") + AppLocalization.localizedDigits(btT.latencyMs() + "ms"))
                    : (fa ? "بلوتوث (VoBLE)" : "VoBLE");
            headerSub = qualityWord(lvl, fa) + (simLabel.isEmpty() ? "" : (" · " + simLabel));
            accentColor = Color.rgb(16, 185, 129);
            mainDotRes = R.drawable.notif_dot_ok;
            badgeBgRes = R.drawable.notif_badge_ok;
            badgeTextColorRes = R.color.notif_ok_text;
        } else if (wlan) {
            titleText = fa ? "متصل به آیفون" : "Connected to iPhone";
            badgeText = fa ? "Wi-Fi محلی" : "Local Wi-Fi";
            headerSub = (fa ? "شبکه محلی" : "LAN") + (simLabel.isEmpty() ? "" : (" · " + simLabel));
            accentColor = Color.rgb(6, 182, 212);
            mainDotRes = R.drawable.notif_dot_info;
            badgeBgRes = R.drawable.notif_badge_info;
            badgeTextColorRes = R.color.notif_info_text;
        } else if (remoteServerUp) {
            int rPing = relay.lastPingMs();
            titleText = fa ? "سرور ریموت آماده" : "Remote Server Ready";
            badgeText = rPing > 0 ? AppLocalization.localizedDigits(rPing + "ms") : (fa ? "در انتظار" : "Waiting");
            headerSub = (fa ? "در انتظار آنلاین شدن آیفون" : "Waiting for iPhone")
                    + (simLabel.isEmpty() ? "" : (" · " + simLabel));
            accentColor = Color.rgb(217, 119, 6);
            mainDotRes = R.drawable.notif_dot_warn;
            badgeBgRes = R.drawable.notif_badge_warn;
            badgeTextColorRes = R.color.notif_warn_text;
        } else if (bluetoothOff) {
            titleText = fa ? "بلوتوث خاموش است" : "Bluetooth is Off";
            badgeText = fa ? "قطع" : "Off";
            headerSub = fa ? "بلوتوث را برای اتصال روشن کنید" : "Turn on Bluetooth to connect";
            accentColor = Color.rgb(225, 29, 72);
            mainDotRes = R.drawable.notif_dot_off;
            badgeBgRes = R.drawable.notif_badge_off;
            badgeTextColorRes = R.color.notif_off_text;
        } else {
            titleText = fa ? "متصل به آیفون نیست" : "Not Connected";
            badgeText = fa ? "قطع" : "Offline";
            headerSub = (fa ? "آماده اتصال به آیفون" : "Ready to pair")
                    + (simLabel.isEmpty() ? "" : (" · " + simLabel));
            accentColor = Color.rgb(100, 116, 139);
            mainDotRes = R.drawable.notif_dot_off;
            badgeBgRes = R.drawable.notif_badge_off;
            badgeTextColorRes = R.color.notif_off_text;
        }

        String runTxt = fa ? "در حال اجرا" : "Running";
        String offTxt = fa ? "قطع" : "Off";
        int okColor = app.getColor(R.color.notif_ok_text);
        int offColor = app.getColor(R.color.notif_off_text);
        int badgeTxtColor = app.getColor(badgeTextColorRes);

        String compactSub = (fa ? "پل صوتی: " : "Audio: ") + (pcmOk ? runTxt : offTxt)
                + (simLabel.isEmpty() ? "" : (" · " + simLabel));

        // 1. Clean Native-Adaptive Compact View
        RemoteViews compact = new RemoteViews(app.getPackageName(), R.layout.notification_summary_compact);
        compact.setImageViewResource(R.id.ns_compact_dot, mainDotRes);
        compact.setTextViewText(R.id.ns_compact_title, titleText);
        compact.setTextViewText(R.id.ns_compact_sub, compactSub);
        compact.setTextViewText(R.id.ns_compact_badge, badgeText);
        compact.setInt(R.id.ns_compact_badge, "setBackgroundResource", badgeBgRes);
        compact.setTextColor(R.id.ns_compact_badge, badgeTxtColor);
        compact.setOnClickPendingIntent(R.id.ns_compact_root, openApp);

        // 2. Clean Native-Adaptive Categorized Expanded View (2x2 Service Grid)
        RemoteViews expanded = new RemoteViews(app.getPackageName(), R.layout.notification_summary_expanded);
        expanded.setImageViewResource(R.id.ns_exp_dot, mainDotRes);
        expanded.setTextViewText(R.id.ns_exp_title, titleText);
        expanded.setTextViewText(R.id.ns_exp_sub, headerSub);
        expanded.setTextViewText(R.id.ns_exp_badge, badgeText);
        expanded.setInt(R.id.ns_exp_badge, "setBackgroundResource", badgeBgRes);
        expanded.setTextColor(R.id.ns_exp_badge, badgeTxtColor);

        bindNativeServiceTile(expanded, R.id.ns_dot_calls, R.id.ns_lbl_calls, R.id.ns_val_calls,
                fa ? "تماس" : "Calls", callsOk, runTxt, offTxt, okColor, offColor);
        bindNativeServiceTile(expanded, R.id.ns_dot_sms, R.id.ns_lbl_sms, R.id.ns_val_sms,
                fa ? "پیامک" : "SMS", smsOk, runTxt, offTxt, okColor, offColor);
        bindNativeServiceTile(expanded, R.id.ns_dot_audio, R.id.ns_lbl_audio, R.id.ns_val_audio,
                fa ? "پل صوتی" : "Audio", pcmOk, runTxt, offTxt, okColor, offColor);
        bindNativeServiceTile(expanded, R.id.ns_dot_adb, R.id.ns_lbl_adb, R.id.ns_val_adb,
                fa ? "دسترسی" : "ADB", adbOk, runTxt, offTxt, okColor, offColor);
        expanded.setOnClickPendingIntent(R.id.ns_exp_root, openApp);

        Notification.Builder builder = new Notification.Builder(app, CHANNEL_PINNED_WIDGET)
                .setSmallIcon(app.getResources().getIdentifier("itamas_notification", "drawable", app.getPackageName()))
                .setColor(accentColor)
                .setContentTitle(titleText)
                .setContentText(compactSub)
                .setContentIntent(openApp)
                .setCustomContentView(compact)
                .setCustomBigContentView(compactOnly ? compact : expanded)
                .setStyle(new Notification.DecoratedCustomViewStyle())
                .setCategory(Notification.CATEGORY_SERVICE)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setSortKey("0000_itamas_top")
                .setShowWhen(false)
                .setOngoing(true)
                .setOnlyAlertOnce(true);

        if (!compactOnly) {
            builder.addAction(
                    android.R.drawable.ic_menu_manage,
                    fa ? "تغییر سیم‌کارت" : "Switch SIM",
                    CallNotificationActionReceiver.switchSimIntent(app));
            builder.addAction(
                    android.R.drawable.ic_popup_sync,
                    fa ? "بروزرسانی" : "Refresh",
                    CallNotificationActionReceiver.refreshWidgetIntent(app));
        }

        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        }
        return builder.build();
    }

    private static void bindNativeServiceTile(
            RemoteViews views, int dotId, int lblId, int valId,
            String label, boolean active, String runTxt, String offTxt,
            int okColor, int offColor) {
        views.setImageViewResource(dotId, active ? R.drawable.notif_dot_ok : R.drawable.notif_dot_off);
        views.setTextViewText(lblId, label.endsWith(":") ? label : (label + ":"));
        views.setTextViewText(valId, active ? runTxt : offTxt);
        views.setTextColor(valId, active ? okColor : offColor);
    }

    private static String computeWidgetSignature(Context context) {
        Context app = context.getApplicationContext();
        boolean fa = AppLocalization.isPersian();
        boolean wlan = BridgeConnectionState.wlanConnected();
        boolean ble = com.itamas.voble.VoBLEGatewayService.isAuthenticated();
        RemoteRelayClient relay = RemoteRelayClient.get(app);
        boolean remoteOnline = relay.isEnabled() && relay.isPartnerOnline();
        boolean remoteUp = relay.isEnabled() && relay.isConnected();
        int rPing = relay.lastPingMs();
        int btLat = ble ? com.itamas.voble.VoBLEGatewayService.liveLinkTelemetry().latencyMs() : -1;
        boolean btOn = isBluetoothEnabled(app);
        ItamasBridgeManager bm = ItamasBridgeManager.get(app);
        boolean pcm = bm.bridgeRunning();
        boolean adb = bm.privilegeConnected();
        String sim = "";
        try { sim = DefaultCallAccount.selectedLabel(app); } catch (Throwable ignored) { }
        boolean wOn = AppConfig.pinnedWidgetEnabled(app);
        boolean wCompact = AppConfig.pinnedWidgetCompact(app);
        return wOn + "|" + wCompact + "|" + fa + "|" + wlan + "|" + ble + "|" + remoteOnline + "|" + remoteUp
                + "|" + rPing + "|" + btLat + "|" + btOn + "|" + pcm + "|" + adb + "|" + sim;
    }

    public static void refreshPinnedWidget(Context context) {
        if (context == null) return;
        try {
            long now = SystemClock.elapsedRealtime();
            String sig = computeWidgetSignature(context);
            if (sig.equals(lastWidgetSignature) && now - lastWidgetPostedAtMs < 25_000L) return;
            if (now - lastWidgetPostedAtMs < 1_000L) return;
            lastWidgetSignature = sig;
            lastWidgetPostedAtMs = now;
            NotificationManager nm = context.getSystemService(NotificationManager.class);
            if (nm != null) nm.notify(WATCHDOG_ID, status(context, ""));
        } catch (Throwable ignored) { }
    }

    public static void refreshPinnedWidgetForced(Context context) {
        if (context == null) return;
        try {
            lastWidgetSignature = computeWidgetSignature(context);
            lastWidgetPostedAtMs = SystemClock.elapsedRealtime();
            NotificationManager nm = context.getSystemService(NotificationManager.class);
            if (nm != null) nm.notify(WATCHDOG_ID, status(context, ""));
        } catch (Throwable ignored) { }
    }

    public static void notifyStatus(Context context, String detail) {
        refreshPinnedWidgetForced(context);
    }

    public static Notification terminalRecovery(Context context, Intent terminal) {
        createChannel(context);
        PendingIntent open = PendingIntent.getActivity(context, RECOVERY_ID, terminal,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        return new Notification.Builder(context, CHANNEL)
                .setSmallIcon(context.getResources().getIdentifier("itamas_notification", "drawable", context.getPackageName()))
                .setContentTitle(AppLocalization.t("iTamas needs to restore Linux VM"))
                .setContentText(AppLocalization.t("Tap Open Terminal to restore connection"))
                .setContentIntent(open)
                .addAction(android.R.drawable.ic_menu_view, AppLocalization.t("Open Terminal"), open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build();
    }

    public static Notification vowlan(Context context, String detail) {
        createChannel(context);
        PendingIntent open = PendingIntent.getActivity(context, 2, new Intent(context, MainActivity.class),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        return new Notification.Builder(context, CHANNEL)
                .setSmallIcon(context.getResources().getIdentifier("itamas_notification", "drawable", context.getPackageName()))
                .setContentTitle(AppLocalization.t("iTamas VoWLAN"))
                .setContentText(AppLocalization.t(detail))
                .setContentIntent(open)
                .setGroup(GROUP)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build();
    }

    public static void showCall(Context context, String callId, String direction,
                                String mode, String state, String number) {
        if (callId == null || callId.isEmpty() || "ended".equals(state) || "unknown".equals(state)) return;
        boolean incoming = "incoming".equals(direction) && "incoming".equals(state);
        if (incoming) createCallChannel(context);
        else createChannel(context);
        Intent screenIntent = new Intent(context, CallScreenActivity.class)
                .setData(Uri.parse("airsim-call://screen/" + Uri.encode(callId)))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP
                        | Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra(CallScreenActivity.EXTRA_CALL_ID, callId);
        PendingIntent screen = PendingIntent.getActivity(context, 1, screenIntent,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        String displayNumber = number == null ? "" : number.trim();
        String text = incoming
                ? (displayNumber.isEmpty()
                    ? AppLocalization.t("Unknown Number · Directly answerable or reject")
                    : AppLocalization.t("Can be accessed or rejected directly on Android"))
                : AppLocalization.t("Call in progress · Tap to view");
        Notification.Builder builder = new Notification.Builder(context, incoming ? CALL_CHANNEL : CHANNEL)
                .setSmallIcon(context.getResources().getIdentifier("itamas_notification", "drawable", context.getPackageName()))
                .setContentTitle(AppLocalization.t(incoming
                        ? (displayNumber.isEmpty() ? AppLocalization.t("iTamas Incoming Call") : displayNumber)
                        : AppLocalization.t("iTamas Call")))
                .setContentText(AppLocalization.t(text))
                .setContentIntent(screen)
                .setCategory(Notification.CATEGORY_CALL)
                .setSubText(AppLocalization.t(incoming
                        ? AppLocalization.t("iTamas · ") + (AppConfig.MODE_REMOTE_SILENT.equals(mode) ? AppLocalization.t("Remote Silent Mode") : AppLocalization.t("Show on This Phone")) + AppLocalization.t(" · Call")
                        : AppLocalization.t("iTamas · Call")))
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setOngoing(true)
                .setOnlyAlertOnce(true);
        if (incoming) {
            builder.setPriority(Notification.PRIORITY_HIGH);
            if (AppConfig.shouldShowIncomingCallScreen(context)) {
                builder.setFullScreenIntent(screen, true);
            }
            builder.addAction(android.R.drawable.sym_action_call, AppLocalization.t("Accept"),
                            CallNotificationActionReceiver.pendingIntent(context, callId, "answer"))
                    .addAction(android.R.drawable.ic_menu_close_clear_cancel, AppLocalization.t("Decline"),
                            CallNotificationActionReceiver.pendingIntent(context, callId, "reject"));
        } else {
            RemoteViews activeCall = new RemoteViews(context.getPackageName(), R.layout.notification_active_call);
            activeCall.setTextViewText(R.id.active_call_title, AppLocalization.t("iTamas Call"));
            activeCall.setTextViewText(R.id.active_call_text, AppLocalization.t(text));
            activeCall.setTextViewText(R.id.active_call_end, AppLocalization.t("End"));
            activeCall.setOnClickPendingIntent(R.id.active_call_end,
                    CallNotificationActionReceiver.pendingIntent(context, callId, "end"));
            activeCall.setOnClickPendingIntent(R.id.active_call_root, screen);
            builder.setCustomContentView(activeCall)
                    .setCustomBigContentView(activeCall)
                    .setStyle(new Notification.DecoratedCustomViewStyle());
            builder.addAction(R.drawable.ic_call_end_red, AppLocalization.t("End"),
                    CallNotificationActionReceiver.pendingIntent(context, callId, "end"));
        }
        context.getSystemService(NotificationManager.class).notify(callId, CALL_ID, builder.build());
    }

    public static void clearCall(Context context, String callId) {
        context.getSystemService(NotificationManager.class).cancel(callId, CALL_ID);
    }
}
