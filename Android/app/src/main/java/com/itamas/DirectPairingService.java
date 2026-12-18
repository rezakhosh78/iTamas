package com.itamas;

import android.app.*;
import android.content.Intent;
import android.os.*;

/** Persistent foreground pairing session: reply with 6-digit pairing code or 5-digit connect port while Settings is open. */
public final class DirectPairingService extends Service {
    static final String BEGIN = "com.itamas.adb.BEGIN", REPLY = "com.itamas.adb.REPLY",
            CONNECT_PORT = "com.itamas.adb.CONNECT_PORT", CANCEL = "com.itamas.adb.CANCEL",
            REPOST = "com.itamas.adb.REPOST";
    static final String CODE = "pairing_code", CODE_EXTRA = "pairing_code_extra";
    static final String PORT = "connect_port", PORT_EXTRA = "connect_port_extra";
    private static final String CHANNEL = "direct_adb_pairing";
    private static final int ID = 7412;
    private enum InputMode { NONE, PAIR_CODE, CONNECT_PORT }

    private final Handler handler = new Handler(Looper.getMainLooper());
    private boolean busy, connecting, completed;
    private long lastRetryAt;
    private Thread discovery;
    private long deadline;
    private String currentSession;
    private String lastMessage = "Searching for pairing service";
    private InputMode lastMode = InputMode.PAIR_CODE;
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
        if (REPOST.equals(action)) {
            // The notification was swiped away while this session is still waiting for input.
            if (currentSession != null && !completed) {
                getSystemService(NotificationManager.class).notify(ID, notification(lastMessage, lastMode, true));
            } else {
                stopSelf();
            }
            return START_NOT_STICKY;
        }
        if (BEGIN.equals(action)) {
            getSharedPreferences("direct_adb", MODE_PRIVATE).edit()
                    .putBoolean("pairing_in_progress", true).apply();
            ItamasBridgeManager.get(this).cancelDirectPairing();
            currentSession = java.util.UUID.randomUUID().toString(); busy = false; connecting = false; completed = false;
            Notification initial = notification("Searching for pairing service", InputMode.PAIR_CODE, true);
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(ID, initial, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
            } else {
                startForeground(ID, initial);
            }
            handler.removeCallbacksAndMessages(null);
            startDiscovery(currentSession);
        } else if (CONNECT_PORT.equals(action)) {
            Bundle reply = RemoteInput.getResultsFromIntent(intent);
            CharSequence remotePort = reply == null ? null : reply.getCharSequence(PORT);
            String extraPort = intent.getStringExtra(PORT_EXTRA);
            String rawPort = remotePort != null ? remotePort.toString() : extraPort;
            int port = PairingCode.normalizePort(rawPort);
            if (currentSession == null) {
                currentSession = java.util.UUID.randomUUID().toString();
                Notification fg = notification("Connecting to port…", InputMode.CONNECT_PORT, true);
                if (Build.VERSION.SDK_INT >= 34) {
                    startForeground(ID, fg, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
                } else {
                    startForeground(ID, fg);
                }
            }
            if (port < 0) {
                update(AppLocalization.isPersian()
                        ? "پورت ۵ رقمی معتبر وارد کنید (مثلاً 39421)"
                        : "Enter a valid 5-digit Wireless debugging port", InputMode.CONNECT_PORT, true);
                return START_NOT_STICKY;
            }
            if (discovery != null) { discovery.interrupt(); discovery = null; }
            busy = true;
            connecting = true;
            completed = false;
            deadline = SystemClock.elapsedRealtime() + 120000;
            lastRetryAt = SystemClock.elapsedRealtime();
            update(AppLocalization.isPersian()
                    ? "در حال اتصال مستقیم به پورت " + port + "…"
                    : "Connecting directly to port " + port + "…", InputMode.CONNECT_PORT, true);
            handler.removeCallbacks(checkConnection);
            ItamasBridgeManager.get(this).connectDirectPort(port, message -> {
                busy = false;
                if ("Connected".equals(message)) {
                    handler.post(checkConnection);
                } else {
                    update(message, InputMode.CONNECT_PORT, true);
                    handler.postDelayed(checkConnection, 1500);
                }
            });
        } else if (REPLY.equals(action) && currentSession != null && !busy
                && (intent.getStringExtra("session") == null || currentSession.equals(intent.getStringExtra("session")))) {
            Bundle reply = RemoteInput.getResultsFromIntent(intent);
            CharSequence remoteCode = reply == null ? null : reply.getCharSequence(CODE);
            String extraCode = intent.getStringExtra(CODE_EXTRA);
            String code = remoteCode != null ? remoteCode.toString() : extraCode;
            if (PairingCode.normalize(code) == null) {
                update("Enter the six-digit pairing code", InputMode.PAIR_CODE, true); return START_NOT_STICKY;
            }
            if (discovery != null) { discovery.interrupt(); discovery = null; }
            busy = true; deadline = SystemClock.elapsedRealtime() + 180000;
            update("Finding this phone and pairing…", InputMode.NONE, true);
            ItamasBridgeManager.get(this).pairDirectCode(code, message -> {
                busy = false;
                if (message.equals("Paired. Connecting automatically…")) {
                    connecting = true;
                    lastRetryAt = SystemClock.elapsedRealtime();
                    // Offer direct 5-digit port entry right on the notification as a zero-wait fallback!
                    update(message, InputMode.CONNECT_PORT, true);
                    handler.post(checkConnection);
                } else {
                    update(message, InputMode.PAIR_CODE, true);
                    if (currentSession != null) startDiscovery(currentSession);
                }
            });
        }
        return START_NOT_STICKY;
    }
    /**
     * Keeps watching for the Wireless debugging "Pair device with pairing code" service for the
     * whole session. Every time the service appears (or reappears on a new port) the input
     * notification is re-posted with an alert so the code can be typed without reopening iTamas.
     */
    private void startDiscovery(String session) {
        if (discovery != null) discovery.interrupt();
        discovery = new Thread(() -> {
            LocalAdbDiscovery.Endpoint announced = null;
            int misses = 0;
            while (!Thread.currentThread().isInterrupted()) {
                try {
                    LocalAdbDiscovery.Endpoint found = LocalAdbDiscovery.find(this, true,
                            announced == null ? 30000 : 3000);
                    misses = 0;
                    if (announced == null || announced.port() != found.port()) {
                        announced = found;
                        handler.post(() -> {
                            if (session.equals(currentSession) && !busy && !connecting)
                                update("Pairing service found", InputMode.PAIR_CODE, true);
                        });
                    }
                    Thread.sleep(1000);
                } catch (InterruptedException cancelled) { return; }
                catch (Exception unavailable) {
                    // Require several misses before treating the service as gone, so a slow
                    // mDNS resolve does not make the notification alert repeatedly.
                    if (announced != null && ++misses >= 3) {
                        announced = null; misses = 0;
                        handler.post(() -> {
                            if (session.equals(currentSession) && !busy && !connecting)
                                update("Searching for pairing service", InputMode.PAIR_CODE, true);
                        });
                    }
                    try { Thread.sleep(1000); } catch (InterruptedException cancelled) { return; }
                }
            }
        }, "Pairing discovery");
        discovery.start();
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
                update(AppLocalization.isPersian()
                        ? "جفت‌سازی انجام شد. در حال جستجوی خودکار پورت… (برای اتصال سریع‌تر پورت ۵ رقمی را وارد کنید)"
                        : "Paired. Auto-scanning local port… (or tap Enter 5-digit port)", InputMode.CONNECT_PORT, true);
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
        update(message, InputMode.NONE, false); stopForeground(STOP_FOREGROUND_DETACH); stopSelf();
    }
    private void update(String message, InputMode inputMode, boolean ongoing) {
        getSystemService(NotificationManager.class).notify(ID, notification(message, inputMode, ongoing));
    }
    private Notification notification(String message, InputMode inputMode, boolean ongoing) {
        boolean fa = AppLocalization.isPersian();
        if (ongoing) { lastMessage = message; lastMode = inputMode; }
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
        android.graphics.drawable.Icon actionIcon = smallIconRes != 0
                ? android.graphics.drawable.Icon.createWithResource(this, smallIconRes) : null;

        if (!ongoing) {
            Intent open = new Intent(this, MainActivity.class);
            builder.setContentIntent(PendingIntent.getActivity(this, ID, open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        } else if (inputMode == InputMode.PAIR_CODE || inputMode == InputMode.CONNECT_PORT) {
            Intent dialogIntent = new Intent(this, DirectPairingCodeActivity.class)
                    .putExtra("session", currentSession)
                    .putExtra(DirectPairingCodeActivity.EXTRA_MODE,
                            inputMode == InputMode.CONNECT_PORT ? DirectPairingCodeActivity.MODE_PORT : DirectPairingCodeActivity.MODE_PAIR)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
            builder.setContentIntent(PendingIntent.getActivity(this, ID + 2, dialogIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        }

        if (inputMode == InputMode.PAIR_CODE) {
            Intent reply = new Intent(this, DirectPairingReplyReceiver.class)
                    .setAction(REPLY)
                    .putExtra("session", currentSession);
            PendingIntent pending = PendingIntent.getBroadcast(this, ID, reply,
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_MUTABLE);
            RemoteInput remoteInput = new RemoteInput.Builder(CODE)
                    .setLabel(t("Six-digit pairing code"))
                    .setAllowFreeFormInput(true)
                    .build();
            Notification.Action.Builder actionBuilder = new Notification.Action.Builder(
                    actionIcon, t("Enter pairing code"), pending)
                    .addRemoteInput(remoteInput)
                    .setAllowGeneratedReplies(false);
            if (Build.VERSION.SDK_INT >= 28) actionBuilder.setSemanticAction(Notification.Action.SEMANTIC_ACTION_REPLY);
            if (Build.VERSION.SDK_INT >= 29) actionBuilder.setContextual(false);
            if (Build.VERSION.SDK_INT >= 31) actionBuilder.setAuthenticationRequired(false);
            builder.addAction(actionBuilder.build());
        } else if (inputMode == InputMode.CONNECT_PORT) {
            Intent portReply = new Intent(this, DirectPairingReplyReceiver.class)
                    .setAction(CONNECT_PORT)
                    .putExtra("session", currentSession);
            PendingIntent pending = PendingIntent.getBroadcast(this, ID + 3, portReply,
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_MUTABLE);
            RemoteInput remoteInput = new RemoteInput.Builder(PORT)
                    .setLabel(fa ? "پورت ۵ رقمی (مثلاً 39421)" : "5-digit port (e.g. 39421)")
                    .setAllowFreeFormInput(true)
                    .build();
            Notification.Action.Builder actionBuilder = new Notification.Action.Builder(
                    actionIcon, fa ? "ورود پورت ۵ رقمی" : "Enter 5-digit port", pending)
                    .addRemoteInput(remoteInput)
                    .setAllowGeneratedReplies(false);
            if (Build.VERSION.SDK_INT >= 28) actionBuilder.setSemanticAction(Notification.Action.SEMANTIC_ACTION_REPLY);
            if (Build.VERSION.SDK_INT >= 29) actionBuilder.setContextual(false);
            if (Build.VERSION.SDK_INT >= 31) actionBuilder.setAuthenticationRequired(false);
            builder.addAction(actionBuilder.build());
        }

        if (ongoing) builder.setDeleteIntent(PendingIntent.getService(this, ID + 4,
                new Intent(this, DirectPairingService.class).setAction(REPOST),
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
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
