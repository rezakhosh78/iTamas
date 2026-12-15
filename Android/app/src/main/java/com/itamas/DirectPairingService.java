package com.itamas;

import android.app.*;
import android.content.Intent;
import android.os.*;

/** Persistent foreground pairing session: reply to the notification while Settings is open. */
public final class DirectPairingService extends Service {
    static final String BEGIN = "com.itamas.adb.BEGIN", REPLY = "com.itamas.adb.REPLY", CANCEL = "com.itamas.adb.CANCEL";
    static final String CODE = "pairing_code", CODE_EXTRA = "pairing_code_extra";
    private static final String CHANNEL = "direct_adb_pairing";
    private static final int ID = 7412;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private boolean busy, connecting, completed;
    private long lastRetryAt;
    private Thread discovery;
    private long deadline;
    private String currentSession;
    private static String t(String s) { return AppLocalization.t(s); }
    @Override public IBinder onBind(Intent intent) { return null; }
    @Override public void onCreate() {
        super.onCreate();
        getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel(
                CHANNEL, t("Wireless debugging pairing"), NotificationManager.IMPORTANCE_HIGH));
    }
    @Override public int onStartCommand(Intent intent, int flags, int id) {
        if (intent == null) { stopSelf(); return START_NOT_STICKY; }
        String action = intent.getAction();
        if (CANCEL.equals(action)) {
            getSharedPreferences("direct_adb", MODE_PRIVATE).edit()
                    .putBoolean("pairing_in_progress", false).apply();
            ItamasBridgeManager.get(this).cancelDirectPairing();
            stopSelf(); return START_NOT_STICKY;
        }
        if (BEGIN.equals(action)) {
            getSharedPreferences("direct_adb", MODE_PRIVATE).edit()
                    .putBoolean("pairing_in_progress", true).apply();
            ItamasBridgeManager.get(this).cancelDirectPairing();
            currentSession = java.util.UUID.randomUUID().toString(); busy = false; connecting = false; completed = false;
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(ID, notification("Searching for pairing service", true, true),
                        android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
            } else {
                startForeground(ID, notification("Searching for pairing service", true, true));
            }
            handler.removeCallbacksAndMessages(null);
            if (discovery != null) discovery.interrupt();
            String session = currentSession;
            discovery = new Thread(() -> {
                while (!Thread.currentThread().isInterrupted()) {
                    try {
                        LocalAdbDiscovery.find(this, true, 30000);
                        handler.post(() -> {
                            if (session.equals(currentSession) && !busy && !connecting)
                                getSystemService(NotificationManager.class).notify(ID,
                                    notification("Pairing service found", true, true));
                        });
                        return;
                    } catch (InterruptedException cancelled) { return; }
                    catch (Exception unavailable) {
                        try { Thread.sleep(1500); } catch (InterruptedException cancelled) { return; }
                    }
                }
            }, "Pairing discovery");
            discovery.start();
        } else if (REPLY.equals(action) && currentSession != null && !busy
                && (intent.getStringExtra("session") == null || currentSession.equals(intent.getStringExtra("session")))) {
            Bundle reply = RemoteInput.getResultsFromIntent(intent);
            CharSequence remoteCode = reply == null ? null : reply.getCharSequence(CODE);
            String extraCode = intent.getStringExtra(CODE_EXTRA);
            String code = remoteCode != null ? remoteCode.toString() : extraCode;
            if (PairingCode.normalize(code) == null) {
                update("Enter the six-digit pairing code", true, true); return START_NOT_STICKY;
            }
            if (discovery != null) { discovery.interrupt(); discovery = null; }
            busy = true; deadline = SystemClock.elapsedRealtime() + 180000;
            update("Finding this phone and pairing…", false, true);
            ItamasBridgeManager.get(this).pairDirectCode(code, message -> {
                busy = false;
                if (message.equals("Paired. Connecting automatically…")) {
                    connecting = true; lastRetryAt = SystemClock.elapsedRealtime(); update(message, false, true); handler.post(checkConnection);
                } else update(message, true, true);
            });
        }
        return START_NOT_STICKY;
    }
    private final Runnable checkConnection = new Runnable() { public void run() {
        if (!connecting) return;
        ItamasBridgeManager bridge = ItamasBridgeManager.get(DirectPairingService.this);
        if (bridge.privilegeConnected() && bridge.bridgeRunning()) {
            finish("Direct audio service connected");
            try {
                Intent ret = new Intent(DirectPairingService.this, MainActivity.class);
                ret.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT);
                startActivity(ret);
            } catch (Exception ignored) { }
            return;
        }
        long now = SystemClock.elapsedRealtime();
        if (now >= deadline) {
            finish("Paired, but the audio service did not start (" + bridge.status() + ")");
            return;
        }
        if (now - lastRetryAt >= 6_000L && !bridge.isDirectConnecting()) {
            lastRetryAt = now;
            String st = bridge.status();
            if (st != null && (st.contains("failed") || st.contains("unavailable"))) {
                update("Paired. Connecting automatically… (" + st + ")", false, true);
            }
            if (bridge.privilegeConnected() && !bridge.bridgeRunning()) {
                ItamasBridgeManager.ensureAudioBridgeReady(DirectPairingService.this);
            } else {
                bridge.reconnectDirect();
            }
        }
        handler.postDelayed(this, 1000);
    }};
    private void finish(String message) {
        completed = true; connecting = false;
        getSharedPreferences("direct_adb", MODE_PRIVATE).edit()
                .putBoolean("pairing_in_progress", false).apply();
        update(message, false, false); stopForeground(STOP_FOREGROUND_DETACH); stopSelf();
    }
    private void update(String message, boolean input, boolean ongoing) {
        getSystemService(NotificationManager.class).notify(ID, notification(message, input, ongoing));
    }
    private Notification notification(String message, boolean input, boolean ongoing) {
        Notification.Builder builder = new Notification.Builder(this, CHANNEL)
                .setSmallIcon(getResources().getIdentifier("itamas_notification", "drawable", getPackageName()))
                .setContentTitle("iTamas · " + t("Wireless debugging pairing"))
                .setContentText(t(message)).setStyle(new Notification.BigTextStyle().bigText(t(message)))
                .setOngoing(ongoing).setOnlyAlertOnce(!message.equals("Pairing service found")).setVisibility(Notification.VISIBILITY_PRIVATE)
                .setCategory(Notification.CATEGORY_SERVICE);
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        }
        int smallIconRes = getResources().getIdentifier("itamas_notification", "drawable", getPackageName());
        if (!ongoing) {
            Intent open = new Intent(this, MainActivity.class);
            builder.setContentIntent(PendingIntent.getActivity(this, ID, open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        } else if (input) {
            Intent dialogIntent = new Intent(this, DirectPairingCodeActivity.class)
                    .putExtra("session", currentSession)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
            builder.setContentIntent(PendingIntent.getActivity(this, ID + 2, dialogIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        }
        if (input) {
            Intent reply = new Intent(this, DirectPairingReplyReceiver.class)
                    .setAction(REPLY)
                    .putExtra("session", currentSession);
            PendingIntent pending = PendingIntent.getBroadcast(this, ID, reply,
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_MUTABLE);
            RemoteInput remoteInput = new RemoteInput.Builder(CODE)
                    .setLabel(t("Six-digit pairing code"))
                    .setAllowFreeFormInput(true)
                    .build();
            android.graphics.drawable.Icon actionIcon = smallIconRes != 0
                    ? android.graphics.drawable.Icon.createWithResource(this, smallIconRes) : null;
            Notification.Action.Builder actionBuilder = new Notification.Action.Builder(
                    actionIcon, t("Enter pairing code"), pending)
                    .addRemoteInput(remoteInput)
                    .setAllowGeneratedReplies(false);
            if (Build.VERSION.SDK_INT >= 28) {
                actionBuilder.setSemanticAction(Notification.Action.SEMANTIC_ACTION_REPLY);
            }
            if (Build.VERSION.SDK_INT >= 29) {
                actionBuilder.setContextual(false);
            }
            if (Build.VERSION.SDK_INT >= 31) {
                actionBuilder.setAuthenticationRequired(false);
            }
            builder.addAction(actionBuilder.build());
        }
        if (ongoing) builder.addAction(new Notification.Action.Builder(null, t("Cancel"), PendingIntent.getService(this,
                ID + 1, new Intent(this, DirectPairingService.class).setAction(CANCEL),
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE)).build());
        return builder.build();
    }
    @Override public void onDestroy() {
        if (!completed) {
            getSharedPreferences("direct_adb", MODE_PRIVATE).edit()
                    .putBoolean("pairing_in_progress", false).apply();
        }
        currentSession = null;
        if (discovery != null) discovery.interrupt();
        handler.removeCallbacksAndMessages(null);
        ItamasBridgeManager.get(this).cancelDirectPairing();
        if (!completed) getSystemService(NotificationManager.class).cancel(ID);
        super.onDestroy();
    }
}
