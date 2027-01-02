package com.itamas;

import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.database.ContentObserver;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.provider.Telephony;

import java.io.FileDescriptor;
import java.io.PrintWriter;
import java.util.Arrays;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Local foreground service coordinating audio bridge, SIM monitoring, and local SMS sync. */
public final class StandaloneAgentService extends Service {
    private static final ServiceStartGate START_GATE = new ServiceStartGate();
    private static volatile StandaloneAgentService instance;

    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final ExecutorService smsInboxWorker = Executors.newSingleThreadExecutor();
    private final Handler smsInboxHandler = new Handler(Looper.getMainLooper());
    private final Runnable scanChangedInbox = () ->
            smsInboxWorker.execute(() -> SMSInboxScanner.scanAfterInboxChange(this));
    private final ContentObserver smsInboxObserver = new ContentObserver(smsInboxHandler) {
        @Override public void onChange(boolean selfChange) {
            if (!running) return;
            smsInboxHandler.removeCallbacks(scanChangedInbox);
            smsInboxHandler.postDelayed(scanChangedInbox, 250);
        }
    };
    private boolean observingSMSInbox;
    private final NotificationUpdateGate notificationGate = new NotificationUpdateGate();
    private volatile boolean running;

    public static void start(Context context) {
        try {
            START_GATE.request(() -> context.startForegroundService(
                    new Intent(context, StandaloneAgentService.class)) != null);
        } catch (RuntimeException error) { BridgeLog.error("standalone_agent_start_failed", error); }
    }

    static void sendManualHeartbeat() {
        throw new IllegalStateException("Local Bluetooth mode is active; cloud relay is disabled");
    }

    static void enqueueCallEvent(Context context, String json) {
        // Call events are delivered locally over Bluetooth/VoWLAN.
    }

    @Override public void onCreate() {
        super.onCreate();
        if (android.os.Build.VERSION.SDK_INT < 29) startForeground(BridgeNotification.WATCHDOG_ID,
                BridgeNotification.startup(this, "iTamas local bridge is active"));
        else startForeground(BridgeNotification.WATCHDOG_ID,
                BridgeNotification.startup(this, "iTamas local bridge is active"),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING);
        running = true;
        instance = this;
        START_GATE.created(this);
        ItamasBridgeManager.get(this).ensureStarted();
        RemoteRelayClient.get(this).startIfEnabled();
        SIMSlotObserver.start(this, () -> StandaloneAgentGateway.get(this).simSlotsChanged());
        ensureSmsInboxObserverRegistered();
        worker.execute(this::loop);
        BridgeLog.info("standalone_agent_created mode=local_only");
    }

    private void ensureSmsInboxObserverRegistered() {
        if (observingSMSInbox || checkSelfPermission(android.Manifest.permission.READ_SMS)
                != android.content.pm.PackageManager.PERMISSION_GRANTED) return;
        try {
            getContentResolver().registerContentObserver(
                    Telephony.Sms.CONTENT_URI, true, smsInboxObserver);
            observingSMSInbox = true;
        } catch (SecurityException error) {
            BridgeLog.error("sms_inbox_observer_unavailable", error);
        }
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        ensureSmsInboxObserverRegistered();
        return START_STICKY;
    }

    @Override public void onTaskRemoved(Intent rootIntent) {
        super.onTaskRemoved(rootIntent);
        if (running && BridgeConnectionState.allowed(this, false)) {
            try {
                startForegroundService(new Intent(getApplicationContext(), StandaloneAgentService.class));
                com.itamas.voble.VoBLEGatewayService.start(getApplicationContext());
            } catch (Throwable ignored) { }
        }
    }

    @Override public IBinder onBind(Intent intent) { return null; }

    @Override protected void dump(FileDescriptor fd, PrintWriter writer, String[] args) {
        if (args != null && Arrays.asList(args).contains("sms-preflight")) {
            writer.println("sms_preflight " + ItamasBridgeManager.get(this).smsPreflight());
            return;
        }
        writer.println("mode=local_only running=" + running);
    }

    private String lastRemoteMetricsKey = "";
    private long lastRemoteMetricsAtMs = 0L;

    private void loop() {
        BridgeNotification.refreshPinnedWidgetForced(this);
        int ticks = 0;
        while (running) {
            try {
                BridgeNotification.refreshPinnedWidget(this);
                if (ticks % 2 == 0) {
                    SMSInboxScanner.scanIfDue(this);
                }
                RemoteRelayClient relay = RemoteRelayClient.get(this);
                if (relay.isPartnerOnline()) {
                    org.json.JSONObject snap = RemoteRelayBridge.buildDeviceSnapshot(this);
                    StringBuilder kb = new StringBuilder(128);
                    kb.append(snap.optBoolean("airplane_mode", false)).append('|')
                      .append(snap.opt("hotspot_enabled")).append('|')
                      .append(snap.optBoolean("mobile_data_enabled", false)).append('|');
                    org.json.JSONObject bat = snap.optJSONObject("battery");
                    if (bat != null) kb.append(bat.optInt("percent", -1)).append(':').append(bat.optBoolean("charging", false));
                    kb.append('|');
                    org.json.JSONArray rSlots = snap.optJSONArray("radio_slots");
                    if (rSlots != null) {
                        for (int i = 0; i < rSlots.length(); i++) {
                            org.json.JSONObject s = rSlots.optJSONObject(i);
                            if (s == null) continue;
                            kb.append(s.optInt("slot_index", i)).append(',')
                              .append(s.optString("carrier_name", "")).append(',')
                              .append(s.optInt("signal_level", -1)).append(',')
                              .append(s.optString("network_mode", "")).append(',')
                              .append(s.optBoolean("default_data", false)).append(';');
                        }
                    }
                    String key = kb.toString();
                    long now = android.os.SystemClock.elapsedRealtime();
                    if (!key.equals(lastRemoteMetricsKey) || now - lastRemoteMetricsAtMs >= 45_000L) {
                        lastRemoteMetricsKey = key;
                        lastRemoteMetricsAtMs = now;
                        relay.publishEvent("metrics_update", "", 0, snap);
                    }
                }
            } catch (Exception error) {
                BridgeLog.error("standalone_local_cycle_failed", error);
            }
            ticks++;
            long sleepMs = (RemoteRelayClient.get(this).isPartnerOnline() || com.itamas.voble.VoBLEGatewayService.isAuthenticated()) ? 3_000L : 6_000L;
            try { Thread.sleep(sleepMs); }
            catch (InterruptedException stopped) { Thread.currentThread().interrupt(); return; }
        }
    }

    private void update(String detail) {
        long now = System.currentTimeMillis();
        if (!notificationGate.shouldPublish(detail, now)) return;
        getSystemService(android.app.NotificationManager.class).notify(
                BridgeNotification.WATCHDOG_ID, BridgeNotification.status(this, detail));
        notificationGate.published(detail, now);
    }

    @Override public void onDestroy() {
        running = false;
        if (instance == this) instance = null;
        START_GATE.destroyed(this);
        if (observingSMSInbox) getContentResolver().unregisterContentObserver(smsInboxObserver);
        smsInboxHandler.removeCallbacks(scanChangedInbox);
        smsInboxWorker.shutdownNow();
        worker.shutdownNow();
        SIMSlotObserver.stop(this);
        BridgeLog.info("standalone_agent_destroyed");
        super.onDestroy();
    }
}
