package com.itamas;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.widget.RemoteViews;

public final class BridgeNotification {
    public static final String CHANNEL = "airsim_bridge_status";
    public static final String GROUP = "airsim_services";
    private static final String CALL_CHANNEL = "airsim_incoming_calls_v2";
    public static final int WATCHDOG_ID = 5071;
    public static final int RECOVERY_ID = 5074;
    private static final int CALL_ID = 5072;
    public static final int VOWLAN_ID = 5073;
    private BridgeNotification() {}

    public static void createChannel(Context context) {
        NotificationChannel channel = new NotificationChannel(CHANNEL, AppLocalization.t("iTamas Call Bridge"), NotificationManager.IMPORTANCE_LOW);
        channel.setSound(null, null);
        channel.enableVibration(false);
        context.getSystemService(NotificationManager.class).createNotificationChannel(channel);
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

    /** No preferences, SIM lookup, or action construction before FGS promotion. */
    public static Notification startup(Context context, String detail) {
        createChannel(context);
        return new Notification.Builder(context, CHANNEL)
                .setSmallIcon(context.getResources().getIdentifier("itamas_notification", "drawable", context.getPackageName()))
                .setContentTitle(AppLocalization.t("iTamas Call Bridge"))
                .setContentText(detail)
                .setGroup(GROUP)
                .setOnlyAlertOnce(true)
                .setOngoing(true).build();
    }

    public static Notification status(Context context, String detail) {
        createChannel(context);
        PendingIntent open = PendingIntent.getActivity(context, 0, new Intent(context, MainActivity.class),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        return new Notification.Builder(context, CHANNEL)
                .setSmallIcon(context.getResources().getIdentifier("itamas_notification", "drawable", context.getPackageName()))
                .setContentTitle(AppLocalization.t(AppLocalization.t("iTamas Call Bridge")))
                .setContentText(AppLocalization.t(detail))
                .setSubText(AppLocalization.t("Default SIM:" + DefaultCallAccount.selectedLabel(context)))
                .setContentIntent(open)
                .setGroup(GROUP)
                .addAction(android.R.drawable.ic_menu_manage, AppLocalization.t("Switch Default SIM"),
                        CallNotificationActionReceiver.switchSimIntent(context))
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build();
    }

    public static void notifyStatus(Context context, String detail) {
        createChannel(context);
        context.getSystemService(NotificationManager.class)
                .notify(WATCHDOG_ID, status(context, detail));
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
            builder.setPriority(Notification.PRIORITY_HIGH)
                    .setFullScreenIntent(screen, true)
                    .addAction(android.R.drawable.sym_action_call, AppLocalization.t("Accept"),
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
