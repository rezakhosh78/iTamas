package com.itamas.voble;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.PendingIntent;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.Manifest;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothGatt;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import com.itamas.RemoteRelayClient;

import com.itamas.AndroidAgentIdentity;
import com.itamas.AppConfig;
import com.itamas.BridgeLog;
import com.itamas.CallRepository;
import com.itamas.RuntimeMode;
import com.itamas.SMSCommandExecutor;
import com.itamas.SimSlotJson;
import com.itamas.RemoteAudioSessionRegistry;
import com.itamas.PureLocalModeCoordinator;
import com.itamas.PureLocalModeRuntime;
import com.itamas.PureLocalModeWire;

import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.net.InetSocketAddress;
import java.net.URI;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Base64;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicBoolean;

public final class VoBLEGatewayService extends Service implements VoBLEGattServer.Listener {
    private static String[] appendArgs(String first, String[] rest) {
        String[] args = new String[rest.length + 1];
        args[0] = first;
        System.arraycopy(rest, 0, args, 1, rest.length);
        return args;
    }

    private static final String CHANNEL_ID = "itamas_voble";
    private static final String ACTION_DOZE_HEARTBEAT = "com.itamas.action.VOBLE_DOZE_HEARTBEAT";
    private static final long DOZE_HEARTBEAT_INTERVAL_MS = 60_000L;

    private static final int PAIRING_NOTIFICATION_ID = 4108;
    private static final com.itamas.ServiceStartGate START_GATE =
            new com.itamas.ServiceStartGate();
    private static volatile VoBLEGatewayService instance;
    private static volatile VoBLEDiagnostics.Snapshot diagnostics =
            VoBLEDiagnostics.idle("Android");
    private static volatile String pendingPairingCode = "";

    public static String diagnosticsSummary() {
        return VoBLEDiagnostics.summary(diagnostics);
    }

    public record LiveLinkTelemetry(
            boolean connected, int latencyMs, int mtu, int qualityLevel, long lastActivityAgeMs) {}

    public static boolean carriesTrial(com.itamas.LineTrial t) {
        VoBLEGatewayService service=instance;
        if(service==null || service.destroyed || t==null || t.closed)return false;
        VoBLEMediaSession m=service.media;
        VoBLEMediaSession.Identity id=service.mediaIdentity;
        return m!=null && id!=null && t.call.equals(id.callId()) && m.matches(id) && m.carries(t);
    }

    public static boolean isAuthenticated() {
        VoBLEGatewayService active = instance;
        return active != null && !active.destroyed && active.channel.hasReadyOwner();
    }

    public static LiveLinkTelemetry liveLinkTelemetry() {
        VoBLEGatewayService active = instance;
        if (active == null || active.destroyed || !active.channel.hasReadyOwner()) {
            return new LiveLinkTelemetry(false, -1, 23, 0, -1L);
        }
        SessionContext ctx = active.session;
        String devId = ctx != null ? ctx.deviceId : null;
        VoBLEGattServer g = active.gatt;
        int mtu = (g != null && devId != null) ? g.negotiatedMtu(devId) : 23;
        int latency = (g != null && devId != null) ? g.lastLinkLatencyMs(devId) : -1;
        long ageMs = (g != null && devId != null) ? g.lastActivityAgeMs(devId) : -1L;
        int quality;
        if (ageMs > 18_000L) {
            quality = 1;
        } else if (latency >= 0) {
            if (latency <= 55) quality = 4;
            else if (latency <= 125) quality = 3;
            else if (latency <= 240) quality = 2;
            else quality = 1;
        } else {
            quality = mtu >= 185 ? 4 : 3;
        }
        return new LiveLinkTelemetry(true, latency, mtu, quality, ageMs);
    }

    public static String pendingPairingCode() {
        return pendingPairingCode;
    }

    public static boolean hasStoredCredential(Context context) {
        String identity = AndroidAgentIdentity.agentID(context);
        return VoBLECredentialStore.androidPrivatePreferences(context).hasCredential(identity);
    }

    /** Local recovery path for a stale iPhone credential. It never opens a remote reset endpoint. */
    public static void clearStoredCredential(Context context) {
        VoBLEGatewayService active = instance;
        if (active != null) {
            active.controlQueue.execute(active::revokeLocalCredential);
            return;
        }
        String identity = AndroidAgentIdentity.agentID(context);
        VoBLECredentialStore.androidPrivatePreferences(context).revoke(identity);
        clearPairingCode(context);
        diagnostics = VoBLEDiagnostics.idle(RuntimeMode.agentLabel(context));
    }

    private record SessionContext(
            String deviceId, byte[] sessionId, String callId, long generation) {}

    private final ExecutorService controlQueue = Executors.newSingleThreadExecutor();
    // Provider snapshots can take seconds. Keep them off the live call-control queue.
    private final ExecutorService historyQueue = Executors.newSingleThreadExecutor();
    // Privileged network/APN/hotspot/USSD commands can take seconds on screen-off/Doze.
    // Never block the live BLE controlQueue or stall unrelated network toggles behind one slow command.
    private final ExecutorService networkQueue = Executors.newFixedThreadPool(4, runnable -> {
        Thread t = new Thread(runnable, "itamas-voble-network");
        t.setDaemon(true);
        return t;
    });
    private final ExecutorService mediaQueue = Executors.newSingleThreadExecutor();
    // Keep blocking Telecom invocations (answer/dial/end) and PCM/AudioBridge setup off controlQueue
    // so live BLE control messages and call_state notifications are never delayed by 2-5 seconds!
    private final ExecutorService telecomQueue = Executors.newSingleThreadExecutor(runnable -> {
        Thread t = new Thread(runnable, "itamas-voble-telecom");
        t.setDaemon(true);
        return t;
    });
    private final ExecutorService callMediaExecutor = Executors.newSingleThreadExecutor(runnable -> {
        Thread t = new Thread(runnable, "itamas-voble-call-media");
        t.setDaemon(true);
        return t;
    });
    private final Object mediaStartLock = new Object();
    private volatile long lastAudioBridgeWarmAtMs = 0L;
    private final Object callWakeLockGuard = new Object();
    private volatile PowerManager.WakeLock activeCallWakeLock;
    private final java.util.concurrent.ScheduledExecutorService metricsPushScheduler =
            Executors.newSingleThreadScheduledExecutor();
    private volatile String lastPushedMetrics = "";
    private volatile String lastPushedCoreMetrics = "";
    private volatile long lastPushedMetricsAt = 0L;
    private volatile boolean forceNextMetricsPush = false;
    private volatile boolean destroyed;
    private final AtomicBoolean instantMetricsPending = new AtomicBoolean();
    private final Runnable debouncedMetricsPush = () -> {
        instantMetricsPending.set(false);
        if (this.destroyed) return;
        try { controlQueue.execute(this::pushLiveMetricsTick); }
        catch (java.util.concurrent.RejectedExecutionException ignored) { }
    };
    private final AtomicBoolean coalescedSignalPending = new AtomicBoolean();
    private final Runnable coalescedSignalPush = () -> {
        coalescedSignalPending.set(false);
        if (this.destroyed) return;
        try { controlQueue.execute(this::pushLiveMetricsTick); }
        catch (java.util.concurrent.RejectedExecutionException ignored) { }
    };
    private final java.util.List<android.util.Pair<android.telephony.TelephonyManager, Object>> telephonyCallbacks =
            new java.util.ArrayList<>();
    private final BroadcastReceiver metricsEventReceiver = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (destroyed || intent == null) return;
            if (Intent.ACTION_AIRPLANE_MODE_CHANGED.equals(intent.getAction())) {
                forceNextMetricsPush = true;
                try { controlQueue.execute(VoBLEGatewayService.this::pushLiveMetricsTick); }
                catch (java.util.concurrent.RejectedExecutionException ignored) { }
                mainHandler.postDelayed(() -> {
                    if (!destroyed) {
                        forceNextMetricsPush = true;
                        triggerInstantMetricsPush();
                    }
                }, 700L);
                return;
            }
            triggerInstantMetricsPush();
        }
    };
    private final VoBLEControlChannel channel = new VoBLEControlChannel();
    private final AtomicLong generations = new AtomicLong();
    private final Map<String, Long> callGenerations = new ConcurrentHashMap<>();
    private final Map<String, String> peerIdentities = new ConcurrentHashMap<>();
    private final SecureRandom random = new SecureRandom();
    private VoBLEPairingManager pairingManager;
    private VoBLEGattServer gatt;
    private VoBLECallController calls;
    private final Object mediaLifecycleLock = new Object();
    private final Object outgoingControlOwner = new Object();
    private volatile String outgoingOwnedCallId = "";
    private final java.util.Set<String> localEndedNotifiedToPhone = java.util.concurrent.ConcurrentHashMap.newKeySet();

    public static boolean isPeerReady() {
        VoBLEGatewayService active = instance;
        if (active == null || active.destroyed) return false;
        SessionContext s = active.session;
        return s != null && active.channel.isReady(s.deviceId);
    }

    public static boolean hasPendingRemoteDial() {
        VoBLEGatewayService active = instance;
        if (active == null || active.destroyed) return false;
        return active.calls != null && active.calls.hasPendingDial();
    }
    private volatile VoBLEMediaSession media;
    private volatile VoBLEMediaSession.Identity mediaIdentity;
    private VoBLEMediaSession.Identity lastDownlinkIdentity;
    private long lastDownlinkSequence = 0L;
    private long lastDownlinkTimestamp = 0L;
    private long remoteMediaEpoch; // guarded by remoteMediaLock
    private final Object remoteMediaLock = new Object();
    private volatile VoBLEPCMBridgeSession remoteRelayPcm;
    private volatile String remoteRelayCallId = "";
    private volatile boolean remoteRelayMediaRunning;
    private volatile ExecutorService remoteRelayMediaPumps;
    private final java.util.concurrent.atomic.AtomicInteger vobleMediaRecoverCount = new java.util.concurrent.atomic.AtomicInteger(0);
    private final java.util.concurrent.atomic.AtomicInteger remoteMediaRecoverCount = new java.util.concurrent.atomic.AtomicInteger(0);
    private final java.util.concurrent.atomic.AtomicInteger earlyMediaIoFailures = new java.util.concurrent.atomic.AtomicInteger(0);
    private volatile String earlyMediaFailCallId = "";
    private final java.util.concurrent.ArrayBlockingQueue<byte[]> remoteUplinkQueue =
            new java.util.concurrent.ArrayBlockingQueue<>(4);
    private volatile SessionContext session;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private Runnable pendingBluetoothRestart;
    private final Runnable verifyBluetoothRestart = () -> {
        if (this.destroyed || this.gatt == null || !isBluetoothAdapterEnabled()
                || !com.itamas.BridgeConnectionState.allowed(VoBLEGatewayService.this, false)
                || this.gatt.hasReadyPeer()) return;
        if (!this.gatt.ensureAdvertisingAlive(true)) startAdvertisingWithRetry();
    };
    private Runnable pendingBluetoothClose;
    private volatile long lastAdvertisingWatchdogAt = 0L;
    private final AtomicLong advertisingRetries = new AtomicLong();
    private final AtomicBoolean advertisingRetryPending = new AtomicBoolean();
    private final VoBLERecoveryRequest recoveryRequest = new VoBLERecoveryRequest();
    private boolean isBluetoothAdapterEnabled() {
        try {
            android.bluetooth.BluetoothManager bm = getSystemService(android.bluetooth.BluetoothManager.class);
            BluetoothAdapter adapter = bm != null ? bm.getAdapter() : null;
            return adapter != null && adapter.isEnabled();
        } catch (Throwable ignored) {
            return false;
        }
    }

    private final Runnable advertisingRetry = () -> {
        advertisingRetryPending.set(false);
        if (destroyed) return;
        if (gatt == null || !gatt.hasBluetoothPermissions()) return;
        if (!isBluetoothAdapterEnabled()) {
            advertisingRetries.set(0);
            BridgeLog.info("voble_gatt_advertising_retry_paused_bt_off");
            return;
        }
        BridgeLog.info("voble_gatt_advertising_retry attempt=" + advertisingRetries.get());
        long attemptsBeforeStart = advertisingRetries.get();
        if (!gatt.start()) {
            BridgeLog.info("voble_gatt_advertising_retry_blocked");
            // start() can return false before Android has an advertiser, without
            // issuing an advertising callback. Keep retrying through that race.
            if (advertisingRetries.get() == attemptsBeforeStart) scheduleAdvertisingRetry(-5);
        }
    };
    /** Bluetooth can be toggled after the foreground service starts; retry advertising on STATE_ON. */
    private final com.itamas.IncomingSMSReceiver incomingSmsReceiver = new com.itamas.IncomingSMSReceiver();
    private boolean incomingSmsReceiverRegistered;
    private volatile boolean dozeHeartbeatReceiverRegistered;
    private final BroadcastReceiver dozeHeartbeatReceiver = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (destroyed || intent == null || !ACTION_DOZE_HEARTBEAT.equals(intent.getAction())) return;
            SessionContext target = session;
            if (target != null && channel.isReady(target.deviceId)) {
                scheduleDozeHeartbeatAlarm();
                if (CallRepository.firstId().isEmpty() && media == null) {
                    try { controlQueue.execute(VoBLEGatewayService.this::pushLiveMetricsTick); }
                    catch (java.util.concurrent.RejectedExecutionException ignored) { }
                }
            } else {
                cancelDozeHeartbeatAlarm();
            }
        }
    };

    private PendingIntent dozeHeartbeatPendingIntent() {
        Intent intent = new Intent(ACTION_DOZE_HEARTBEAT).setPackage(getPackageName());
        return PendingIntent.getBroadcast(
                this, 4119, intent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    private void scheduleDozeHeartbeatAlarm() {
        if (destroyed) return;
        try {
            AlarmManager am = getSystemService(AlarmManager.class);
            if (am == null) return;
            long triggerAt = android.os.SystemClock.elapsedRealtime() + DOZE_HEARTBEAT_INTERVAL_MS;
            PendingIntent pi = dozeHeartbeatPendingIntent();
            if (Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms()) {
                am.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi);
            } else {
                am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi);
            }
        } catch (Throwable ignored) { }
    }

    private void cancelDozeHeartbeatAlarm() {
        try {
            AlarmManager am = getSystemService(AlarmManager.class);
            if (am != null) am.cancel(dozeHeartbeatPendingIntent());
        } catch (Throwable ignored) { }
    }
    private boolean smsInboxObserverRegistered;
    private final Runnable scanSmsInboxRunnable = () ->
            networkQueue.execute(() -> com.itamas.SMSInboxScanner.scanAfterInboxChange(VoBLEGatewayService.this));
    private final android.database.ContentObserver smsInboxObserver =
            new android.database.ContentObserver(new Handler(Looper.getMainLooper())) {
                @Override public void onChange(boolean selfChange) {
                    if (destroyed) return;
                    mainHandler.removeCallbacks(scanSmsInboxRunnable);
                    mainHandler.postDelayed(scanSmsInboxRunnable, 200L);
                }
            };
    private final BroadcastReceiver bluetoothStateReceiver = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (intent == null) return;
            if (android.bluetooth.BluetoothDevice.ACTION_BOND_STATE_CHANGED.equals(intent.getAction())) {
                int prev = intent.getIntExtra(android.bluetooth.BluetoothDevice.EXTRA_PREVIOUS_BOND_STATE, -1);
                int curr = intent.getIntExtra(android.bluetooth.BluetoothDevice.EXTRA_BOND_STATE, -1);
                com.itamas.BridgeLog.info("voble_bond_state_changed prev=" + prev + " curr=" + curr);
                return;
            }
            if (Intent.ACTION_SCREEN_ON.equals(intent.getAction())
                    || Intent.ACTION_USER_PRESENT.equals(intent.getAction())
                    || Intent.ACTION_POWER_CONNECTED.equals(intent.getAction())
                    || PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED.equals(intent.getAction())) {
                if (!destroyed && gatt != null && com.itamas.BridgeConnectionState.allowed(context, false)) {
                    if (!gatt.ensureAdvertisingAlive()) {
                        startAdvertisingWithRetry();
                    }
                    SessionContext activeTarget = session;
                    if (activeTarget != null && channel.isReady(activeTarget.deviceId)) {
                        scheduleDozeHeartbeatAlarm();
                        if (CallRepository.firstId().isEmpty() && media == null) {
                            try { controlQueue.execute(VoBLEGatewayService.this::pushLiveMetricsTick); }
                            catch (java.util.concurrent.RejectedExecutionException ignored) { }
                        }
                    }
                }
                return;
            }
            if (!BluetoothAdapter.ACTION_STATE_CHANGED.equals(intent.getAction())) return;
            int state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR);
            if (state == BluetoothAdapter.STATE_ON) {
                BridgeLog.info("voble_bluetooth_on_restart_advertising");
                advertisingRetries.set(0);
                clearAdvertisingRetry();
                if (pendingBluetoothClose != null) {
                    mainHandler.removeCallbacks(pendingBluetoothClose);
                    pendingBluetoothClose = null;
                }
                if (pendingBluetoothRestart != null) mainHandler.removeCallbacks(pendingBluetoothRestart);
                pendingBluetoothRestart = () -> {
                    pendingBluetoothRestart = null;
                    if (!destroyed) {
                        if (gatt != null) {
                            // Never kill a fresh GATT server that already accepted/authenticated the iPhone!
                            if (gatt.hasReadyPeer() || gatt.hasFreshActiveLink()) {
                                BridgeLog.info("voble_bluetooth_on_kept_live_link");
                                gatt.ensureAdvertisingAlive();
                                return;
                            }
                            gatt.close();
                            gatt.markBluetoothToggled();
                        }
                        startAdvertisingWithRetry();
                    }
                };
                // Match iTell (Ld4.onReceive): open GATT server immediately (0ms) on STATE_ON
                // so iOS CBConnectPeripheralOptionEnableAutoReconnect never connects before SERVICE_UUID is up!
                mainHandler.post(pendingBluetoothRestart);
                mainHandler.removeCallbacks(verifyBluetoothRestart);
                mainHandler.postDelayed(verifyBluetoothRestart, 2_000L);
                mainHandler.postDelayed(verifyBluetoothRestart, 12_000L);
            } else if (state == BluetoothAdapter.STATE_TURNING_OFF || state == BluetoothAdapter.STATE_OFF) {
                mainHandler.removeCallbacks(verifyBluetoothRestart);
                if (state == BluetoothAdapter.STATE_TURNING_OFF) {
                    notifyPeerDisconnectingBeforeClose();
                } else {
                    BridgeLog.info("voble_bluetooth_off_close_advertising");
                }
                if (pendingBluetoothRestart != null) {
                    mainHandler.removeCallbacks(pendingBluetoothRestart);
                    pendingBluetoothRestart = null;
                }
                if (pendingBluetoothClose != null) {
                    mainHandler.removeCallbacks(pendingBluetoothClose);
                    pendingBluetoothClose = null;
                }
                clearAdvertisingRetry();
                lastPushedMetrics = "";
                lastPushedCoreMetrics = "";
                lastPushedMetricsAt = 0L;
                if (state == BluetoothAdapter.STATE_TURNING_OFF) {
                    pendingBluetoothClose = () -> {
                        pendingBluetoothClose = null;
                        if (!destroyed && gatt != null) gatt.close();
                    };
                    // 180ms gives `peer_disconnecting` indication time to flush while still
                    // calling `cancelConnection(peer)` before the radio cuts power so iOS
                    // receives an immediate `didDisconnect` in the background!
                    mainHandler.postDelayed(pendingBluetoothClose, 90L);
                } else if (gatt != null) {
                    gatt.close();
                }
            }
        }
    };

    public static void start(Context context) {
        if (!com.itamas.BridgeConnectionState.allowed(context, false)) return;
        if (!hasPermissions(context)) return;
        try {
            var result = START_GATE.request(() -> {
                Intent intent = new Intent(context, VoBLEGatewayService.class);
                return (Build.VERSION.SDK_INT >= 26 ? context.startForegroundService(intent)
                        : context.startService(intent)) != null;
            });
            VoBLEGatewayService active = instance;
            if (result == com.itamas.ServiceStartGate.Result.RUNNING && active != null) {
                active.recoveryRequest.request(active.mainHandler::post,
                        () -> instance == active && !active.destroyed, active::recoverAdvertising);
            }
        } catch (IllegalStateException | SecurityException restricted) {
            BridgeLog.error("voble_service_start_deferred", restricted);
        }
    }

    public static boolean hasPermissions(Context context) {
        return Build.VERSION.SDK_INT < 31
                || (context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)
                        == PackageManager.PERMISSION_GRANTED
                && context.checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE)
                        == PackageManager.PERMISSION_GRANTED);
    }

    private static final String BLE_SMS_OUTBOX_PREFS = "voble_sms_outbox";
    private static final String BLE_SMS_OUTBOX_KEY = "pending_json";
    private static final int BLE_SMS_OUTBOX_MAX = 50;
    private static final long BLE_SMS_OUTBOX_TTL_MS = 24L * 60L * 60L * 1000L;
    private static final Object BLE_SMS_OUTBOX_LOCK = new Object();

    private static String smsDeliveryId(org.json.JSONObject event) {
        if (event == null) return "";
        String id = event.optString("delivery_id", "");
        if (!id.isEmpty()) return id;
        return event.optString("event_id", "");
    }

    private static String sessionHex(byte[] sessionId) {
        if (sessionId == null || sessionId.length == 0) return "";
        StringBuilder sb = new StringBuilder(sessionId.length * 2);
        for (byte b : sessionId) {
            sb.append(Character.forDigit((b >>> 4) & 0xF, 16));
            sb.append(Character.forDigit(b & 0xF, 16));
        }
        return sb.toString();
    }

    private static void enqueueBleSmsOutbox(Context context, org.json.JSONObject event) {
        if (context == null || event == null) return;
        String id = smsDeliveryId(event);
        long now = System.currentTimeMillis();
        synchronized (BLE_SMS_OUTBOX_LOCK) {
            try {
                android.content.SharedPreferences prefs = context.getApplicationContext()
                        .getSharedPreferences(BLE_SMS_OUTBOX_PREFS, Context.MODE_PRIVATE);
                org.json.JSONArray arr = new org.json.JSONArray(prefs.getString(BLE_SMS_OUTBOX_KEY, "[]"));
                org.json.JSONArray next = new org.json.JSONArray();
                boolean exists = false;
                for (int i = 0; i < arr.length(); i++) {
                    org.json.JSONObject entry = arr.optJSONObject(i);
                    if (entry == null) continue;
                    long queuedAt = entry.optLong("queued_at", now);
                    if (now - queuedAt > BLE_SMS_OUTBOX_TTL_MS) continue;
                    if (!id.isEmpty() && id.equals(entry.optString("id", ""))) {
                        exists = true;
                    }
                    next.put(entry);
                }
                if (!exists) {
                    org.json.JSONObject item = new org.json.JSONObject()
                            .put("id", id)
                            .put("queued_at", now)
                            .put("sent_session", "")
                            .put("last_sent_at", 0L)
                            .put("attempts", 0)
                            .put("event", new org.json.JSONObject(event.toString()));
                    next.put(item);
                }
                while (next.length() > BLE_SMS_OUTBOX_MAX) {
                    next.remove(0);
                }
                prefs.edit().putString(BLE_SMS_OUTBOX_KEY, next.toString()).apply();
            } catch (Exception ignored) { }
        }
    }

    private static void markBleSmsSent(Context context, String deliveryId, String currentSessionHex, long now) {
        if (context == null || deliveryId == null || deliveryId.isEmpty()) return;
        synchronized (BLE_SMS_OUTBOX_LOCK) {
            try {
                android.content.SharedPreferences prefs = context.getApplicationContext()
                        .getSharedPreferences(BLE_SMS_OUTBOX_PREFS, Context.MODE_PRIVATE);
                org.json.JSONArray arr = new org.json.JSONArray(prefs.getString(BLE_SMS_OUTBOX_KEY, "[]"));
                boolean changed = false;
                for (int i = 0; i < arr.length(); i++) {
                    org.json.JSONObject entry = arr.optJSONObject(i);
                    if (entry == null) continue;
                    if (deliveryId.equals(entry.optString("id", ""))) {
                        entry.put("sent_session", currentSessionHex == null ? "" : currentSessionHex);
                        entry.put("last_sent_at", now);
                        entry.put("attempts", entry.optInt("attempts", 0) + 1);
                        changed = true;
                        break;
                    }
                }
                if (changed) {
                    prefs.edit().putString(BLE_SMS_OUTBOX_KEY, arr.toString()).apply();
                }
            } catch (Exception ignored) { }
        }
    }

    private static java.util.List<org.json.JSONObject> snapshotDueBleSmsOutbox(
            Context context, String currentSessionHex) {
        java.util.List<org.json.JSONObject> result = new java.util.ArrayList<>();
        if (context == null) return result;
        long now = System.currentTimeMillis();
        synchronized (BLE_SMS_OUTBOX_LOCK) {
            try {
                android.content.SharedPreferences prefs = context.getApplicationContext()
                        .getSharedPreferences(BLE_SMS_OUTBOX_PREFS, Context.MODE_PRIVATE);
                String raw = prefs.getString(BLE_SMS_OUTBOX_KEY, "[]");
                if ("[]".equals(raw) || raw.isEmpty()) return result;
                org.json.JSONArray arr = new org.json.JSONArray(raw);
                org.json.JSONArray kept = new org.json.JSONArray();
                boolean pruned = false;
                for (int i = 0; i < arr.length(); i++) {
                    org.json.JSONObject entry = arr.optJSONObject(i);
                    if (entry == null) { pruned = true; continue; }
                    long queuedAt = entry.optLong("queued_at", now);
                    if (now - queuedAt > BLE_SMS_OUTBOX_TTL_MS) { pruned = true; continue; }
                    String sentSession = entry.optString("sent_session", "");
                    long lastSentAt = entry.optLong("last_sent_at", 0L);
                    int attempts = entry.optInt("attempts", 0);
                    // Safety expiry for legacy iOS clients that do not send `sms_ack`.
                    if (attempts >= 5 && lastSentAt > 0L && (now - lastSentAt) >= 30_000L) {
                        pruned = true;
                        continue;
                    }
                    kept.put(entry);
                    boolean neverSent = sentSession.isEmpty() || lastSentAt <= 0L;
                    boolean newSession = currentSessionHex != null && !currentSessionHex.isEmpty()
                            && !currentSessionHex.equals(sentSession);
                    boolean retryDue = attempts < 5 && (now - lastSentAt) >= 4_500L;
                    if (neverSent || newSession || retryDue) {
                        org.json.JSONObject ev = entry.optJSONObject("event");
                        if (ev != null) result.add(new org.json.JSONObject(ev.toString()));
                    }
                }
                if (pruned) {
                    prefs.edit().putString(BLE_SMS_OUTBOX_KEY, kept.toString()).apply();
                }
            } catch (Exception ignored) { }
        }
        return result;
    }

    public static void acknowledgeSmsFromRemote(Context context, String deliveryId) {
        removeBleSmsOutbox(context, deliveryId);
    }

    private static void removeBleSmsOutbox(Context context, String deliveryId) {
        if (context == null || deliveryId == null || deliveryId.isEmpty()) return;
        synchronized (BLE_SMS_OUTBOX_LOCK) {
            try {
                android.content.SharedPreferences prefs = context.getApplicationContext()
                        .getSharedPreferences(BLE_SMS_OUTBOX_PREFS, Context.MODE_PRIVATE);
                org.json.JSONArray arr = new org.json.JSONArray(prefs.getString(BLE_SMS_OUTBOX_KEY, "[]"));
                org.json.JSONArray next = new org.json.JSONArray();
                boolean changed = false;
                for (int i = 0; i < arr.length(); i++) {
                    org.json.JSONObject entry = arr.optJSONObject(i);
                    if (entry == null) continue;
                    if (deliveryId.equals(entry.optString("id", ""))) {
                        changed = true;
                        continue;
                    }
                    next.put(entry);
                }
                if (changed) {
                    prefs.edit().putString(BLE_SMS_OUTBOX_KEY, next.toString()).apply();
                }
            } catch (Exception ignored) { }
        }
    }

    public static void publishSMS(Context context, org.json.JSONObject event) {
        if (context == null || event == null) return;
        // Persist in durable BLE outbox BEFORE attempting delivery so an app-swipe restart
        // or momentary BLE reconnection NEVER drops an incoming SMS!
        enqueueBleSmsOutbox(context, event);
        VoBLEGatewayService active = instance;
        if (active == null) {
            // Even when Bluetooth is off and VoBLEGatewayService is not running, deliver SMS over Remote Server.
            try {
                RemoteRelayClient.get(context).publishEvent("sms_event", "", 0, new JSONObject(event.toString()));
            } catch (Exception ignored) { }
            start(context);
            com.itamas.StandaloneAgentService.start(context);
            active = instance;
            if (active == null) return;
        }
        VoBLEGatewayService target = active;
        target.controlQueue.execute(() -> target.publishSMS(event));
    }

    public static void publishCallState(
            Context context, String callId, String direction, String state, String number, int slotIndex) {
        publishCallState(context, callId, direction, state, number, slotIndex, -1, "");
    }

    public static void publishCallState(
            Context context, String callId, String direction, String state, String number, int slotIndex,
            int disconnectCode, String disconnectReason) {
        VoBLEGatewayService active = instance;
        if (active == null) {
            // Even when Bluetooth is off, deliver call state events over Remote Server.
            try {
                if (callId != null && !callId.isBlank()) {
                    JSONObject callBody = new JSONObject()
                            .put("direction", direction)
                            .put("state", state)
                            .put("number", number == null ? "" : number)
                            .put("slot_index", slotIndex);
                    if (disconnectCode >= 0) callBody.put("disconnect_code", disconnectCode);
                    if (disconnectReason != null && !disconnectReason.isEmpty()) {
                        callBody.put("disconnect_reason", disconnectReason);
                    }
                    com.itamas.RemoteRelayBridge.onTelecomCallEvent(context, callId, direction, state);
                    RemoteRelayClient.get(context).publishEvent("call_state", callId, 0, callBody);
                }
            } catch (Exception ignored) { }
            start(context);
            return;
        }
        active.controlQueue.execute(() -> active.publishCallState(
                callId, direction, state, number, slotIndex, disconnectCode, disconnectReason));
    }

    @Override public void onCreate() {
        super.onCreate();
        instance = this;
        metricsPushScheduler.scheduleWithFixedDelay(
                () -> {
                    if (destroyed) return;
                    try { controlQueue.execute(this::pushLiveMetricsTick); }
                    catch (java.util.concurrent.RejectedExecutionException ignored) { }
                    // Periodic idle BLE advertising watchdog (every 24s) so leaving the Android
                    // phone behind for 15+ minutes or Doze never silently drops BLE advertising.
                    long nowMs = android.os.SystemClock.elapsedRealtime();
                    if (nowMs - lastAdvertisingWatchdogAt >= 24_000L) {
                        lastAdvertisingWatchdogAt = nowMs;
                        mainHandler.post(() -> {
                            if (!destroyed && gatt != null
                                    && com.itamas.BridgeConnectionState.allowed(VoBLEGatewayService.this, false)) {
                                if (!gatt.ensureAdvertisingAlive()) {
                                    startAdvertisingWithRetry();
                                }
                            }
                        });
                    }
                },
                1000, 2000, java.util.concurrent.TimeUnit.MILLISECONDS);
        START_GATE.created(this);
        SimSlotJson.startDisplayListeners(this, this::triggerInstantMetricsPush);
        // Share the persistent agent notification while retaining foreground service status.
        Notification notification = com.itamas.BridgeNotification.startup(this, "iTamas local bridge is active");
        if (android.os.Build.VERSION.SDK_INT < 29) startForeground(com.itamas.BridgeNotification.WATCHDOG_ID, notification);
        else startForeground(com.itamas.BridgeNotification.WATCHDOG_ID, notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE);
        com.itamas.BridgeNotification.refreshPinnedWidgetForced(this);
        VoBLECredentialStore credentials = VoBLECredentialStore.androidPrivatePreferences(this);
        pairingManager = new VoBLEPairingManager(credentials);
        calls = new VoBLECallController(request -> {
            // Run only after authentication, replay, generation and call ID checks.
            if ("answer".equals(request.action())) {
                String id = request.callId();
                if (destroyed || CallRepository.isLocallyOwnedOnAndroid(id))
                    return VoBLECallController.Result.failure("answer_unavailable");
                int state = CallRepository.state(id);
                if (state == android.telecom.Call.STATE_ACTIVE || state == android.telecom.Call.STATE_HOLDING)
                    return VoBLECallController.Result.success("accepted");
                if (state != android.telecom.Call.STATE_RINGING)
                    return VoBLECallController.Result.failure("not_ringing");
                CallRepository.markRemoteOwned(id);
                outgoingOwnedCallId = id;
                RemoteAudioSessionRegistry.ownCall(outgoingControlOwner, id);
                RemoteAudioSessionRegistry.setVoBLE(true);
                com.itamas.iTamasInCallService.reassertAudioSilence();
                // Audio routing runs independently. Its result cannot veto Telecom.
                if (destroyed || !id.equals(outgoingOwnedCallId)) {
                    mainHandler.post(() -> abandonRingingAnswer(id, request.generation()));
                    return VoBLECallController.Result.failure("answer_unavailable");
                }
                // Pre-warm Android 11 foreground shell BEFORE Telecom answer so HeapDumpActivity
                // completes during the 550-850ms RINGING->ACTIVE window (zero post-answer audio delay).
                sendAndroid11PrewarmSignal(true);
                CallRepository.ActionResult dispatch = CallRepository.dispatchBluetoothAnswer(this, request.requestId(), id);
                if (!dispatch.success) {
                    sendAndroid11PrewarmSignal(false);
                    mainHandler.post(() -> abandonRingingAnswer(id, request.generation()));
                    return VoBLECallController.Result.failure("telecom_failed", dispatch.error);
                }
                mainHandler.postDelayed(() -> abandonRingingAnswer(id, request.generation()), 8_000L);
                if (Build.VERSION.SDK_INT == 30 || Build.VERSION.SDK_INT >= 33) {
                    SessionContext target = session;
                    String peerIdentity = target != null ? peerIdentities.get(target.deviceId) : null;
                    if (target != null && peerIdentity != null && channel.isReady(target.deviceId)) {
                        final String devId = target.deviceId;
                        final byte[] sessId = target.sessionId;
                        final long answerGen = request.generation();
                        final long prestartDelayMs = Build.VERSION.SDK_INT >= 33 ? 80L : 120L;
                        mainHandler.postDelayed(() -> {
                            if (destroyed || !id.equals(outgoingOwnedCallId)
                                    || CallRepository.isLocallyOwnedOnAndroid(id)
                                    || !calls.ownsCall(id, answerGen)) return;
                            int st = CallRepository.state(id);
                            if (st == android.telecom.Call.STATE_RINGING
                                    || st == android.telecom.Call.STATE_ACTIVE) {
                                prestartFullDuplexMediaAsync(devId, peerIdentity, sessId, id, answerGen, true);
                            }
                        }, prestartDelayMs);
                    }
                }
                BridgeLog.info("voble_answer_dispatched awaiting_active=true");
                return VoBLECallController.Result.success("accepted");
            }
            CallRepository.ActionResult result = CallRepository.executeRemote(
                    VoBLEGatewayService.this, request.requestId(), request.action(), request.callId(),
                    request.number(), request.simAccount());
            return result.success
                    ? VoBLECallController.Result.success("accepted")
                    : VoBLECallController.Result.failure("telecom_failed", result.error);
        });
        gatt = new VoBLEGattServer(this, this, channel);
        RemoteRelayClient relay = RemoteRelayClient.get(this);
        relay.ensureDefaultHandler();
        relay.startIfEnabled();
        try {
            IntentFilter filter = new IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED);
            filter.addAction(android.bluetooth.BluetoothDevice.ACTION_BOND_STATE_CHANGED);
            filter.addAction(Intent.ACTION_SCREEN_ON);
            filter.addAction(Intent.ACTION_USER_PRESENT);
            filter.addAction(Intent.ACTION_POWER_CONNECTED);
            filter.addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED);
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(bluetoothStateReceiver, filter, Context.RECEIVER_EXPORTED);
            } else {
                registerReceiver(bluetoothStateReceiver, filter);
            }
        } catch (RuntimeException error) {
            BridgeLog.error("voble_bluetooth_receiver_register_failed", error);
        }
        try {
            IntentFilter hbFilter = new IntentFilter(ACTION_DOZE_HEARTBEAT);
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(dozeHeartbeatReceiver, hbFilter, Context.RECEIVER_NOT_EXPORTED);
            } else {
                registerReceiver(dozeHeartbeatReceiver, hbFilter);
            }
            dozeHeartbeatReceiverRegistered = true;
        } catch (RuntimeException ignored) { }
        registerInstantMetricsObservers();
        try {
            IntentFilter smsFilter = new IntentFilter(android.provider.Telephony.Sms.Intents.SMS_RECEIVED_ACTION);
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(incomingSmsReceiver, smsFilter, "android.permission.BROADCAST_SMS", null, Context.RECEIVER_EXPORTED);
            } else {
                registerReceiver(incomingSmsReceiver, smsFilter, "android.permission.BROADCAST_SMS", null);
            }
            incomingSmsReceiverRegistered = true;
        } catch (RuntimeException error) {
            BridgeLog.error("voble_sms_receiver_register_failed", error);
        }
        registerSmsInboxObserverIfPermitted();
        if (!gatt.start()) {
            boolean hasBluetoothPermissions = gatt.hasBluetoothPermissions();
            BridgeLog.info(hasBluetoothPermissions
                    ? "voble_gatt_start_deferred" : "voble_waiting_for_bluetooth_permission");
            // If Bluetooth is still powering up, start() has no callback to
            // trigger the normal retry path. The state receiver will also retry
            // on STATE_ON; this covers adapters that report ON before ready.
            if (hasBluetoothPermissions) scheduleAdvertisingRetry(-5);
        }
    }

    private void registerSmsInboxObserverIfPermitted() {
        if (smsInboxObserverRegistered || destroyed) return;
        if (checkSelfPermission(android.Manifest.permission.READ_SMS)
                != android.content.pm.PackageManager.PERMISSION_GRANTED) return;
        try {
            getContentResolver().registerContentObserver(
                    android.provider.Telephony.Sms.CONTENT_URI, true, smsInboxObserver);
            smsInboxObserverRegistered = true;
        } catch (SecurityException ignored) { }
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (!com.itamas.BridgeConnectionState.allowed(this, false)) { stopSelf(); return START_NOT_STICKY; }
        registerSmsInboxObserverIfPermitted();
        com.itamas.BridgeNotification.refreshPinnedWidgetForced(this);
        recoverAdvertising();
        return START_STICKY;
    }

    @Override public void onTaskRemoved(Intent rootIntent) {
        super.onTaskRemoved(rootIntent);
        if (!destroyed && com.itamas.BridgeConnectionState.allowed(this, false)) {
            try {
                startForegroundService(new Intent(getApplicationContext(), VoBLEGatewayService.class));
                com.itamas.StandaloneAgentService.start(getApplicationContext());
            } catch (Throwable ignored) { }
        }
    }

    // Main thread only. GATT.start() is a no-op while its server is healthy;
    // do not close GATT, authentication, or media to repair advertising.
    private void recoverAdvertising() {
        if (destroyed) return;
        advertisingRetries.set(0);
        clearAdvertisingRetry();
        if (gatt != null && gatt.ensureAdvertisingAlive(true)) {
            return;
        }
        startAdvertisingWithRetry();
    }

    private void startAdvertisingWithRetry() {
        if (destroyed || gatt == null || !gatt.hasBluetoothPermissions()) return;
        if (!isBluetoothAdapterEnabled()) {
            advertisingRetries.set(0);
            clearAdvertisingRetry();
            return;
        }
        long attemptsBeforeStart = advertisingRetries.get();
        if (!gatt.start() && advertisingRetries.get() == attemptsBeforeStart) {
            BridgeLog.info("voble_gatt_start_deferred");
            scheduleAdvertisingRetry(-5);
        }
    }

    private void clearAdvertisingRetry() {
        mainHandler.removeCallbacks(advertisingRetry);
        advertisingRetryPending.set(false);
    }

    private void scheduleAdvertisingRetry(int code) {
        if (destroyed || !isBluetoothAdapterEnabled()) return;
        if (!advertisingRetryPending.compareAndSet(false, true)) return;
        long attempt = advertisingRetries.incrementAndGet();
        // Keep the peripheral recoverable if the adapter reports ON before its
        // advertiser is ready. A fixed capped backoff avoids a hot retry loop
        // while ensuring a later-ready adapter doesn't require reopening iTamas.
        int exponent = (int) Math.min(1L, attempt - 1L);
        long delay = Math.min(1_000L, 400L << exponent);
        BridgeLog.info("voble_gatt_advertising_retry_scheduled attempt=" + attempt
                + " delay_ms=" + delay + " code=" + code);
        mainHandler.postDelayed(advertisingRetry, delay);
    }

    @Override public void onAdvertisingReady() {
        advertisingRetries.set(0);
        clearAdvertisingRetry();
    }

    @Override public void onAdvertisingFailed(int code) {
        if (destroyed) return;
        // Bluetooth callbacks may arrive off the main thread. Serialize retry
        // bookkeeping with the receiver and retry runnable on the main looper.
        Runnable schedule = () -> scheduleAdvertisingRetry(code);
        if (Looper.myLooper() == Looper.getMainLooper()) schedule.run();
        else mainHandler.post(schedule);
    }

    @Override public IBinder onBind(Intent intent) { return null; }

    @Override public void onPairingWrite(String deviceId, byte[] value) {
        long epoch = channel.epoch();
        controlQueue.execute(() -> handlePairing(deviceId, value, epoch));
    }

    private void handlePairing(String deviceId, byte[] value, long epoch) {
        if (destroyed || epoch != channel.epoch()) return;
        try {
            JSONObject request = new JSONObject(new String(value, StandardCharsets.UTF_8));
            String operation = request.optString("op", "");
            BridgeLog.info("voble_pairing op=" + operation);
            JSONObject response = new JSONObject().put("version", 1).put("op", operation);
            String identity = AndroidAgentIdentity.agentID(this);
            if ("begin".equals(operation)) {
                clearPairingCode(this);
                VoBLEPairingManager.Challenge challenge = pairingManager.begin(
                        identity, System.currentTimeMillis());
                response.put("challenge_id", challenge.id())
                        .put("android_identity", identity)
                        .put("android_public", base64(challenge.androidPublicKey()))
                        .put("android_nonce", base64(challenge.androidNonce()))
                        .put("expires_at_ms", challenge.expiresAtMillis());
                byte[] recoveryProof = pairingManager.addressRecoveryProof(challenge);
                if (recoveryProof != null) response.put("address_recovery_proof", base64(recoveryProof));
            } else if ("prepare".equals(operation)) {
                VoBLEPairingManager.PairingMaterial material = pairingManager.preview(
                        request.getString("challenge_id"),
                        decode(request.getString("iphone_public")),
                        decode(request.getString("iphone_nonce")), System.currentTimeMillis());
                response.put("sas", material.sas());
                showPairingCode(material.sas());
            } else if ("confirm".equals(operation)) {
                if (!channel.canAuthenticate(deviceId)) {
                    throw new SecurityException("another central owns VoBLE");
                }
                VoBLEPairingManager.PairingMaterial material;
                if (request.has("reconnect_tag")) {
                    material = pairingManager.confirmReconnect(
                            request.getString("challenge_id"),
                            decode(request.getString("iphone_public")),
                            decode(request.getString("iphone_nonce")),
                            decode(request.getString("reconnect_tag")), System.currentTimeMillis());
                } else {
                    material = pairingManager.confirm(
                            request.getString("challenge_id"),
                            decode(request.getString("iphone_public")),
                            decode(request.getString("iphone_nonce")),
                            request.getString("sas"), System.currentTimeMillis());
                }
                if (!channel.authenticate(deviceId, epoch)) throw new SecurityException("VoBLE connection was retired or owned by another central");
                if (gatt != null) gatt.markAuthenticated(deviceId);
                peerIdentities.put(deviceId, identity);
                // Clear any stale pre-reconnect sessionId/MAC so the reconnected peer's first
                // control envelope cleanly rebinds session (preventing dropped async responses).
                SessionContext priorSession = session;
                if (priorSession != null && !calls.ownsCall(priorSession.callId, priorSession.generation)) {
                    session = null;
                }
                com.itamas.BridgeConnectionState.bluetoothName(request.optString("iphone_device_name", ""));
                diagnostics = new VoBLEDiagnostics.Snapshot(
                        RuntimeMode.agentLabel(this), true, false, "G.711-mu/8000/mono",
                        0, 0, 0, "");
                publishDiagnostics();
                response.put("ready", true).put("sas", material.sas())
                        .put("confirmation_tag", base64(VoBLEPairingManager.confirmationTag(
                                material.pairingKey(), request.getString("challenge_id"))));
                showReadyNotification();
                lastPushedMetrics = "";
                lastPushedCoreMetrics = "";
                forceNextMetricsPush = true;
                scheduleDozeHeartbeatAlarm();
                controlQueue.execute(this::pushLiveMetricsTick);
            } else {
                throw new IllegalArgumentException("unsupported pairing operation");
            }
            gatt.indicatePairing(deviceId, response.toString().getBytes(StandardCharsets.UTF_8));
        } catch (Exception error) {
            String why = error.getMessage();
            String reason = "unknown";
            if ("pairing confirmation failed".equals(why)) reason = "sas_mismatch";
            else if ("peer is already paired; authenticated reconnect required".equals(why)) reason = "already_paired";
            else if ("unknown pairing challenge".equals(why)) reason = "challenge_missing";
            else if ("pairing challenge expired".equals(why)) reason = "challenge_expired";
            else if ("reconnect authentication failed".equals(why)) reason = "reconnect_key_mismatch";
            BridgeLog.info("voble_pairing_failed type=" + error.getClass().getSimpleName() + " reason=" + reason);
            sendPairingError(deviceId, error.getMessage());
        }
    }

    @Override public void onControlWrite(String deviceId, byte[] value) {
        controlQueue.execute(() -> handleControl(deviceId, value));
    }

    private void handleControl(String deviceId, byte[] value) {
        try {
            if (!channel.isReady(deviceId)) throw new SecurityException("peer is not authenticated");
            VoBLEProtocol.ControlEnvelope envelope = VoBLEProtocol.decodeControl(value);
            String identity = peerIdentities.get(deviceId);
            if (identity == null) throw new SecurityException("peer identity is unavailable");
            JSONObject body;
            if (VoBLEPairingManager.isControlGcmPayload(envelope.ciphertext())) {
                byte[] plaintext = pairingManager.decryptControlPayload(
                        identity, envelope.sessionId(), envelope.command(), envelope.callId(),
                        envelope.generation(), envelope.nonce(),
                        envelope.ciphertext(), envelope.authenticationTag());
                body = new JSONObject(new String(plaintext, StandardCharsets.UTF_8));
                long timestamp = body.getLong("timestamp_ms");
                if (!pairingManager.acceptControlReplay(identity, envelope.nonce(), timestamp, System.currentTimeMillis())) {
                    throw new SecurityException("control replay rejected");
                }
            } else {
                body = new JSONObject(new String(envelope.ciphertext(), StandardCharsets.UTF_8));
                long timestamp = body.getLong("timestamp_ms");
                byte[] authenticated = Arrays.copyOf(value, value.length - VoBLEProtocol.AUTH_TAG_LENGTH);
                boolean valid = pairingManager.authenticate(
                        identity, envelope.sessionId(), envelope.callId(), envelope.generation(),
                        envelope.nonce(), timestamp, authenticated,
                        envelope.authenticationTag(), System.currentTimeMillis());
                if (!valid) throw new SecurityException("control authentication failed");
            }
            String requestId = body.getString("request_id");
            String action = normalizeAction(envelope.command());
            BridgeLog.info("voble_control_received command=" + action
                    + " generation=" + envelope.generation()
                    + " request_id=" + com.itamas.DebugRedactor.safeIdentifier(requestId));
            // Always bind session to the live authenticated peer's deviceId and sessionId
            // (which rotate on every BLE reconnect), while preserving any active call's
            // callId/generation on non-call actions.
            boolean nonCallAction = "device_info".equals(action) || "device_metrics".equals(action)
                    || "sms_send".equals(action) || "airplane_set".equals(action)
                    || "network_set".equals(action) || "apn".equals(action) || "data_sim".equals(action)
                    || "hotspot_set".equals(action) || "mobile_data_set".equals(action)
                    || "hotspot_config_get".equals(action) || "hotspot_config_set".equals(action)
                    || "wifi_set".equals(action) || "wifi_scan".equals(action)
                    || "wifi_connect".equals(action) || "wifi_forget".equals(action)
                    || "record_seen".equals(action) || "sms_ack".equals(action) || "sms_refresh".equals(action)
                    || "local_mode_status".equals(action)
                    || "local_mode_set".equals(action) || "history_begin".equals(action)
                    || "history_chunk".equals(action) || "history_end".equals(action)
                    || "ussd".equals(action) || "ussd_reply".equals(action) || "ussd_cancel".equals(action)
                    || "audio_profile".equals(action) || "playback_age".equals(action) || "playback_result".equals(action)
                    || "keep_screen_off_set".equals(action)
                    || "find_phone".equals(action)
                    || "find_phone_stop".equals(action);
            SessionContext previousSession = session;
            if (!nonCallAction || previousSession == null) {
                session = new SessionContext(deviceId, envelope.sessionId(),
                        envelope.callId(), envelope.generation());
            } else if (!previousSession.deviceId.equals(deviceId)
                    || !Arrays.equals(previousSession.sessionId, envelope.sessionId())) {
                session = new SessionContext(deviceId, envelope.sessionId(),
                        previousSession.callId, previousSession.generation);
            }
            if (channel.isReady(deviceId)) {
                flushPendingBleSmsLocked();
            }
            VoBLECallController.Request request = new VoBLECallController.Request(
                    requestId, action, envelope.callId(), body.optString("number", ""),
                    envelope.generation(), body.optString("sim_account", ""));
            if ("history_begin".equals(action) || "history_chunk".equals(action) || "history_end".equals(action)) {
                historyQueue.execute(() -> {
                    VoBLECallController.Result reply;
                    try {
                        reply = VoBLECallController.Result.success(
                                com.itamas.AndroidHistoryExport.execute(this, identity, action, body).toString());
                    } catch (Exception failure) {
                        reply = VoBLECallController.Result.failure("history_failed",
                                failure.getMessage() == null ? "history_failed" : failure.getMessage());
                    }
                    final VoBLECallController.Result response = reply;
                    try {
                        controlQueue.execute(() -> {
                            SessionContext current = session;
                            if (destroyed || !channel.isReady(deviceId) || current == null
                                    || !current.deviceId.equals(deviceId)
                                    || !Arrays.equals(current.sessionId, envelope.sessionId())) return;
                            try {
                                sendControl(deviceId, envelope.sessionId(), envelope.callId(), envelope.generation(),
                                        "response", new JSONObject().put("request_id", requestId)
                                                .put("ok", response.success()).put("code", response.code())
                                                .put("detail", response.detail()));
                            } catch (Exception error) {
                                BridgeLog.error("voble_history_response_failed", error);
                            }
                        });
                    } catch (java.util.concurrent.RejectedExecutionException ignored) {
                        // The service was destroyed while the snapshot worker finished.
                    }
                });
                return;
            }
            VoBLECallController.Result result;
            boolean revokeAfterResponse = false;
            if ("airplane_set".equals(action) || "network_set".equals(action) || "apn".equals(action)
                    || "ussd".equals(action) || "hotspot_set".equals(action) || "mobile_data_set".equals(action)
                    || "hotspot_config_get".equals(action) || "hotspot_config_set".equals(action)
                    || "wifi_set".equals(action) || "wifi_scan".equals(action)
                    || "wifi_connect".equals(action) || "wifi_forget".equals(action)
                    || "ussd_reply".equals(action) || "ussd_cancel".equals(action)
                    || "data_sim".equals(action)) {
                networkQueue.execute(() -> {
                    PowerManager.WakeLock wl = acquireShortWakeLock("iTamas:NetworkAction", 25_000L);
                    VoBLECallController.Result reply;
                    try {
                        reply = executeAsyncNetworkAction(action, body);
                    } catch (Throwable fatal) {
                        BridgeLog.error("voble_network_action_crashed command=" + action, fatal);
                        reply = VoBLECallController.Result.failure("network_error",
                                fatal.getMessage() == null ? fatal.getClass().getSimpleName() : fatal.getMessage());
                    } finally {
                        releaseWakeLock(wl);
                    }
                    final VoBLECallController.Result finalReply = reply;
                    BridgeLog.info("voble_control_result command=" + action + " generation=" + envelope.generation()
                            + " success=" + finalReply.success() + " code=" + finalReply.code());
                    try {
                        controlQueue.execute(() -> {
                            SessionContext current = session;
                            if (destroyed || !channel.isReady(deviceId) || current == null
                                    || !current.deviceId.equals(deviceId)
                                    || !Arrays.equals(current.sessionId, envelope.sessionId())) {
                                BridgeLog.info("voble_network_response_skipped command=" + action
                                        + " ready=" + channel.isReady(deviceId)
                                        + " session_present=" + (current != null));
                                return;
                            }
                            try {
                                sendControl(deviceId, envelope.sessionId(), envelope.callId(), envelope.generation(),
                                        "response", new JSONObject().put("request_id", requestId)
                                                .put("ok", finalReply.success()).put("code", finalReply.code())
                                                .put("detail", finalReply.detail()));
                            } catch (Exception error) {
                                BridgeLog.error("voble_network_response_failed", error);
                                try {
                                    String safeDetail = finalReply.detail() == null ? "" : finalReply.detail();
                                    if (safeDetail.length() > 300) safeDetail = safeDetail.substring(0, 300);
                                    sendControl(deviceId, envelope.sessionId(), envelope.callId(), envelope.generation(),
                                            "response", new JSONObject().put("request_id", requestId)
                                                    .put("ok", false).put("code", "response_too_large")
                                                    .put("detail", safeDetail));
                                } catch (Exception ignored) { }
                            }
                            if (finalReply.success() && !"apn".equals(action) && !"ussd".equals(action)
                                    && !"ussd_reply".equals(action) && !"ussd_cancel".equals(action)
                                    && !"hotspot_config_get".equals(action) && !"hotspot_config_set".equals(action)
                                    && !"wifi_scan".equals(action)) {
                                triggerUserActionMetricsPush();
                            }
                        });
                    } catch (java.util.concurrent.RejectedExecutionException ignored) { }
                });
                return;
            }
            if ("local_mode_status".equals(action) || "local_mode_set".equals(action)) {
                PureLocalModeRuntime runtime = PureLocalModeRuntime.get(this);
                PureLocalModeCoordinator.Status status = "local_mode_status".equals(action)
                        ? runtime.status() : runtime.apply(PureLocalModeWire.command(body), "ble:" + identity);
                result = VoBLECallController.Result.success(PureLocalModeWire.status(status).toString());
            } else if ("keep_screen_off_set".equals(action)) {
                boolean enabled = body.optBoolean("enabled", false);
                com.itamas.AppConfig.setKeepScreenOffInCalls(this, enabled);
                triggerUserActionMetricsPush();
                result = VoBLECallController.Result.success("ok");
            } else if ("find_phone".equals(action)) {
                String res = startFindPhoneAlert(this);
                result = "in_call".equals(res)
                        ? VoBLECallController.Result.failure("in_call", "A call is currently active")
                        : VoBLECallController.Result.success(res);
            } else if ("find_phone_stop".equals(action)) {
                stopFindPhoneAlert(this);
                result = VoBLECallController.Result.success("stopped");
            } else if ("record_seen".equals(action)) {
                try {
                    boolean sms = body.getBoolean("sms");
                    long stamp = body.getLong("time");
                    String number = body.getString("number");
                    android.net.Uri uri = sms ? android.provider.Telephony.Sms.CONTENT_URI : android.provider.CallLog.Calls.CONTENT_URI;
                    String where = sms ? "type=1 AND address=? AND body=? AND date BETWEEN ? AND ?" : "number=? AND type=3 AND date BETWEEN ? AND ?";
                    String low = Long.toString(stamp - 5000), high = Long.toString(stamp + 5000);
                    String[] args = sms ? new String[]{number, body.getString("text"), low, high} : new String[]{number, low, high};
                    try (android.database.Cursor cursor = getContentResolver().query(uri, new String[]{"_id"}, where, args, null)) {
                        if (cursor == null || cursor.getCount() != 1 || !cursor.moveToFirst()) throw new IllegalStateException("No unique matching record");
                        android.content.ContentValues values = new android.content.ContentValues();
                        values.put(sms ? "read" : "is_read", 1);
                        values.put(sms ? "seen" : "new", sms ? 1 : 0);
                        if (getContentResolver().update(uri, values, "_id=? AND " + where,
                                appendArgs(Long.toString(cursor.getLong(0)), args)) != 1) throw new IllegalStateException("Update unavailable");
                    }
                    result = VoBLECallController.Result.success("ok");
                } catch (Exception unavailable) {
                    result = VoBLECallController.Result.failure("update_unavailable",
                            "Android could not mark this record as read");
                }
            } else if ("sms_ack".equals(action)) {
                String deliveryId = body.optString("number", body.optString("delivery_id", ""));
                if (!deliveryId.isEmpty()) {
                    removeBleSmsOutbox(this, deliveryId);
                    BridgeLog.info("voble_sms_acked delivery_id=" + com.itamas.DebugRedactor.safeIdentifier(deliveryId));
                }
                result = VoBLECallController.Result.success("acked");
            } else if ("sms_refresh".equals(action)) {
                networkQueue.execute(() -> com.itamas.SMSInboxScanner.scanAfterInboxChange(VoBLEGatewayService.this));
                if (channel.isReady(deviceId)) {
                    flushPendingBleSmsLocked();
                }
                result = VoBLECallController.Result.success("ok");
            } else if ("sms_send".equals(action)) {
                String sent = SMSCommandExecutor.sendFromVoBLE(
                        this, requestId, body.optString("number", ""),
                        body.optString("message", ""), body.optString("sim_account", ""));
                result = sent.startsWith("ok:")
                        ? VoBLECallController.Result.success(sent.substring(3))
                        : VoBLECallController.Result.failure("sms_failed",
                                sent.startsWith("error:") ? sent.substring(6) : sent);
            } else if ("ping".equals(action)) {
                result = calls.executeOnce(request, true,
                        ignored -> VoBLECallController.Result.success("ready"));
            } else if ("device_info".equals(action) && body.optBoolean("generation_only_v1", false)) {
                replayRingingCalls();
                result = VoBLECallController.Result.success(new JSONObject()
                        .put("agent_id", AndroidAgentIdentity.agentID(this))
                        .put("device_name", AndroidAgentIdentity.deviceName(this))
                        .put("call_generation", calls.currentGeneration()).toString());
            } else if ("device_info".equals(action)) {
                // A reconnect can miss the original Telecom ring event. Re-publish only
                // currently ringing calls over this authenticated control session.
                // Keep their existing BLE generation; never issue a Telecom command.
                replayRingingCalls();
                JSONObject battery = com.itamas.AndroidBatteryStatus.snapshot(this);
                BridgeLog.info("voble_battery_sample present=" + (battery != null)
                        + " percent=" + (battery == null ? -1 : battery.optInt("percent", -1)));
                Object hotspotState = JSONObject.NULL;
                try { hotspotState = com.itamas.ItamasBridgeManager.isHotspotEnabled(this); }
                catch (Exception ignored) { }
                org.json.JSONArray radioSlots = liveRadioSlots();
                warmApnCacheIfInteractive(radioSlots);
                result = VoBLECallController.Result.success(new JSONObject()
                        .put("battery", battery)
                        .put("airplane_mode", airplaneMode())
                        .put("hotspot_enabled", hotspotState)
                        .put("mobile_data_enabled", com.itamas.ItamasBridgeManager.isMobileDataEnabled(this))
                        .put("wifi_enabled", com.itamas.ItamasBridgeManager.isWifiEnabled(this))
                        .put("wifi_ssid", com.itamas.ItamasBridgeManager.connectedWifiSsid(this))
                        .put("keep_screen_off_in_calls", com.itamas.AppConfig.keepScreenOffInCalls(this))
                        .put("agent_id", AndroidAgentIdentity.agentID(this))
                        .put("device_name", AndroidAgentIdentity.deviceName(this))
                        .put("agent_kind", RuntimeMode.isStandalone(this) ? "standalone" : "avf")
                        .put("call_generation", calls.currentGeneration())
                        .put("phone_number", AndroidAgentIdentity.phoneNumber(this))
                        .put("sim_slots", SimSlotJson.slots(this))
                        .put("radio_slots", radioSlots).toString());
            } else if ("device_metrics".equals(action)) {
                JSONObject battery = com.itamas.AndroidBatteryStatus.snapshot(this);
                Object hotspotState = JSONObject.NULL;
                try { hotspotState = com.itamas.ItamasBridgeManager.isHotspotEnabled(this); }
                catch (Exception ignored) { }
                result = VoBLECallController.Result.success(new JSONObject()
                        .put("agent_id", AndroidAgentIdentity.agentID(this))
                        .put("device_name", AndroidAgentIdentity.deviceName(this))
                        .put("agent_kind", RuntimeMode.isStandalone(this) ? "standalone" : "avf")
                        .put("battery", battery)
                        .put("airplane_mode", airplaneMode())
                        .put("hotspot_enabled", hotspotState)
                        .put("mobile_data_enabled", com.itamas.ItamasBridgeManager.isMobileDataEnabled(this))
                        .put("wifi_enabled", com.itamas.ItamasBridgeManager.isWifiEnabled(this))
                        .put("wifi_ssid", com.itamas.ItamasBridgeManager.connectedWifiSsid(this))
                        .put("keep_screen_off_in_calls", com.itamas.AppConfig.keepScreenOffInCalls(this))
                        .put("radio_slots", liveRadioSlots()).toString());
            } else if ("start_media".equals(action) || "start_early_media".equals(action)) {
                callMediaExecutor.execute(() -> {
                    VoBLECallController.Result mediaReply = calls.executeMediaOnce(request, true,
                            ignored -> startMedia(deviceId, identity, envelope, body));
                    BridgeLog.info("voble_control_result command=" + action + " generation=" + envelope.generation()
                            + " success=" + mediaReply.success() + " code=" + mediaReply.code());
                    sendAsyncControlResponse(deviceId, envelope, requestId, mediaReply);
                });
                return;
            } else if ("stop_media".equals(action)) {
                callMediaExecutor.execute(() -> {
                    VoBLECallController.Result stopReply = calls.executeMediaOnce(request, true, ignored -> {
                        if (!calls.ownsCall(envelope.callId(), envelope.generation())) {
                            return VoBLECallController.Result.failure("call_mismatch");
                        }
                        stopMedia(envelope.callId(), envelope.generation());
                        return VoBLECallController.Result.success("stopped");
                    });
                    BridgeLog.info("voble_control_result command=" + action + " generation=" + envelope.generation()
                            + " success=" + stopReply.success() + " code=" + stopReply.code());
                    sendAsyncControlResponse(deviceId, envelope, requestId, stopReply);
                });
                return;
            } else if ("playback_age".equals(action) || "playback_result".equals(action)) {
                VoBLEMediaSession active = media;
                VoBLEMediaSession.Identity id = mediaIdentity;
                SessionContext peer = session;
                long age = -1;
                if (active != null && id != null && peer != null && active.ready() && !active.receiveOnly()
                        && deviceId.equals(peer.deviceId) && Arrays.equals(peer.sessionId, envelope.sessionId())
                        && id.callId().equals(envelope.callId()) && id.generation() == envelope.generation()
                        && active.matches(id) && active == media && id == mediaIdentity) {
                    age = active.frameAgeMs(body.optLong("sequence", -1));
                }
                if (age < 0) {
                    result = VoBLECallController.Result.failure("frame_expired");
                } else if ("playback_result".equals(action)) {
                    int elapsed = body.optInt("elapsed", -1);
                    if (elapsed > 0 && elapsed <= age + 2 && elapsed <= 5000) {
                        active.confirmPlayback(age,elapsed);
                        com.itamas.AutomaticCallRoute.receipt(id.callId(), elapsed);
                    }
                    result = VoBLECallController.Result.success("ok");
                } else {
                    String rom = Integer.toHexString(android.os.Build.FINGERPRINT.hashCode());
                    result = VoBLECallController.Result.success(age + "," + rom + (active.probing()?",test":""));
                }
            } else if ("audio_profile".equals(action)) {
                boolean hfp = body != null && body.optBoolean("bluetooth_hfp", false);
                VoBLEMediaSession active = media;
                VoBLEMediaSession.Identity activeId = mediaIdentity;
                if (active != null && activeId != null && !active.receiveOnly()
                        && activeId.callId().equals(envelope.callId())
                        && activeId.generation() == envelope.generation()) {
                    active.setHfpCoexistenceMode(hfp);
                    com.itamas.iTamasInCallService.relockIncomingOutput(envelope.callId());
                    BridgeLog.info("voble_audio_profile_updated hfp=" + hfp
                            + " generation=" + envelope.generation());
                    result = VoBLECallController.Result.success(hfp ? "hfp_adpcm_40ms" : "g711_20ms");
                } else {
                    result = VoBLECallController.Result.success("ignored");
                }
            } else if ("unpair".equals(action)) {
                result = VoBLECallController.Result.success("unpaired");
                revokeAfterResponse = true;
            } else {
                if ("answer".equals(action) || "dial".equals(action)) {
                    acquireCallWakeLock();
                }
                if ("dial".equals(action) && calls.releaseOrphanedCallIfIdle(
                        CallRepository.callIDs().isEmpty(), System.currentTimeMillis())) {
                    BridgeLog.info("voble_released_orphaned_call_before_dial");
                }
                telecomQueue.execute(() -> {
                    VoBLECallController.Result callReply = calls.execute(request, true);
                    BridgeLog.info("voble_control_result command=" + action + " generation=" + envelope.generation()
                            + " success=" + callReply.success() + " code=" + callReply.code());
                    sendAsyncControlResponse(deviceId, envelope, requestId, callReply);
                });
                if ("answer".equals(action) || "dial".equals(action)) {
                    // Only probe/warm port 17580 if not already verified warm during ringing/dialing
                    // within the last 12s — avoids a competing TCP probe racing with startMedia!
                    long nowWarm = android.os.SystemClock.elapsedRealtime();
                    if (media == null && (nowWarm - lastAudioBridgeWarmAtMs) > 12_000L) {
                        networkQueue.execute(() -> {
                            try {
                                if (com.itamas.ItamasBridgeManager.ensureAudioBridgeReady(VoBLEGatewayService.this)) {
                                    lastAudioBridgeWarmAtMs = android.os.SystemClock.elapsedRealtime();
                                }
                            } catch (Throwable ignored) { }
                        });
                    }
                }
                return;
            }
            BridgeLog.info("voble_control_result command=" + action + " generation=" + envelope.generation()
                    + " success=" + result.success() + " code=" + result.code());
            try {
                sendControl(deviceId, envelope.sessionId(), envelope.callId(), envelope.generation(),
                        "response", new JSONObject().put("request_id", requestId)
                                .put("ok", result.success()).put("code", result.code())
                                .put("detail", result.detail()));
            } catch (Exception error) {
                BridgeLog.info("voble_control_response_failed type="
                        + error.getClass().getSimpleName()
                        + " detail=" + com.itamas.DebugRedactor.sanitize(
                                error.getMessage() == null ? "none" : error.getMessage()));
                throw error;
            }
            if (revokeAfterResponse && result.success()) revokeAuthenticatedPeer(deviceId, identity);
        } catch (Exception error) {
            BridgeLog.info("voble_control_rejected reason="
                    + (error instanceof SecurityException ? "authentication_failed" : "invalid_request")
                    + " type=" + error.getClass().getSimpleName()
                    + " detail=" + com.itamas.DebugRedactor.sanitize(
                            error.getMessage() == null ? "none" : error.getMessage()));
            sendPlainControlError(deviceId, error instanceof SecurityException
                    ? "authentication_failed" : "invalid_request");
        }
    }

    @Override public void onAudioWrite(String deviceId, byte[] value) {
        mediaQueue.execute(() -> {
            VoBLEMediaSession active = media;
            VoBLEMediaSession.Identity identity = mediaIdentity;
            if (!channel.owns(deviceId) || active == null || identity == null
                    || !active.onUplinkFragment(identity, value)) {
                BridgeLog.info("voble_audio_rejected_unowned_or_stale");
            }
        });
    }

    @Override public void onDisconnected(String deviceId) {
        if (destroyed) return;
        try { controlQueue.execute(() -> {
            if (channel.isReady(deviceId)) return;
            BridgeLog.info("voble_peer_disconnected");
            if (!channel.hasReadyOwner()) com.itamas.BridgeNotification.refreshPinnedWidgetForced(this);
            peerIdentities.remove(deviceId);
            com.itamas.BridgeConnectionState.bluetoothName("");
            SessionContext value = session;
            if (value != null && value.deviceId.equals(deviceId)) {
                releaseOutgoingControlOwner();
                RemoteAudioSessionRegistry.remoteOwnerLost(value.callId);
                session = null;
                cancelDozeHeartbeatAlarm();
                stopMedia("", 0);
            }
            clearPairingCode(this);
            diagnostics = VoBLEDiagnostics.idle(RuntimeMode.agentLabel(this));
            publishDiagnostics();
            com.itamas.BridgeNotification.refreshPinnedWidgetForced(this);
        }); } catch (java.util.concurrent.RejectedExecutionException error) {
            // close() also retires peers during onDestroy, after queues shut down.
            if (!destroyed) throw error;
        }
    }

    private void replayRingingCalls() {
        for (String callId : CallRepository.callIDs()) {
            if (CallRepository.state(callId) == android.telecom.Call.STATE_RINGING) {
                publishCallState(callId, "incoming", "incoming", CallRepository.number(callId),
                        CallRepository.slotIndex(this, callId));
            }
        }
    }

    private void publishCallState(String callId, String direction, String state, String number, int slotIndex) {
        publishCallState(callId, direction, state, number, slotIndex, -1, "");
    }

    private void publishCallState(String callId, String direction, String state, String number, int slotIndex,
                                  int disconnectCode, String disconnectReason) {
        // An empty Telecom ID is not an authoritative call identity. Publishing
        // generation 0 makes iOS reducers ignore the event and previously let an
        // empty session look like a pending outgoing owner.
        if (callId == null || callId.isBlank()) return;
        Long generation = callGenerations.get(callId);
        if (generation == null && !"ended".equals(state)
                && CallRepository.state(callId) == -1) return;
        if (generation == null && !"ended".equals(state)) {
            long acceptedDial = calls.pendingDialGeneration();
            boolean ownsPendingOutgoing = "outgoing".equals(direction) && acceptedDial > 0L;
            if (ownsPendingOutgoing && !CallRepository.isLocallyOwnedOnAndroid(callId)) {
                // `dial` starts with an iOS provisional ID. Android's first
                // Telecom event authoritatively replaces the ID, not the
                // generation; advancing both strands iOS on the old call.
                generation = acceptedDial;
                CallRepository.markRemoteOwned(callId);
                synchronized (mediaLifecycleLock) {
                    if (!destroyed) {
                        outgoingOwnedCallId = callId;
                        RemoteAudioSessionRegistry.ownCall(outgoingControlOwner, callId);
                        RemoteAudioSessionRegistry.setVoBLE(true);
                    }
                }
            } else {
                long candidate = generations.incrementAndGet();
                generation = Math.max(candidate, calls.currentGeneration() + 1);
            }
            generations.accumulateAndGet(generation, Math::max);
            callGenerations.put(callId, generation);
        }
        if (generation == null) return;
        boolean localAnswer = Build.VERSION.SDK_INT >= 33 && "incoming".equals(direction)
                && CallRepository.isLocallyOwnedOnAndroid(callId)
                && ("active".equals(state) || "held".equals(state));
        if (localAnswer) {
            if (!localEndedNotifiedToPhone.add(callId)) return;
            state = "ended";
        }
        boolean terminal = calls.observeCall(callId, generation, state);
        if (terminal && callId.equals(outgoingOwnedCallId)) {
            releaseOutgoingControlOwner();
        }
        VoBLEMediaSession earlySession = media;
        if (earlySession != null && earlySession.receiveOnly() && !"dialing".equals(state)) {
            stopMedia(callId, generation);
        }
        synchronized (mediaLifecycleLock) {
            VoBLEMediaSession current = media;
            if (!destroyed && !terminal && current != null && mediaIdentity != null
                    && mediaIdentity.generation() == generation && calls.ownsCall(callId, generation)) {
                synchronized (current) {
                    // A queued Telecom event must not re-register an owner after the
                    // PCM failure callback has already released it but before cleanup.
                    if (current.ready()) RemoteAudioSessionRegistry.ownCall(current, callId);
                }
            }
        }
        if ("ended".equals(state) && !terminal) {
            if (!callGenerations.remove(callId, generation)) return;
            if (localEndedNotifiedToPhone.remove(callId)) return;
            // Deliver the older call's terminal event even when call waiting
            // has advanced the control generation. Never stop the newer media.
            if (callId.equals(outgoingOwnedCallId)) releaseOutgoingControlOwner();
            stopMedia(callId, generation);
            if (callId.equals(remoteRelayCallId)) stopRemoteRelayMedia();
            com.itamas.RemoteRelayBridge.onCallEnded(this, callId);
            if (CallRepository.callIDs().isEmpty()) releaseCallWakeLock();
        }
        if (!localAnswer && CallRepository.isLocallyOwnedOnAndroid(callId)) {
            if ("outgoing".equals(direction)) {
                if (terminal) {
                    callGenerations.remove(callId);
                    localEndedNotifiedToPhone.remove(callId);
                }
                return;
            }
            if ("active".equals(state) || "held".equals(state)) {
                if (!localEndedNotifiedToPhone.add(callId)) return;
                state = "ended";
            } else if ("ended".equals(state)) {
                boolean alreadySent = !localEndedNotifiedToPhone.remove(callId);
                callGenerations.remove(callId);
                if (alreadySent) return;
            }
        }
        JSONObject callBody = null;
        try {
            callBody = new JSONObject().put("direction", direction).put("state", state)
                    .put("number", number == null ? "" : number).put("slot_index", slotIndex);
            if ("outgoing".equals(direction)) {
                String dialRequest = calls.dialRequestFor(callId, generation);
                if (!dialRequest.isEmpty()) callBody.put("dial_request_id", dialRequest);
            }
            if ("ended".equals(state)) {
                if (disconnectCode >= 0) callBody.put("disconnect_code", disconnectCode);
                if (disconnectReason != null && !disconnectReason.isEmpty()) {
                    callBody.put("disconnect_reason", disconnectReason);
                }
            }
        } catch (Exception ignored) { }
        if (callBody != null) {
            com.itamas.RemoteRelayBridge.onTelecomCallEvent(this, callId, direction, state);
            RemoteRelayClient.get(this).publishEvent("call_state", callId, generation, callBody);
        }
        SessionContext target = session;
        if ("incoming".equals(state) || "ringing".equals(state) || "dialing".equals(state) || "active".equals(state)) {
            acquireCallWakeLock();
        }
        if ("incoming".equals(state) || "ringing".equals(state) || "dialing".equals(state)) {
            final boolean shouldFullPrewarmA11 = "dialing".equals(state);
            final boolean shouldLightPrewarmA11 = !shouldFullPrewarmA11;
            // Wake & verify PhoneAudioBridge (port 17580) during incoming/ringing/dialing so answering
            // never hits Doze slowdown or ConnectException even after hours of screen-off idle!
            networkQueue.execute(() -> {
                try {
                    if (com.itamas.ItamasBridgeManager.ensureAudioBridgeReady(VoBLEGatewayService.this)) {
                        lastAudioBridgeWarmAtMs = android.os.SystemClock.elapsedRealtime();
                    }
                } catch (Throwable ignored) { }
                if (shouldFullPrewarmA11) sendAndroid11PrewarmSignal(true);
                else if (shouldLightPrewarmA11) sendAndroid11LightPrewarmSignal();
            });
        }
        if (target != null && channel.isReady(target.deviceId) && callBody != null) {
            // Pre-start full-duplex VoBLE media BEFORE/IN PARALLEL WITH `call_state=active`!
            if ("active".equals(state)
                    && !CallRepository.isLocallyOwnedOnAndroid(callId)
                    && callId.equals(outgoingOwnedCallId)
                    && calls.ownsCall(callId, generation)
                    && !remoteRelayMediaRunning
                    && !com.itamas.RemoteRelayBridge.isMediaRunning()) {
                String peerIdentity = peerIdentities.get(target.deviceId);
                if (peerIdentity != null) {
                    prestartFullDuplexMediaAsync(target.deviceId, peerIdentity, target.sessionId, callId, generation);
                }
            }
            try {
                BridgeLog.info("voble_call_state state=" + state + " generation=" + generation);
                sendControl(target.deviceId, target.sessionId, callId, generation, "call_state", callBody);
            } catch (Exception error) {
                BridgeLog.error("voble_call_state_failed", error);
            }
            if ("incoming".equals(state)) {
                final String repeatDeviceId = target.deviceId;
                final byte[] repeatSessionId = target.sessionId;
                final long repeatGeneration = generation;
                final JSONObject repeatBody = callBody;
                long[] repeatDelaysMs = {1_500L, 4_000L};
                for (long delayMs : repeatDelaysMs) {
                    mainHandler.postDelayed(() -> {
                        if (destroyed || CallRepository.state(callId) != android.telecom.Call.STATE_RINGING) return;
                        if (CallRepository.isRemoteOwned(callId) || CallRepository.isLocallyOwnedOnAndroid(callId)) return;
                        SessionContext live = session;
                        if (live == null || !repeatDeviceId.equals(live.deviceId)
                                || !Arrays.equals(repeatSessionId, live.sessionId)
                                || !channel.isReady(live.deviceId)) return;
                        try {
                            BridgeLog.info("voble_call_state_incoming_repeat generation=" + repeatGeneration);
                            sendControl(live.deviceId, live.sessionId, callId, repeatGeneration, "call_state", repeatBody);
                        } catch (Exception ignored) { }
                    }, delayMs);
                }
            }
        } else if ("incoming".equals(state) && gatt != null && isBluetoothAdapterEnabled()
                && com.itamas.BridgeConnectionState.allowed(this, false)) {
            // Peer is currently disconnected/backgrounded: immediately ensure high-power BLE
            // advertising is active so iOS CBConnectPeripheralOptionEnableAutoReconnect wakes
            // the iPhone app and replayRingingCalls() delivers the call before it is missed!
            mainHandler.post(() -> {
                if (!destroyed && gatt != null && isBluetoothAdapterEnabled()) {
                    if (!gatt.ensureAdvertisingAlive(true)) {
                        startAdvertisingWithRetry();
                    }
                }
            });
        }
        if (terminal && !localAnswer) callGenerations.remove(callId);
        if (terminal) {
            stopMedia(callId, generation);
            sendAndroid11PrewarmSignal(false);
        }
        if (terminal && callId.equals(remoteRelayCallId)) stopRemoteRelayMedia();
        if (terminal) {
            vobleMediaRecoverCount.set(0);
            remoteMediaRecoverCount.set(0);
            earlyMediaIoFailures.set(0);
            earlyMediaFailCallId = "";
            if (CallRepository.callIDs().isEmpty()) releaseCallWakeLock();
            com.itamas.RemoteRelayBridge.onCallEnded(this, callId);
            // Audio has priority during calls. Immediately refresh SIM bars after teardown.
            triggerUserActionMetricsPush();
        }
    }

    private void pushLiveMetricsTick() {
        if (destroyed) return;
        SessionContext target = session;
        boolean bleReady = target != null && channel.isReady(target.deviceId);
        boolean relayReady = RemoteRelayClient.get(this).isPartnerOnline();
        if (!bleReady && !relayReady) return;
        if (!CallRepository.firstId().isEmpty() || media != null) return;
        PowerManager.WakeLock wl = acquireShortWakeLock("iTamas:MetricsPush", 2_500L);
        try {
            JSONObject battery = com.itamas.AndroidBatteryStatus.snapshot(this);
            Object hotspotState = JSONObject.NULL;
            try { hotspotState = com.itamas.ItamasBridgeManager.isHotspotEnabled(this); }
            catch (Exception ignored) { }
            JSONObject metrics = new JSONObject()
                    .put("agent_id", AndroidAgentIdentity.agentID(this))
                    .put("device_name", AndroidAgentIdentity.deviceName(this))
                    .put("agent_kind", RuntimeMode.isStandalone(this) ? "standalone" : "avf")
                    .put("battery", battery)
                    .put("airplane_mode", airplaneMode())
                    .put("hotspot_enabled", hotspotState)
                    .put("mobile_data_enabled", com.itamas.ItamasBridgeManager.isMobileDataEnabled(this))
                    .put("wifi_enabled", com.itamas.ItamasBridgeManager.isWifiEnabled(this))
                    .put("wifi_ssid", com.itamas.ItamasBridgeManager.connectedWifiSsid(this))
                    .put("keep_screen_off_in_calls", com.itamas.AppConfig.keepScreenOffInCalls(this))
                    .put("radio_slots", liveRadioSlots());
            String coreFingerprint = metricsFingerprint(metrics, battery, false);
            String fullFingerprint = metricsFingerprint(metrics, battery, true);
            long now = android.os.SystemClock.elapsedRealtime();
            boolean forced = forceNextMetricsPush;
            boolean criticalChanged = forced
                    || lastPushedMetrics.isEmpty()
                    || !coreFingerprint.equals(lastPushedCoreMetrics);
            boolean signalChanged = !fullFingerprint.equals(lastPushedMetrics);
            if (!criticalChanged) {
                if (!signalChanged) {
                    // Tier 2 (Idle Heartbeat): 25s leash beat when nothing changed.
                    if (now - lastPushedMetricsAt < 25_000L) return;
                } else {
                    // Tier 1 (Signal bars / normal delta): trailing-edge 1.5s coalescer!
                    // Fast (~1.5s) accurate bars on iOS, zero storm during rapid 3<->4 flicker.
                    long elapsedSincePush = now - lastPushedMetricsAt;
                    if (elapsedSincePush < 1_500L) {
                        if (coalescedSignalPending.compareAndSet(false, true)) {
                            mainHandler.postDelayed(coalescedSignalPush, Math.max(250L, 1_500L - elapsedSincePush));
                        }
                        return;
                    }
                }
            }
            if (coalescedSignalPending.getAndSet(false)) {
                mainHandler.removeCallbacks(coalescedSignalPush);
            }
            // Do not suppress a failed enqueue as an unchanged heartbeat for 25s.
            // Retain the last confirmed enqueue and retry on the existing scheduler.
            forceNextMetricsPush = false;
            boolean queued = !bleReady;
            if (bleReady) {
                try {
                    queued = sendControl(target.deviceId, target.sessionId, "", 0, "metrics_update", metrics);
                } catch (Exception ignored) { queued = false; }
            }
            if (queued) {
                lastPushedCoreMetrics = coreFingerprint;
                lastPushedMetrics = fullFingerprint;
                lastPushedMetricsAt = now;
                if (bleReady) scheduleDozeHeartbeatAlarm();
            } else {
                forceNextMetricsPush = true;
            }
            if (relayReady) {
                RemoteRelayClient.get(this).publishEvent("metrics_update", "", 0, metrics);
            }
        } catch (Exception ignored) {
        } finally {
            releaseWakeLock(wl);
        }
    }

    /**
     * Build a stable comparison key that excludes volatile timestamps and raw dBm jitter
     * so Android never floods iOS BLE background wake quota with noisy radio telemetry.
     */
    private static String metricsFingerprint(JSONObject metrics, JSONObject battery, boolean includeSignalBars) {
        StringBuilder sb = new StringBuilder(128);
        sb.append(metrics.optString("device_name", "")).append('|');
        sb.append(metrics.optBoolean("airplane_mode", false)).append('|');
        sb.append(metrics.opt("hotspot_enabled")).append('|');
        sb.append(metrics.optBoolean("mobile_data_enabled", false)).append('|');
        sb.append(metrics.optBoolean("wifi_enabled", false)).append(':').append(metrics.optString("wifi_ssid", "")).append('|');
        sb.append(metrics.optBoolean("keep_screen_off_in_calls", false)).append('|');
        if (battery != null) {
            sb.append(battery.optInt("percent", -1)).append(':').append(battery.optBoolean("charging", false));
        }
        sb.append('|');
        org.json.JSONArray slots = metrics.optJSONArray("radio_slots");
        if (slots != null) {
            for (int i = 0; i < slots.length(); i++) {
                JSONObject s = slots.optJSONObject(i);
                if (s == null) continue;
                int level = s.optInt("signal_level", -1);
                boolean hasSignal = level > 0 && s.optBoolean("in_service", true);
                sb.append(s.optInt("slot_index", i)).append(',')
                  .append(s.optString("carrier_name", "")).append(',')
                  .append(s.optBoolean("in_service", true)).append(',')
                  .append(s.optString("service_state", "")).append(',')
                  // Tier 0 critical: crossing No Service (0 bars) <-> In Service (>0 bars) pushes INSTANTLY!
                  .append(hasSignal).append(',');
                if (includeSignalBars) {
                    sb.append(level).append(',');
                }
                sb.append(s.optString("network_mode", "")).append(',')
                  .append(s.optBoolean("default_data", false)).append(';');
            }
        }
        return sb.toString();
    }

    private void notifyPeerDisconnectingBeforeClose() {
        SessionContext target = session;
        if (target == null || !channel.owns(target.deviceId)) return;
        try {
            boolean queued = sendControl(target.deviceId, target.sessionId, "", 0,
                    "peer_disconnecting", new JSONObject());
            BridgeLog.info("voble_peer_disconnecting_queued=" + queued);
        } catch (Exception error) {
            BridgeLog.info("voble_peer_disconnecting_failed");
        }
    }

    private void triggerUserActionMetricsPush() {
        forceNextMetricsPush = true;
        triggerInstantMetricsPush();
    }

    private void triggerInstantMetricsPush() {
        if (destroyed) return;
        if (!instantMetricsPending.compareAndSet(false, true)) return;
        mainHandler.postDelayed(debouncedMetricsPush, 120L);
    }

    private void registerInstantMetricsObservers() {
        try {
            IntentFilter filter = new IntentFilter();
            filter.addAction(Intent.ACTION_BATTERY_CHANGED);
            filter.addAction(Intent.ACTION_POWER_CONNECTED);
            filter.addAction(Intent.ACTION_POWER_DISCONNECTED);
            filter.addAction(Intent.ACTION_AIRPLANE_MODE_CHANGED);
            filter.addAction("android.net.wifi.WIFI_AP_STATE_CHANGED");
            filter.addAction("android.net.conn.CONNECTIVITY_CHANGE");
            filter.addAction("android.intent.action.ACTION_DEFAULT_DATA_SUBSCRIPTION_CHANGED");
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(metricsEventReceiver, filter, Context.RECEIVER_EXPORTED);
            } else {
                registerReceiver(metricsEventReceiver, filter);
            }
        } catch (RuntimeException ignored) { }

        if (Build.VERSION.SDK_INT >= 31) {
            try {
                android.telephony.SubscriptionManager sm = getSystemService(android.telephony.SubscriptionManager.class);
                android.telephony.TelephonyManager baseTm = getSystemService(android.telephony.TelephonyManager.class);
                if (sm != null && baseTm != null) {
                    java.util.List<android.telephony.SubscriptionInfo> active = sm.getActiveSubscriptionInfoList();
                    if (active != null) {
                        for (android.telephony.SubscriptionInfo info : active) {
                            int subId = info.getSubscriptionId();
                            android.telephony.TelephonyManager scoped = baseTm.createForSubscriptionId(subId);
                            SignalAndStateCallback cb = new SignalAndStateCallback(subId);
                            scoped.registerTelephonyCallback(getMainExecutor(), cb);
                            telephonyCallbacks.add(new android.util.Pair<>(scoped, cb));
                        }
                    }
                }
            } catch (RuntimeException ignored) { }
        }
    }

    private void unregisterInstantMetricsObservers() {
        mainHandler.removeCallbacks(debouncedMetricsPush);
        instantMetricsPending.set(false);
        mainHandler.removeCallbacks(coalescedSignalPush);
        coalescedSignalPending.set(false);
        try { unregisterReceiver(metricsEventReceiver); } catch (RuntimeException ignored) { }
        if (Build.VERSION.SDK_INT >= 31) {
            for (android.util.Pair<android.telephony.TelephonyManager, Object> pair : telephonyCallbacks) {
                try {
                    pair.first.unregisterTelephonyCallback((android.telephony.TelephonyCallback) pair.second);
                } catch (RuntimeException ignored) { }
            }
            telephonyCallbacks.clear();
        }
    }

    @android.annotation.SuppressLint("NewApi")
    private final class SignalAndStateCallback extends android.telephony.TelephonyCallback
            implements android.telephony.TelephonyCallback.SignalStrengthsListener,
                       android.telephony.TelephonyCallback.ServiceStateListener,
                       android.telephony.TelephonyCallback.DisplayInfoListener {
        private final int subscriptionId;
        SignalAndStateCallback(int subscriptionId) {
            this.subscriptionId = subscriptionId;
        }
        @Override public void onSignalStrengthsChanged(android.telephony.SignalStrength signalStrength) {
            com.itamas.SimSlotJson.recordSignalStrength(subscriptionId, signalStrength);
            triggerInstantMetricsPush();
        }
        @Override public void onServiceStateChanged(android.telephony.ServiceState serviceState) {
            com.itamas.SimSlotJson.recordServiceState(subscriptionId, serviceState);
            triggerInstantMetricsPush();
        }
        @Override public void onDisplayInfoChanged(android.telephony.TelephonyDisplayInfo displayInfo) {
            triggerInstantMetricsPush();
        }
    }

    private VoBLECallController.Result executeAsyncNetworkAction(String action, JSONObject body) {
        if ("airplane_set".equals(action)) {
            try {
                boolean enabled = body.getBoolean("enabled");
                if (airplaneMode() != enabled) com.itamas.ItamasBridgeManager.setAirplaneMode(this, enabled);
                return VoBLECallController.Result.success("ok");
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("airplane_unavailable",
                        unavailable.getMessage() == null ? "Android airplane mode could not be changed" : unavailable.getMessage());
            }
        } else if ("network_set".equals(action) || "apn".equals(action)) {
            try {
                int sub = body.getInt("subscription");
                if (sub < 0) throw new IllegalArgumentException("SIM unavailable");
                String response;
                if ("network_set".equals(action)) {
                    String requestedMode = body.getString("mode");
                    response = com.itamas.ItamasBridgeManager.changeNetworkMode(this, sub, requestedMode);
                    SimSlotJson.recordPreferredMode(sub, requestedMode);
                } else {
                    String apnVal = body.optString("value", "");
                    response = executeApnWithScreenOffCache(sub, apnVal);
                }
                return VoBLECallController.Result.success(response);
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("network_unavailable",
                        unavailable.getMessage() == null ? "Android network settings unavailable" : unavailable.getMessage());
            }
        } else if ("ussd".equals(action)) {
            try {
                int sub = body.optInt("subscription", -1);
                String rawCode = body.optString("value", "").trim();
                StringBuilder norm = new StringBuilder(rawCode.length());
                for (int i = 0; i < rawCode.length(); i++) {
                    char ch = rawCode.charAt(i);
                    if (ch >= '\u06F0' && ch <= '\u06F9') norm.append((char) ('0' + (ch - '\u06F0')));
                    else if (ch >= '\u0660' && ch <= '\u0669') norm.append((char) ('0' + (ch - '\u0660')));
                    else norm.append(ch);
                }
                String code = norm.toString().trim();
                if (code.isEmpty()) throw new IllegalArgumentException("Empty USSD code");

                // 1. Fast headless app-owned TelephonyManager.sendUssdRequest (100% screen-off & locked!)
                String appFast = tryAppSendUssd(sub, code, 4_500L);
                if (appFast != null) {
                    return VoBLECallController.Result.success(
                            new JSONObject().put("text", appFast).put("interactive", false).toString());
                }
                // 2. Privileged shell pipeline (shell sendUssdRequest -> wake-over-lockscreen UiAutomation -> auto-sleep)
                try {
                    String shellReply = com.itamas.ItamasBridgeManager.sendUssd(this, sub, code);
                    if (shellReply != null && !shellReply.trim().isEmpty()) {
                        return VoBLECallController.Result.success(shellReply);
                    }
                } catch (Exception ignored) { }
                // 3. Default-dialer TelecomManager.handleMmi fallback (works with iTamas as Default Phone!)
                String dialerReply = executeMmiAsDefaultDialer(sub, code, false);
                if (dialerReply != null && !dialerReply.trim().isEmpty()) {
                    return VoBLECallController.Result.success(dialerReply);
                }
                return VoBLECallController.Result.failure("ussd_failed", "No USSD response received from carrier");
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("ussd_unavailable",
                        unavailable.getMessage() == null ? "USSD failed" : unavailable.getMessage());
            }
        } else if ("hotspot_set".equals(action)) {
            try {
                String payload = com.itamas.ItamasBridgeManager.setHotspot(this, body.getBoolean("enabled"));
                return VoBLECallController.Result.success(payload);
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("hotspot_unavailable",
                        unavailable.getMessage() == null ? "Android hotspot could not be changed" : unavailable.getMessage());
            }
        } else if ("mobile_data_set".equals(action)) {
            try {
                com.itamas.ItamasBridgeManager.setMobileData(this, body.getBoolean("enabled"));
                return VoBLECallController.Result.success("ok");
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("mobile_data_unavailable",
                        unavailable.getMessage() == null ? "Android mobile data could not be changed" : unavailable.getMessage());
            }
        } else if ("hotspot_config_get".equals(action)) {
            try {
                return VoBLECallController.Result.success(com.itamas.ItamasBridgeManager.getHotspotConfig(this));
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("hotspot_config_unavailable",
                        unavailable.getMessage() == null ? "Android hotspot settings unavailable" : unavailable.getMessage());
            }
        } else if ("hotspot_config_set".equals(action)) {
            try {
                String updated = com.itamas.ItamasBridgeManager.setHotspotConfig(this, body.getString("config"));
                return VoBLECallController.Result.success(updated);
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("hotspot_config_failed",
                        unavailable.getMessage() == null ? "Android hotspot settings could not be saved" : unavailable.getMessage());
            }
        } else if ("wifi_set".equals(action)) {
            try {
                com.itamas.ItamasBridgeManager.setWifiEnabled(this, body.getBoolean("enabled"));
                return VoBLECallController.Result.success("ok");
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("wifi_unavailable",
                        unavailable.getMessage() == null ? "Android Wi-Fi could not be changed" : unavailable.getMessage());
            }
        } else if ("wifi_scan".equals(action)) {
            try {
                return VoBLECallController.Result.success(com.itamas.ItamasBridgeManager.wifiScan(this));
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("wifi_scan_failed",
                        unavailable.getMessage() == null ? "Android Wi-Fi scan failed" : unavailable.getMessage());
            }
        } else if ("wifi_connect".equals(action)) {
            try {
                return VoBLECallController.Result.success(com.itamas.ItamasBridgeManager.wifiConnect(this, body.getString("config")));
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("wifi_connect_failed",
                        unavailable.getMessage() == null ? "Android Wi-Fi connect failed" : unavailable.getMessage());
            }
        } else if ("wifi_forget".equals(action)) {
            try {
                com.itamas.ItamasBridgeManager.wifiForget(this, body.getInt("network_id"));
                return VoBLECallController.Result.success("ok");
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("wifi_forget_failed",
                        unavailable.getMessage() == null ? "Android Wi-Fi forget failed" : unavailable.getMessage());
            }
        } else if ("ussd_reply".equals(action)) {
            try {
                String input = body.optString("value", "").trim();
                String reply = com.itamas.ItamasBridgeManager.ussdReply(this, input);
                return VoBLECallController.Result.success(reply == null ? "" : reply);
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("ussd_failed",
                        unavailable.getMessage() == null ? "USSD reply failed" : unavailable.getMessage());
            }
        } else if ("ussd_cancel".equals(action)) {
            try {
                com.itamas.ItamasBridgeManager.ussdCancel(this);
                return VoBLECallController.Result.success("ok");
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("ussd_failed",
                        unavailable.getMessage() == null ? "USSD cancel failed" : unavailable.getMessage());
            }
        } else if ("data_sim".equals(action)) {
            try {
                int sub = body.getInt("subscription");
                com.itamas.ItamasBridgeManager.changeDataSIM(this, sub);
                return VoBLECallController.Result.success("ok");
            } catch (Exception unavailable) {
                return VoBLECallController.Result.failure("update_unavailable",
                        "Android could not switch the data SIM. Check the privileged bridge.");
            }
        }
        return VoBLECallController.Result.failure("unsupported", "unsupported network action");
    }

    /**
     * On Android 11 (API 30) only, pre-warm PhoneAudioBridge's foreground shell state during
     * answer/dialing so AudioRecord opens immediately at STATE_ACTIVE (0s audio delay).
     */
    private void sendAndroid11LightPrewarmSignal() {
        sendAndroid11PrewarmCommand("ITAMASPL01\n");
    }

    private void sendAndroid11PrewarmSignal(boolean start) {
        sendAndroid11PrewarmCommand(start ? "ITAMASPW01\n" : "ITAMASPS01\n");
    }

    private void sendAndroid11PrewarmCommand(String commandHello) {
        if (Build.VERSION.SDK_INT != 30 || destroyed) return;
        networkQueue.execute(() -> {
            java.net.Socket sock = new java.net.Socket();
            try {
                java.net.InetSocketAddress ep = VoBLEPCMBackendResolver.resolve(
                        VoBLEPCMBackendResolver.Runtime.STANDALONE, "");
                sock.connect(ep, 250);
                sock.setTcpNoDelay(true);
                sock.setSoTimeout(300);
                byte[] hello = commandHello.getBytes(StandardCharsets.US_ASCII);
                sock.getOutputStream().write(hello);
                sock.getOutputStream().flush();
                byte[] ack = new byte[11];
                int off = 0;
                while (off < ack.length) {
                    int n = sock.getInputStream().read(ack, off, ack.length - off);
                    if (n < 0) break;
                    off += n;
                }
            } catch (Throwable ignored) {
            } finally {
                try { sock.close(); } catch (Throwable ignored) { }
            }
        });
    }

    private void prestartFullDuplexMediaAsync(
            String deviceId, String peerIdentity, byte[] sessionId, String callId, long generation) {
        prestartFullDuplexMediaAsync(deviceId, peerIdentity, sessionId, callId, generation, false);
    }

    private void prestartFullDuplexMediaAsync(
            String deviceId, String peerIdentity, byte[] sessionId, String callId, long generation,
            boolean allowRingingAnswer) {
        if (destroyed || deviceId == null || peerIdentity == null || sessionId == null
                || callId == null || callId.isEmpty()) return;
        VoBLEMediaSession.Identity activeIdentity = new VoBLEMediaSession.Identity(callId, generation);
        VoBLEMediaSession existing = media;
        if (existing != null && !existing.receiveOnly()
                && existing.matches(activeIdentity) && existing.ready()) {
            return;
        }
        BridgeLog.info((allowRingingAnswer ? "voble_media_prestart_on_answer generation="
                : "voble_media_prestart_on_active generation=") + generation);
        final VoBLEProtocol.ControlEnvelope preEnvelope = new VoBLEProtocol.ControlEnvelope(
                "start_media", callId, generation, sessionId,
                new byte[0], new byte[0], new byte[0]);
        final JSONObject preBody = new JSONObject();
        if (allowRingingAnswer && (Build.VERSION.SDK_INT == 30 || Build.VERSION.SDK_INT >= 33)) {
            try { preBody.put("ringing_answer_prestart", true); } catch (Exception ignored) { }
        }
        try {
            callMediaExecutor.execute(() -> {
                try {
                    startMedia(deviceId, peerIdentity, preEnvelope, preBody);
                } catch (Throwable preErr) {
                    BridgeLog.info("voble_media_prestart_deferred reason=" + preErr.getClass().getSimpleName());
                }
            });
        } catch (java.util.concurrent.RejectedExecutionException ignored) { }
    }

    private void publishSMS(org.json.JSONObject event) {
        PowerManager.WakeLock wl = acquireShortWakeLock("iTamas:SmsBle", 4_000L);
        try {
            try {
                RemoteRelayClient.get(this).publishEvent("sms_event", "", 0, new org.json.JSONObject(event.toString()));
            } catch (Exception ignored) { }
            SessionContext target = session;
            if (target == null || !channel.isReady(target.deviceId)) {
                BridgeLog.info("voble_sms_queued_waiting_ble");
                return;
            }
            try {
                sendControl(target.deviceId, target.sessionId, "", 0,
                        "sms_event", new org.json.JSONObject(event.toString()));
                // Keep in outbox tagged with current sessionId until iOS sends `sms_ack`!
                // If this GATT indication woke a terminated iOS app (which then runs op=begin/confirm
                // with a new sessionId), flushPendingBleSmsLocked() automatically re-delivers it!
                markBleSmsSent(this, smsDeliveryId(event), sessionHex(target.sessionId), System.currentTimeMillis());
                BridgeLog.info("voble_sms_event_sent");
            } catch (Exception error) {
                BridgeLog.error("voble_sms_event_failed", error);
            }
        } finally {
            releaseWakeLock(wl);
        }
    }

    private void flushPendingBleSmsLocked() {
        SessionContext target = session;
        if (target == null || !channel.isReady(target.deviceId)) return;
        String currentHex = sessionHex(target.sessionId);
        java.util.List<org.json.JSONObject> pending = snapshotDueBleSmsOutbox(this, currentHex);
        if (pending.isEmpty()) return;
        PowerManager.WakeLock wl = acquireShortWakeLock("iTamas:SmsBleFlush", 5_000L);
        try {
            int flushed = 0;
            for (org.json.JSONObject ev : pending) {
                if (destroyed || !channel.isReady(target.deviceId)) break;
                try {
                    sendControl(target.deviceId, target.sessionId, "", 0,
                            "sms_event", new org.json.JSONObject(ev.toString()));
                    markBleSmsSent(this, smsDeliveryId(ev), currentHex, System.currentTimeMillis());
                    flushed++;
                } catch (Exception error) {
                    BridgeLog.error("voble_sms_flush_failed", error);
                    break;
                }
            }
            if (flushed > 0) {
                BridgeLog.info("voble_sms_outbox_flushed count=" + flushed);
            }
        } finally {
            releaseWakeLock(wl);
        }
    }

    private PowerManager.WakeLock acquireShortWakeLock(String tag, long timeoutMs) {
        try {
            PowerManager pm = getSystemService(PowerManager.class);
            if (pm == null) return null;
            PowerManager.WakeLock wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, tag);
            wl.setReferenceCounted(false);
            wl.acquire(timeoutMs);
            return wl;
        } catch (Throwable ignored) {
            return null;
        }
    }

    private static void releaseWakeLock(PowerManager.WakeLock wl) {
        if (wl == null) return;
        try {
            if (wl.isHeld()) wl.release();
        } catch (Throwable ignored) { }
    }

    private void acquireCallWakeLock() {
        synchronized (callWakeLockGuard) {
            if (destroyed) return;
            try {
                PowerManager.WakeLock existing = activeCallWakeLock;
                if (existing != null && existing.isHeld()) return;
                PowerManager pm = getSystemService(PowerManager.class);
                if (pm == null) return;
                PowerManager.WakeLock wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "iTamas:ActiveCall");
                wl.setReferenceCounted(false);
                wl.acquire(15L * 60L * 1_000L);
                activeCallWakeLock = wl;
            } catch (Throwable ignored) { }
        }
    }

    private void releaseCallWakeLock() {
        synchronized (callWakeLockGuard) {
            PowerManager.WakeLock wl = activeCallWakeLock;
            activeCallWakeLock = null;
            releaseWakeLock(wl);
        }
    }

    private void sendAsyncControlResponse(
            String deviceId,
            VoBLEProtocol.ControlEnvelope envelope,
            String requestId,
            VoBLECallController.Result reply) {
        try {
            controlQueue.execute(() -> {
                SessionContext current = session;
                if (destroyed || !channel.isReady(deviceId) || current == null
                        || !current.deviceId.equals(deviceId)
                        || !Arrays.equals(current.sessionId, envelope.sessionId())) return;
                try {
                    sendControl(deviceId, envelope.sessionId(), envelope.callId(), envelope.generation(),
                            "response", new JSONObject().put("request_id", requestId)
                                    .put("ok", reply.success()).put("code", reply.code())
                                    .put("detail", reply.detail()));
                } catch (Exception error) {
                    BridgeLog.info("voble_control_response_failed type="
                            + error.getClass().getSimpleName()
                            + " detail=" + com.itamas.DebugRedactor.sanitize(
                                    error.getMessage() == null ? "none" : error.getMessage()));
                }
            });
        } catch (java.util.concurrent.RejectedExecutionException ignored) { }
    }

    private String executeApnWithScreenOffCache(int sub, String apnVal) throws Exception {
        android.content.SharedPreferences cache = getSharedPreferences("itamas_apn_cache", MODE_PRIVATE);
        String cacheKey = "sub_" + sub;
        boolean isList = ":list".equals(apnVal);
        try {
            String live = com.itamas.ItamasBridgeManager.changeApn(this, sub, apnVal);
            if (isList) {
                if (hasNonEmptyApnEntries(live)) {
                    cache.edit().putString(cacheKey, live).apply();
                    return live;
                }
                String cached = cache.getString(cacheKey, "");
                if (!cached.isEmpty()) {
                    BridgeLog.info("apn_list_used_screen_off_cache sub=" + sub);
                    return cached;
                }
            } else {
                cache.edit().remove(cacheKey).apply();
                networkQueue.execute(() -> {
                    try {
                        String refreshed = com.itamas.ItamasBridgeManager.changeApn(this, sub, ":list");
                        if (hasNonEmptyApnEntries(refreshed)) {
                            cache.edit().putString(cacheKey, refreshed).apply();
                        }
                    } catch (Exception ignored) { }
                });
            }
            return live;
        } catch (Exception err) {
            if (isList) {
                String cached = cache.getString(cacheKey, "");
                if (!cached.isEmpty()) {
                    BridgeLog.info("apn_list_fallback_cache_on_error sub=" + sub + " err=" + err.getMessage());
                    return cached;
                }
            }
            throw err;
        }
    }

    private static boolean hasNonEmptyApnEntries(String json) {
        if (json == null || json.trim().isEmpty()) return false;
        try {
            JSONObject obj = new JSONObject(json);
            org.json.JSONArray entries = obj.optJSONArray("entries");
            if (entries != null && entries.length() > 0) return true;
            org.json.JSONArray profiles = obj.optJSONArray("profiles");
            if (profiles != null && profiles.length() > 0) return true;
            return !obj.optString("active", "").trim().isEmpty();
        } catch (Exception ignored) {
            return false;
        }
    }

    private org.json.JSONArray liveRadioSlots() {
        boolean screenInteractive = true;
        try {
            PowerManager pm = getSystemService(PowerManager.class);
            if (pm != null) screenInteractive = pm.isInteractive();
        } catch (Throwable ignored) { }
        if (!screenInteractive) {
            try {
                String raw = com.itamas.ItamasBridgeManager.radioSnapshot(this);
                if (raw != null && raw.startsWith("[")) {
                    org.json.JSONArray arr = new org.json.JSONArray(raw);
                    if (arr.length() > 0) return arr;
                }
            } catch (Exception ignored) { }
        }
        return SimSlotJson.radioSlots(this);
    }

    private String tryAppSendUssd(int sub, String code, long timeoutMs) {
        if (code == null || code.isEmpty()) return null;
        try {
            android.telephony.TelephonyManager tm = getSystemService(android.telephony.TelephonyManager.class);
            if (tm == null) return null;
            if (sub >= 0) tm = tm.createForSubscriptionId(sub);
            final java.util.concurrent.CountDownLatch latch = new java.util.concurrent.CountDownLatch(1);
            final java.util.concurrent.atomic.AtomicReference<String> replyRef = new java.util.concurrent.atomic.AtomicReference<>("");
            final java.util.concurrent.atomic.AtomicReference<Integer> errRef = new java.util.concurrent.atomic.AtomicReference<>(null);
            tm.sendUssdRequest(code, new android.telephony.TelephonyManager.UssdResponseCallback() {
                @Override public void onReceiveUssdResponse(android.telephony.TelephonyManager telephonyManager, String request, CharSequence response) {
                    replyRef.set(response == null ? "" : response.toString());
                    latch.countDown();
                }
                @Override public void onReceiveUssdResponseFailed(android.telephony.TelephonyManager telephonyManager, String request, int failureCode) {
                    errRef.set(failureCode);
                    latch.countDown();
                }
            }, mainHandler);
            if (latch.await(timeoutMs, java.util.concurrent.TimeUnit.MILLISECONDS) && errRef.get() == null) {
                String out = replyRef.get();
                if (out != null && !out.trim().isEmpty()) return out.trim();
            }
        } catch (Throwable ignored) { }
        return null;
    }

    private String executeMmiAsDefaultDialer(int sub, String code, boolean forceDismiss) {
        try {
            android.telecom.TelecomManager telecom = getSystemService(android.telecom.TelecomManager.class);
            if (telecom == null) return null;
            com.itamas.iTamasInCallService.beginMmiWait();
            android.telecom.PhoneAccountHandle h = com.itamas.DefaultCallAccount.resolveHandleForSubscription(this, sub);
            boolean invoked = false;
            try {
                invoked = (h != null) ? telecom.handleMmi(code, h) : telecom.handleMmi(code);
            } catch (Throwable ignored) { }
            if (!invoked) {
                android.os.Bundle extras = new android.os.Bundle();
                if (h != null) extras.putParcelable(android.telecom.TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, h);
                telecom.placeCall(android.net.Uri.fromParts("tel", code, null), extras);
            }
            try {
                String dialog = com.itamas.ItamasBridgeManager.waitUssdDialog(this, forceDismiss);
                if (dialog != null && !dialog.trim().isEmpty()) return dialog;
            } catch (Exception ignored) { }
            String fromInCall = com.itamas.iTamasInCallService.awaitMmiMessage(2_500L);
            if (fromInCall != null && !fromInCall.isEmpty()) {
                return new JSONObject().put("text", fromInCall).put("interactive", false).toString();
            }
        } catch (Throwable ignored) { }
        return null;
    }

    private void warmApnCacheIfInteractive(org.json.JSONArray radioSlots) {
        if (radioSlots == null || radioSlots.length() == 0) return;
        networkQueue.execute(() -> {
            android.content.SharedPreferences cache = getSharedPreferences("itamas_apn_cache", MODE_PRIVATE);
            for (int i = 0; i < radioSlots.length(); i++) {
                JSONObject slot = radioSlots.optJSONObject(i);
                if (slot == null) continue;
                int sub = slot.optInt("sub_id", -1);
                if (sub < 0) continue;
                try {
                    String live = com.itamas.ItamasBridgeManager.changeApn(this, sub, ":list");
                    if (hasNonEmptyApnEntries(live)) {
                        cache.edit().putString("sub_" + sub, live).apply();
                    }
                } catch (Exception ignored) { }
            }
        });
    }

    private JSONObject executeRemoteRelayCommand(String action, String callId, long generation, JSONObject body) throws Exception {
        PowerManager.WakeLock wl = acquireShortWakeLock("iTamas:RemoteRelayCmd", 25_000L);
        try {
            if ("ping".equals(action)) {
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ready");
            }
            if ("device_info".equals(action) || "device_metrics".equals(action)) {
                JSONObject battery = com.itamas.AndroidBatteryStatus.snapshot(this);
                Object hotspotState = JSONObject.NULL;
                try { hotspotState = com.itamas.ItamasBridgeManager.isHotspotEnabled(this); } catch (Exception ignored) { }
                JSONObject payload = new JSONObject()
                        .put("battery", battery)
                        .put("airplane_mode", airplaneMode())
                        .put("hotspot_enabled", hotspotState)
                        .put("mobile_data_enabled", com.itamas.ItamasBridgeManager.isMobileDataEnabled(this))
                        .put("wifi_enabled", com.itamas.ItamasBridgeManager.isWifiEnabled(this))
                        .put("wifi_ssid", com.itamas.ItamasBridgeManager.connectedWifiSsid(this))
                        .put("keep_screen_off_in_calls", com.itamas.AppConfig.keepScreenOffInCalls(this))
                        .put("agent_id", AndroidAgentIdentity.agentID(this))
                        .put("device_name", AndroidAgentIdentity.deviceName(this))
                        .put("agent_kind", RuntimeMode.isStandalone(this) ? "standalone" : "avf")
                        .put("call_generation", calls != null ? calls.currentGeneration() : 0)
                        .put("phone_number", AndroidAgentIdentity.phoneNumber(this))
                        .put("sim_slots", SimSlotJson.slots(this))
                        .put("radio_slots", liveRadioSlots());
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", payload.toString());
            }
            if ("sms_send".equals(action)) {
                String reqId = "relay-" + System.currentTimeMillis();
                String sent = SMSCommandExecutor.sendFromVoBLE(
                        this, reqId, body.optString("number", ""),
                        body.optString("message", ""), body.optString("sim_account", ""));
                boolean ok = sent.startsWith("ok:");
                return new JSONObject().put("ok", ok)
                        .put("code", ok ? "ok" : "sms_failed")
                        .put("detail", ok ? sent.substring(3) : (sent.startsWith("error:") ? sent.substring(6) : sent));
            }
            if ("airplane_set".equals(action) || "network_set".equals(action) || "apn".equals(action)
                    || "ussd".equals(action) || "hotspot_set".equals(action) || "mobile_data_set".equals(action)
                    || "hotspot_config_get".equals(action) || "hotspot_config_set".equals(action)
                    || "wifi_set".equals(action) || "wifi_scan".equals(action)
                    || "wifi_connect".equals(action) || "wifi_forget".equals(action)
                    || "ussd_reply".equals(action) || "ussd_cancel".equals(action)
                    || "data_sim".equals(action)) {
                VoBLECallController.Result res = executeAsyncNetworkAction(action, body);
                if (res.success() && !"apn".equals(action) && !"wifi_scan".equals(action)
                        && !"ussd".equals(action) && !"ussd_reply".equals(action) && !"ussd_cancel".equals(action)) triggerUserActionMetricsPush();
                return new JSONObject().put("ok", res.success()).put("code", res.code()).put("detail", res.detail());
            }
            if ("start_media".equals(action)) {
                String activeId = (callId != null && !callId.isEmpty()) ? callId : CallRepository.firstId();
                if (activeId == null || activeId.isEmpty()) activeId = "remote-call";
                String mediaRes = startRemoteRelayMedia(activeId);
                boolean ok = "media_ready".equals(mediaRes);
                return new JSONObject().put("ok", ok)
                        .put("code", ok ? "ok" : "pcm_unavailable")
                        .put("detail", mediaRes);
            }
            if ("stop_media".equals(action)) {
                stopRemoteRelayMedia();
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "stopped");
            }
            if ("dial".equals(action) || "answer".equals(action) || "reject".equals(action)
                    || "hangup".equals(action) || "end".equals(action) || "dtmf".equals(action)) {
                String normalized = "hangup".equals(action) ? "end" : action;
                String effectiveCallId = (callId != null && !callId.isEmpty()) ? callId : CallRepository.firstId();
                if ("end".equals(normalized) || "reject".equals(normalized)) {
                    stopRemoteRelayMedia();
                    com.itamas.RemoteRelayBridge.onCallEnded(this, effectiveCallId);
                } else if ("dial".equals(normalized)) {
                    // Mark pending remote dial so Android silences speaker as soon as Telecom adds the call
                    try { com.itamas.RemoteRelayBridge.executeCommand(this, "dial", "", 0, body); } catch (Exception ignored) { }
                    return new JSONObject().put("ok", true).put("code", "ok").put("detail", "accepted");
                } else if ("answer".equals(normalized)) {
                    String liveId = (effectiveCallId != null && !effectiveCallId.isEmpty() && !"pending-remote".equals(effectiveCallId))
                            ? effectiveCallId : CallRepository.firstId();
                    if (liveId != null && !liveId.isEmpty()) {
                        if (CallRepository.resolvesToLocalCall(liveId))
                            return new JSONObject().put("ok", false).put("code", "answered_on_android");
                        CallRepository.markRemoteOwned(liveId);
                        synchronized (remoteMediaLock) {
                            remoteRelayCallId = liveId;
                            RemoteAudioSessionRegistry.setCloud(remoteMediaLock, true, liveId);
                        }
                        com.itamas.iTamasInCallService.reassertAudioSilence();
                    }
                }
                CallRepository.ActionResult res = CallRepository.executeRemote(
                        this, "relay-" + System.currentTimeMillis(), normalized,
                        effectiveCallId == null ? "" : effectiveCallId,
                        body.optString("number", ""), body.optString("sim_account", ""));
                if (res.success && "answer".equals(normalized)) {
                    final String answeredId = (effectiveCallId != null && !effectiveCallId.isEmpty())
                            ? effectiveCallId : CallRepository.firstId();
                    for (long delayMs : new long[]{80L, 320L}) {
                        mainHandler.postDelayed(() -> {
                            if (!destroyed && !remoteRelayMediaRunning && answeredId != null && !answeredId.isEmpty()) {
                                int st = CallRepository.state(answeredId);
                                if (st == android.telecom.Call.STATE_RINGING || st == android.telecom.Call.STATE_ACTIVE) {
                                    controlQueue.execute(() -> startRemoteRelayMedia(answeredId));
                                }
                            }
                        }, delayMs);
                    }
                }
                return new JSONObject().put("ok", res.success)
                        .put("code", res.success ? "ok" : "telecom_failed")
                        .put("detail", res.success ? "accepted" : (res.error == null ? "failed" : res.error));
            }
            return new JSONObject().put("ok", false).put("code", "unsupported").put("detail", "Unknown command: " + action);
        } finally {
            releaseWakeLock(wl);
        }
    }

    private String startRemoteRelayMedia(String callId) {
        if (CallRepository.isLocallyOwnedOnAndroid(callId)
                || CallRepository.resolvesToLocalCall(callId)) return "answered_on_android";
        synchronized (remoteMediaLock) {
            if (destroyed) return "service_destroyed";
            if (RemoteAudioSessionRegistry.bluetoothReserved()) return "bluetooth_in_use";
            if (remoteRelayMediaRunning && remoteRelayPcm != null && remoteRelayPcm.ready()) {
                remoteRelayCallId = callId;
                String ownId = CallRepository.callIDs().contains(callId) ? callId : CallRepository.firstId();
                RemoteAudioSessionRegistry.setCloud(remoteMediaLock, true, ownId == null ? callId : ownId);
                com.itamas.iTamasInCallService.reassertAudioSilence();
                return "media_ready";
            }
            stopRemoteRelayMediaLocked();
            com.itamas.RemoteRelayBridge.stopMedia(this);
            stopMedia("", 0);
            try {
                InetSocketAddress endpoint = RuntimeMode.isStandalone(this)
                        ? VoBLEPCMBackendResolver.resolve(VoBLEPCMBackendResolver.Runtime.STANDALONE, "")
                        : VoBLEPCMBackendResolver.resolve(VoBLEPCMBackendResolver.Runtime.AVF, URI.create(AppConfig.endpoint(this)).getHost());
                boolean incomingRelayCall = CallRepository.isIncoming(callId);
                VoBLEPCMBridgeSession opened;
                try {
                    opened = VoBLEPCMBridgeSession.open(endpoint, VoBLEPCMBridgeSession.socketConnector(), false, incomingRelayCall);
                } catch (java.net.ConnectException pcmDown) {
                    BridgeLog.info("remote_relay_media_reviving_pcm_bridge");
                    com.itamas.ItamasBridgeManager.ensureAudioBridgeReady(this);
                    VoBLEPCMBridgeSession revived = null;
                    java.net.ConnectException lastErr = pcmDown;
                    for (int attempt = 1; attempt <= 7; attempt++) {
                        try { Thread.sleep(350L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); throw pcmDown; }
                        if (attempt == 4) com.itamas.ItamasBridgeManager.ensureAudioBridgeReady(this);
                        try {
                            revived = VoBLEPCMBridgeSession.open(endpoint, VoBLEPCMBridgeSession.socketConnector(), false, incomingRelayCall);
                            break;
                        } catch (java.net.ConnectException retryErr) {
                            lastErr = retryErr;
                        }
                    }
                    if (revived == null) throw lastErr;
                    opened = revived;
                }
                if (RemoteAudioSessionRegistry.bluetoothReserved()) {
                    opened.close();
                    return "bluetooth_in_use";
                }
                if (CallRepository.resolvesToLocalCall(callId)) {
                    opened.close();
                    return "answered_on_android";
                }
                remoteRelayPcm = opened;
                remoteRelayCallId = callId;
                remoteRelayMediaRunning = true;
                remoteUplinkQueue.clear();
                RemoteRelayClient relay = RemoteRelayClient.get(this);
                relay.clearAudioQueues();
                relay.setAudioListener(pcm16 -> {
                    if (!remoteRelayMediaRunning || pcm16 == null || pcm16.length == 0) return;
                    while (!remoteUplinkQueue.offer(pcm16)) {
                        remoteUplinkQueue.poll();
                    }
                });
                String ownId = (callId != null && CallRepository.callIDs().contains(callId)) ? callId : CallRepository.firstId();
                String finalOwnId = (ownId != null && !ownId.isEmpty()) ? ownId : callId;
                remoteRelayCallId = finalOwnId;
                RemoteAudioSessionRegistry.setCloud(remoteMediaLock, true, finalOwnId);
                com.itamas.iTamasInCallService.onRemoteMediaStarted(finalOwnId);
                com.itamas.iTamasInCallService.reassertAudioSilence();

                final VoBLEPCMBridgeSession activeBridge = opened;
                ExecutorService pool = Executors.newFixedThreadPool(2, r -> {
                    Thread t = new Thread(r, "itamas-remote-media");
                    t.setDaemon(true);
                    return t;
                });
                remoteRelayMediaPumps = pool;
                // Downlink pump: Android PSTN PCM -> RemoteRelayClient (G.711 mu-law + AES-GCM) -> iPhone
                pool.execute(() -> {
                    try { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
                    byte[] frame = new byte[320];
                    try {
                        java.io.InputStream in = activeBridge.input();
                        while (remoteRelayMediaRunning && remoteRelayPcm == activeBridge && activeBridge.ready()) {
                            int off = 0;
                            while (off < frame.length) {
                                int n = in.read(frame, off, frame.length - off);
                                if (n < 0) throw new java.io.EOFException("remote_pcm_eof");
                                if (n > 0) off += n;
                            }
                            relay.sendAudioPcm(frame.clone());
                        }
                    } catch (Exception err) {
                        synchronized (remoteMediaLock) {
                            if (!remoteRelayMediaRunning || remoteRelayPcm != activeBridge) return;
                            final String recoverId = remoteRelayCallId;
                            BridgeLog.info("remote_relay_downlink_stopped reason=" + err.getClass().getSimpleName());
                            stopRemoteRelayMediaLocked();
                            final long failedEpoch = remoteMediaEpoch;
                            if (!destroyed && recoverId != null && !recoverId.isEmpty()
                                    && CallRepository.state(recoverId) == android.telecom.Call.STATE_ACTIVE
                                    && remoteMediaRecoverCount.incrementAndGet() <= 3) {
                                BridgeLog.info("remote_relay_media_auto_recovering call_id=" + recoverId);
                                mainHandler.postDelayed(() -> {
                                    if (!destroyed && !remoteRelayMediaRunning
                                            && CallRepository.state(recoverId) == android.telecom.Call.STATE_ACTIVE) {
                                        controlQueue.execute(() -> {
                                            synchronized (remoteMediaLock) {
                                                if (remoteMediaEpoch != failedEpoch || remoteRelayMediaRunning
                                                        || CallRepository.state(recoverId) != android.telecom.Call.STATE_ACTIVE) return;
                                                startRemoteRelayMedia(recoverId);
                                            }
                                        });
                                    }
                                }, 300L);
                            }
                        }
                    }
                });
                // Uplink pump: iPhone -> RemoteRelayClient -> Android PSTN PCM
                pool.execute(() -> {
                    try { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
                    try {
                        java.io.OutputStream out = activeBridge.output();
                        while (remoteRelayMediaRunning && remoteRelayPcm == activeBridge && activeBridge.ready()) {
                            byte[] pcm = remoteUplinkQueue.take();
                            out.write(pcm);
                            out.flush();
                        }
                    } catch (InterruptedException ignored) {
                        Thread.currentThread().interrupt();
                    } catch (Exception err) {
                        synchronized (remoteMediaLock) {
                            if (!remoteRelayMediaRunning || remoteRelayPcm != activeBridge) return;
                            BridgeLog.info("remote_relay_uplink_stopped reason=" + err.getClass().getSimpleName());
                            stopRemoteRelayMedia();
                        }
                    }
                });
                BridgeLog.info("remote_relay_media_started call_id=" + callId);
                return "media_ready";
            } catch (Exception err) {
                BridgeLog.error("remote_relay_media_start_failed", err);
                stopRemoteRelayMediaLocked();
                return err.getClass().getSimpleName();
            }
        }
    }

    private void stopRemoteRelayMedia() {
        synchronized (remoteMediaLock) {
            stopRemoteRelayMediaLocked();
        }
    }

    private void stopRemoteRelayMediaLocked() {
        remoteMediaEpoch++;
        remoteRelayMediaRunning = false;
        RemoteRelayClient.get(this).setAudioListener(null);
        RemoteRelayClient.get(this).clearAudioQueues();
        remoteUplinkQueue.clear();
        String previousId = remoteRelayCallId;
        RemoteAudioSessionRegistry.setCloud(remoteMediaLock, false, null);
        remoteRelayCallId = "";
        if (previousId != null && !previousId.isEmpty()) {
            com.itamas.iTamasInCallService.onRemoteMediaStopped(previousId);
        }
        ExecutorService pool = remoteRelayMediaPumps;
        remoteRelayMediaPumps = null;
        if (pool != null) pool.shutdownNow();
        VoBLEPCMBridgeSession b = remoteRelayPcm;
        remoteRelayPcm = null;
        if (b != null) {
            try { b.close(); } catch (Exception ignored) { }
        }
    }

    private VoBLECallController.Result startMedia(
            String deviceId, String peerIdentity, VoBLEProtocol.ControlEnvelope envelope, JSONObject body) {
        synchronized (mediaStartLock) {
            return startMediaLocked(deviceId, peerIdentity, envelope, body);
        }
    }

    private VoBLECallController.Result startMediaLocked(
            String deviceId, String peerIdentity, VoBLEProtocol.ControlEnvelope envelope, JSONObject body) {
        if (CallRepository.isLocallyOwnedOnAndroid(envelope.callId())) {
            return VoBLECallController.Result.failure("answered_on_android");
        }
        if (!calls.ownsCall(envelope.callId(), envelope.generation())) {
            return VoBLECallController.Result.failure("call_mismatch");
        }
        boolean early = "start_early_media".equals(envelope.command());
        final boolean ringingAnswerPrestart = (Build.VERSION.SDK_INT == 30 || Build.VERSION.SDK_INT >= 33)
                && !early
                && body != null && body.optBoolean("ringing_answer_prestart", false)
                && CallRepository.isRemoteOwned(envelope.callId())
                && envelope.callId().equals(outgoingOwnedCallId);
        // Avoid opening and releasing an unconnected MTK capture before answer.
        // iOS handles this reply by prewarming local full duplex instead.
        if (early && RuntimeMode.isStandalone(this) && Build.VERSION.SDK_INT>=33
                && com.itamas.bridge.CallChipset.detect(Build.MANUFACTURER, Build.HARDWARE,
                    Build.BOARD, Build.SOC_MODEL).deferEarlyCapture(Build.VERSION.SDK_INT)) {
            BridgeLog.info("voble_early_media_deferred chipset=mtk");
            return VoBLECallController.Result.failure("early_media_unavailable");
        }
        if (early && (!com.itamas.AndroidEarlyMedia.supported(this)
                || !CallRepository.earlyMediaEligible(envelope.callId()))) {
            return VoBLECallController.Result.failure("early_media_unavailable");
        }
        if (early && CallRepository.state(envelope.callId()) != android.telecom.Call.STATE_DIALING) {
            // CONNECTING / account selection is not PCM-ready. No bridge was opened;
            // clients may retry media setup for this identity, never the dial itself.
            return VoBLECallController.Result.failure("early_media_not_ready");
        }
        try {
            InetSocketAddress endpoint;
            if (RuntimeMode.isStandalone(this)) {
                endpoint = VoBLEPCMBackendResolver.resolve(
                        VoBLEPCMBackendResolver.Runtime.STANDALONE, "");
            } else {
                String host = URI.create(AppConfig.endpoint(this)).getHost();
                endpoint = VoBLEPCMBackendResolver.resolve(
                        VoBLEPCMBackendResolver.Runtime.AVF, host);
            }
            VoBLEPairingManager.SessionKeys keys = pairingManager.storedSessionKeys(
                    peerIdentity, envelope.sessionId(), envelope.callId(), envelope.generation());
            byte[] mediaKey = keys.media();
            if (early) {
                String nonce = body != null ? body.optString("number", "") : "";
                byte[] derived = VoBLEMediaSession.earlyMediaKey(mediaKey, nonce);
                Arrays.fill(mediaKey, (byte) 0);
                mediaKey = derived;
            }
            try {
                boolean hfpCodecSupported = !early && body != null && body.optBoolean("audio_hfp_codec_v1", false);
                boolean hfpCoexistence = hfpCodecSupported && body.optBoolean("bluetooth_hfp", false);
                VoBLEMediaSession.Identity targetIdentity = new VoBLEMediaSession.Identity(
                        envelope.callId(), envelope.generation());
                VoBLEMediaSession existing = media;
                if (!early && existing != null && !existing.receiveOnly()
                        && existing.matches(targetIdentity) && existing.ready()) {
                    if (hfpCodecSupported) {
                        existing.setHfpCoexistenceMode(hfpCoexistence);
                    }
                    BridgeLog.info("voble_media_prestarted_hit call_generation=" + envelope.generation()
                            + " hfp=" + hfpCoexistence);
                    return VoBLECallController.Result.success(hfpCodecSupported ? "media_ready_hfp_v1" : "media_ready");
                }
                // Keep Bluetooth media startup decoupled from independent RemoteRelayBridge calls.
                stopMedia("", 0);
                // Keep single-frame BLE downlink notifications (~186-198 bytes) to avoid Android 15
                // MediaTek/OEM GATT stalls seen when batching >244 bytes in one notification.
                if (channel.isReady(deviceId) && !channel.isAudioSubscribed(deviceId)) {
                    // Auto-heal audioDownlink subscription when iOS CoreBluetooth preserved
                    // isNotifying=true across background willRestoreState without re-writing CCCD.
                    channel.subscribeAudio(deviceId);
                    BridgeLog.info("voble_audio_subscription_auto_healed_start_media");
                }
                boolean batchAudio = false;
                boolean earlyKeepalive = early && body != null && body.optBoolean("early_media_keepalive_v1", false);
                gatt.setAudioBatching(deviceId, batchAudio);
                boolean incomingCall = !early && CallRepository.isIncoming(envelope.callId());
                BridgeLog.info("voble_media_transport receive_only=" + early
                        + " incoming=" + incomingCall
                        + " hfp=" + hfpCoexistence
                        + " notification_batch=" + batchAudio
                        + " early_keepalive=" + earlyKeepalive
                        + " mtu=" + gatt.negotiatedMtu(deviceId));
                final com.itamas.LineTrial trial = !early && !incomingCall
                        && endpoint.getAddress()!=null && endpoint.getAddress().isLoopbackAddress()
                        && envelope.callId().equals(outgoingOwnedCallId)
                        ? com.itamas.LineTestActivity.bind(envelope.callId()) : null;
                VoBLEMediaSession next = new VoBLEMediaSession(
                        endpoint,
                        address -> trial!=null && !trial.closed ? VoBLEPCMBridgeSession.wrap(
                                new SweepPCM(trial, mode -> mode==0
                                    ? VoBLEPCMBridgeSession.open(address,VoBLEPCMBridgeSession.socketConnector(),false,false)
                                    : VoBLEPCMBridgeSession.testLine(mode),
                                    () -> !destroyed && envelope.callId().equals(outgoingOwnedCallId)
                                    && CallRepository.isRemoteOwned(envelope.callId())
                                    && CallRepository.callIDs().size()==1))
                                : VoBLEPCMBridgeSession.open(
                                address, VoBLEPCMBridgeSession.socketConnector(early), early, incomingCall),
                        packet -> gatt.notifyAudioPacket(deviceId, packet),
                        failed -> {
                            if (early && "capture_gate".equals(failed.failurePhase())) {
                                BridgeLog.info("voble_early_media_handoff phase=capture_gate");
                            } else {
                                BridgeLog.info("voble_media_failed phase=" + failed.failurePhase()
                                        + " error_class=" + failed.failureClass());
                            }
                            RemoteAudioSessionRegistry.releaseCall(failed);
                            try {
                                controlQueue.execute(() -> {
                                    // Delayed failure from an old call cannot stop its replacement.
                                    if (media == failed) {
                                        if (early) {
                                            try { sendControl(deviceId, envelope.sessionId(), envelope.callId(),
                                                    envelope.generation(), "early_media_stopped", new JSONObject()); }
                                            catch (Exception ignored) { /* BLE disconnect cleanup still applies. */ }
                                        }
                                        stopMedia(envelope.callId(), envelope.generation());
                                        if (!early && !destroyed
                                                && CallRepository.state(envelope.callId()) == android.telecom.Call.STATE_ACTIVE
                                                && calls.ownsCall(envelope.callId(), envelope.generation())
                                                && vobleMediaRecoverCount.incrementAndGet() <= 6) {
                                            BridgeLog.info("voble_media_auto_recovering attempt=" + vobleMediaRecoverCount.get());
                                            mainHandler.postDelayed(() -> {
                                                if (!destroyed && media == null
                                                        && CallRepository.state(envelope.callId()) == android.telecom.Call.STATE_ACTIVE
                                                        && calls.ownsCall(envelope.callId(), envelope.generation())) {
                                                    callMediaExecutor.execute(() -> startMedia(deviceId, peerIdentity, envelope, body));
                                                }
                                            }, 40L);
                                        }
                                    }
                                });
                            } catch (java.util.concurrent.RejectedExecutionException destroyed) {
                                // Service teardown already releases/cleans up its current media.
                            }
                        });
                VoBLEMediaSession.Identity identity = new VoBLEMediaSession.Identity(
                        envelope.callId(), envelope.generation());
                final long earlyDeadline = System.nanoTime() + 120_000_000_000L;
                if (early) next.setCaptureAllowed(() -> System.nanoTime() < earlyDeadline
                        && calls.ownsCall(envelope.callId(), envelope.generation())
                        && CallRepository.earlyMediaEligible(envelope.callId())
                        && CallRepository.state(envelope.callId()) == android.telecom.Call.STATE_DIALING);
                next.setEarlyKeepaliveEnabled(earlyKeepalive);
                next.setHfpCoexistenceMode(hfpCoexistence);
                long resumeSeq = 0L;
                long resumeTs = 0L;
                if (!early) {
                    synchronized (mediaLifecycleLock) {
                        if (identity.equals(lastDownlinkIdentity) && lastDownlinkSequence > 0L) {
                            resumeSeq = lastDownlinkSequence;
                            resumeTs = lastDownlinkTimestamp;
                            BridgeLog.info("voble_media_resuming_seq seq=" + resumeSeq);
                        }
                    }
                }
                try {
                    next.attachTrial(trial);
                    next.prepare(identity, mediaKey, resumeSeq, resumeTs);
                } catch (java.net.ConnectException pcmDown) {
                    if (early) {
                        networkQueue.execute(() -> com.itamas.ItamasBridgeManager.ensureAudioBridgeReady(this));
                        return VoBLECallController.Result.failure("early_media_not_ready");
                    }
                    BridgeLog.info("voble_media_reviving_pcm_bridge");
                    networkQueue.execute(() -> com.itamas.ItamasBridgeManager.ensureAudioBridgeReady(this));
                    boolean started = false;
                    java.net.ConnectException lastErr = pcmDown;
                    for (int attempt = 0; attempt <= 10; attempt++) {
                        // Split the first connection-refused wait. Keep later retry deadlines.
                        long waitMs = attempt == 0 ? 20L : attempt == 1 ? 130L : 150L;
                        try { Thread.sleep(waitMs); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); throw pcmDown; }
                        int connRetryState = CallRepository.state(envelope.callId());
                        boolean connStateValid = connRetryState == android.telecom.Call.STATE_ACTIVE
                                || (ringingAnswerPrestart && connRetryState == android.telecom.Call.STATE_RINGING
                                    && CallRepository.isRemoteOwned(envelope.callId())
                                    && envelope.callId().equals(outgoingOwnedCallId));
                        if (destroyed || !calls.ownsCall(envelope.callId(), envelope.generation())
                                || !connStateValid) throw pcmDown;
                        if (attempt == 5) networkQueue.execute(() -> com.itamas.ItamasBridgeManager.ensureAudioBridgeReady(this));
                        try {
                            next.prepare(identity, mediaKey, resumeSeq, resumeTs);
                            started = true;
                            break;
                        } catch (java.net.ConnectException retryErr) {
                            lastErr = retryErr;
                        }
                    }
                    if (!started) throw lastErr;
                } catch (java.io.IOException handoffBusy) {
                    // Ringback retries are scheduled by iOS. Never delay full duplex behind them.
                    // On Android 13-15 MediaTek HALs where passive VOICE_DOWNLINK cannot record
                    // during STATE_DIALING, cap retries at 2 so BLE GATT isn't spammed 20+ times
                    // and iOS immediately prewarms full-duplex audio for STATE_ACTIVE.
                    if (early) {
                        String cid = envelope.callId() == null ? "" : envelope.callId();
                        if (!cid.equals(earlyMediaFailCallId)) {
                            earlyMediaFailCallId = cid;
                            earlyMediaIoFailures.set(0);
                        }
                        if (earlyMediaIoFailures.incrementAndGet() >= 2) {
                            BridgeLog.info("voble_early_media_unavailable_after_io_failure call_generation=" + envelope.generation());
                            return VoBLECallController.Result.failure("early_media_unavailable");
                        }
                        return VoBLECallController.Result.failure("early_media_not_ready");
                    }
                    // Unified bounded retry for SocketTimeoutException & SocketException (Connection reset)
                    // while PhoneAudioBridge's session gate or PSTN audio mode finishes settling on answer.
                    BridgeLog.info("voble_media_handoff_retry reason=" + handoffBusy.getClass().getSimpleName());
                    java.io.IOException lastIo = handoffBusy;
                    boolean started = false;
                    long[] delaysMs = {25L, 345L, 450L, 600L};
                    for (int retryIdx = 0; retryIdx < delaysMs.length; retryIdx++) {
                        long delayMs = delaysMs[retryIdx];
                        if (retryIdx == 1) {
                            networkQueue.execute(() -> com.itamas.ItamasBridgeManager.ensureAudioBridgeReady(this));
                        }
                        try { Thread.sleep(delayMs); }
                        catch (InterruptedException ie) { Thread.currentThread().interrupt(); throw handoffBusy; }
                        int ioRetryState = CallRepository.state(envelope.callId());
                        boolean ioStateValid = ioRetryState == android.telecom.Call.STATE_ACTIVE
                                || (ringingAnswerPrestart && ioRetryState == android.telecom.Call.STATE_RINGING
                                    && CallRepository.isRemoteOwned(envelope.callId())
                                    && envelope.callId().equals(outgoingOwnedCallId));
                        if (destroyed || !calls.ownsCall(envelope.callId(), envelope.generation())
                                || CallRepository.isLocallyOwnedOnAndroid(envelope.callId())
                                || !ioStateValid) {
                            throw handoffBusy;
                        }
                        try {
                            next.prepare(identity, mediaKey, resumeSeq, resumeTs);
                            started = true;
                            break;
                        } catch (java.io.IOException retryErr) {
                            lastIo = retryErr;
                        }
                    }
                    if (!started) throw lastIo;
                }
                synchronized (mediaLifecycleLock) {
                    synchronized (next) {
                        // Socket reads may complete after shutdownNow; publication
                        // and service teardown must share the same lifecycle lock.
                        SessionContext livePeer = session;
                        int liveState = CallRepository.state(envelope.callId());
                        boolean fullDuplexStateValid = liveState == android.telecom.Call.STATE_ACTIVE
                                || liveState == android.telecom.Call.STATE_HOLDING
                                || (ringingAnswerPrestart && liveState == android.telecom.Call.STATE_RINGING
                                    && CallRepository.isRemoteOwned(envelope.callId())
                                    && envelope.callId().equals(outgoingOwnedCallId));
                        if (destroyed || !next.prepared() || livePeer == null
                                || !deviceId.equals(livePeer.deviceId) || !channel.isReady(deviceId)
                                || !Arrays.equals(livePeer.sessionId, envelope.sessionId())
                                || (!early && !fullDuplexStateValid)
                                || CallRepository.isLocallyOwnedOnAndroid(envelope.callId())
                                || !calls.ownsCall(envelope.callId(), envelope.generation())
                                || (early && (!CallRepository.earlyMediaEligible(envelope.callId())
                                || CallRepository.state(envelope.callId()) != android.telecom.Call.STATE_DIALING))) {
                            next.close();
                            throw new java.io.IOException("Audio Bridge gateway stopped during startup");
                        }
                        // Workers need next's monitor for their first key snapshot.
                        // Publish before releasing that monitor so an immediate reply can be accepted.
                        try { next.activate(); }
                        catch (java.io.IOException | RuntimeException error) {
                            next.close();
                            throw error;
                        }
                        mediaIdentity = identity;
                        media = next;
                        if (CallRepository.callIDs().contains(envelope.callId())) {
                            if (!early) CallRepository.markRemoteOwned(envelope.callId());
                            RemoteAudioSessionRegistry.ownCall(next, envelope.callId());
                        }
                        RemoteAudioSessionRegistry.setVoBLE(true);
                        if (!early) com.itamas.iTamasInCallService.onRemoteMediaStarted(envelope.callId());
                    }
                }
                diagnostics = new VoBLEDiagnostics.Snapshot(
                        RuntimeMode.agentLabel(this), true, true,
                        hfpCoexistence ? "IMA-ADPCM/8000/40ms" : "G.711-mu/8000/mono",
                        0, 0, 0, "");
                publishDiagnostics();
                if (early) {
                    earlyMediaIoFailures.set(0);
                    earlyMediaFailCallId = "";
                    com.itamas.iTamasInCallService.reassertAudioSilence();
                }
                BridgeLog.info("voble_media_started call_generation=" + envelope.generation() + " hfp=" + hfpCoexistence);
                return VoBLECallController.Result.success(
                        early ? (earlyKeepalive ? "early_media_ready_keepalive_v1" : "early_media_ready_v1")
                              : (hfpCodecSupported ? "media_ready_hfp_v1" : "media_ready"));
            } finally {
                Arrays.fill(mediaKey, (byte) 0);
            }
        } catch (Exception error) {
            BridgeLog.error("voble_media_start_failed", error);
            return VoBLECallController.Result.failure("pcm_unavailable", error.getClass().getSimpleName());
        }
    }

    private void abandonRingingAnswer(String id, long generation) {
        if (destroyed || !calls.ownsCall(id, generation)) return;
        synchronized (mediaLifecycleLock) {
            if (!id.equals(outgoingOwnedCallId)
                    || CallRepository.state(id) != android.telecom.Call.STATE_RINGING) return;
            stopMedia(id, generation);
            sendAndroid11PrewarmSignal(false);
            CallRepository.cancelRemoteAnswer(id);
            releaseOutgoingControlOwner();
            BridgeLog.info("voble_answer_still_ringing ownership_released=true");
        }
    }

    private void releaseOutgoingControlOwner() {
        synchronized (mediaLifecycleLock) {
            if (outgoingOwnedCallId.isEmpty()) return;
            outgoingOwnedCallId = "";
            RemoteAudioSessionRegistry.releaseCall(outgoingControlOwner);
            if (media == null) {
                RemoteAudioSessionRegistry.setVoBLE(false);
            }
        }
    }

    private void stopMedia(String callId, long generation) {
        synchronized (mediaLifecycleLock) {
            VoBLEMediaSession.Identity identity = mediaIdentity;
            if (identity != null && callId != null && !callId.isEmpty()
                    && (!identity.callId().equals(callId) || identity.generation() != generation)) return;
            VoBLEMediaSession active = media;
            if (active != null && identity != null && !active.receiveOnly()) {
                com.itamas.iTamasInCallService.onRemoteMediaStopped(identity.callId());
            }
            if (active != null) RemoteAudioSessionRegistry.releaseCall(active);
            media = null;
            mediaIdentity = null;
            if (outgoingOwnedCallId.isEmpty()) {
                RemoteAudioSessionRegistry.setVoBLE(false);
            }
            if (active != null) {
                if (identity != null && !active.receiveOnly()) {
                    long nextSeq = active.nextDownlinkSequence();
                    long nextTs = active.nextDownlinkTimestamp();
                    if (nextSeq > 0L) {
                        lastDownlinkIdentity = identity;
                        lastDownlinkSequence = nextSeq;
                        lastDownlinkTimestamp = nextTs;
                    }
                }
                VoBLEMediaSession.Stats stats = active.stats();
                if (gatt != null && session != null) BridgeLog.info("voble_send_final early_keepalives=" + active.earlyKeepalives() + " " + gatt.audioSendSummary(session.deviceId));
                BridgeLog.info("voble_media_stopped receive_only=" + active.receiveOnly()
                        + " downlink_frames=" + stats.downlinkFrames()
                        + " uplink_frames=" + stats.uplinkFrames()
                        + " dropped_frames=" + stats.droppedFrames());
                diagnostics = new VoBLEDiagnostics.Snapshot(
                        RuntimeMode.agentLabel(this), session != null, false,
                        "G.711-mu/8000/mono", stats.downlinkFrames(), stats.uplinkFrames(),
                        stats.droppedFrames(), "");
                publishDiagnostics();
                active.close();
            }
        }
    }

    private void revokeLocalCredential() {
        SessionContext revokedSession = session;
        if (revokedSession != null) {
            RemoteAudioSessionRegistry.remoteOwnerLost(revokedSession.callId);
        }
        String identity = AndroidAgentIdentity.agentID(this);
        pairingManager.revoke(identity);
        for (String deviceId : peerIdentities.keySet()) {
            channel.revokeOwnerAndDisconnect(deviceId, () -> {
                VoBLEGattServer active = gatt;
                if (active != null) active.disconnectPeer(deviceId);
            });
        }
        releaseOutgoingControlOwner();
        peerIdentities.clear();
        session = null;
        clearPairingCode(this);
        stopMedia("", 0);
        diagnostics = VoBLEDiagnostics.idle(RuntimeMode.agentLabel(this));
        publishDiagnostics();
        BridgeLog.info("voble_pairing_cleared_locally");
    }

    private void revokeAuthenticatedPeer(String deviceId, String identity) {
        pairingManager.revoke(identity);
        channel.revokeOwner(deviceId);
        peerIdentities.remove(deviceId);
        SessionContext current = session;
        if (current != null && current.deviceId.equals(deviceId)) {
            releaseOutgoingControlOwner();
            RemoteAudioSessionRegistry.remoteOwnerLost(current.callId);
            session = null;
        }
        clearPairingCode(this);
        stopMedia("", 0);
        diagnostics = VoBLEDiagnostics.idle(RuntimeMode.agentLabel(this));
        publishDiagnostics();
        BridgeLog.info("voble_pairing_revoked_by_authenticated_peer");
    }

    private void publishDiagnostics() {
        VoBLEGattServer active = gatt;
        if (active == null) return;
        active.updateDiagnostics(new JSONObject(diagnostics.sanitizedFields())
                .toString().getBytes(StandardCharsets.UTF_8));
    }

    private boolean sendControl(
            String deviceId, byte[] sessionId, String callId, long generation,
            String command, JSONObject body) throws Exception {
        long timestamp = System.currentTimeMillis();
        body.put("timestamp_ms", timestamp);
        byte[] nonce = new byte[12];
        random.nextBytes(nonce);
        byte[] plaintext = body.toString().getBytes(StandardCharsets.UTF_8);
        String safeCallId = callId == null ? "" : callId;
        String identity = peerIdentities.get(deviceId);
        VoBLEPairingManager.EncryptedControl encrypted = pairingManager.encryptControlPayload(
                identity, sessionId, command, safeCallId, generation, nonce, plaintext);
        VoBLEProtocol.ControlEnvelope signed = new VoBLEProtocol.ControlEnvelope(
                command, safeCallId, generation,
                sessionId, nonce, encrypted.ciphertext(), encrypted.tag());
        byte[] signedBytes = VoBLEProtocol.encodeControl(signed);
        BridgeLog.info("voble_control_response_bytes bytes=" + signedBytes.length);
        boolean sent = gatt.indicateControl(deviceId, signedBytes, "peer_disconnecting".equals(command));
        BridgeLog.info("voble_control_response_enqueued sent=" + sent);
        return sent;
    }

    private void sendPairingError(String deviceId, String detail) {
        try {
            JSONObject response = new JSONObject().put("ok", false)
                    .put("error", detail == null ? "pairing_failed" : detail);
            gatt.indicatePairing(deviceId, response.toString().getBytes(StandardCharsets.UTF_8));
        } catch (Exception ignored) {}
    }

    private void sendPlainControlError(String deviceId, String code) {
        try {
            JSONObject response = new JSONObject().put("ok", false).put("code", code);
            gatt.indicateControl(deviceId, response.toString().getBytes(StandardCharsets.UTF_8));
        } catch (Exception error) {
            BridgeLog.info("voble_control_error_send_failed type=" + error.getClass().getSimpleName());
        }
    }

    private static String normalizeAction(String command) {
        return switch (command) {
            case "hangup" -> "end";
            default -> command;
        };
    }

    private static String base64(byte[] value) {
        return Base64.getUrlEncoder().withoutPadding().encodeToString(value);
    }

    private static byte[] decode(String value) { return Base64.getUrlDecoder().decode(value); }

    private boolean airplaneMode() {
        return android.provider.Settings.Global.getInt(getContentResolver(),
                android.provider.Settings.Global.AIRPLANE_MODE_ON, 0) != 0;
    }

    private void createNotificationChannel() {
        NotificationManager manager = getSystemService(NotificationManager.class);
        if (manager != null) manager.createNotificationChannel(new NotificationChannel(
                CHANNEL_ID, "iTamas Pairing", NotificationManager.IMPORTANCE_LOW));
    }

    private static void clearPairingCode(Context context) {
        pendingPairingCode = "";
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        if (manager != null) manager.cancel(PAIRING_NOTIFICATION_ID);
    }

    private void showPairingCode(String sas) {
        if (sas == null || sas.isEmpty()) { clearPairingCode(this); return; }
        createNotificationChannel();
        pendingPairingCode = sas;
        NotificationManager manager = getSystemService(NotificationManager.class);
        if (manager == null) return;
        boolean fa = com.itamas.AppLocalization.isPersian();
        String formattedCode = com.itamas.MainScreenPresentation.formatLocalizedPairingCode(pendingPairingCode);
        String codeText = "--- ---".equals(formattedCode)
                ? com.itamas.AppLocalization.localizedDigits(pendingPairingCode)
                : formattedCode;
        manager.notify(PAIRING_NOTIFICATION_ID, new Notification.Builder(this, CHANNEL_ID)
                .setSmallIcon(getResources().getIdentifier("itamas_notification", "drawable", getPackageName()))
                .setContentTitle(fa ? "جفت‌سازی بلوتوث آی‌تماس" : "iTamas Bluetooth Pairing")
                .setContentText(fa
                        ? ("کد امنیتی: \u2066" + codeText + "\u2069 · در آیفون وارد کنید")
                        : ("Security Code: " + codeText + " · Enter on iPhone"))
                .setGroup(com.itamas.BridgeNotification.GROUP)
                .setOnlyAlertOnce(true)
                .setTimeoutAfter(120_000L)
                .setOngoing(true).build());
    }

    private void showReadyNotification() {
        clearPairingCode(this);
        com.itamas.BridgeNotification.refreshPinnedWidgetForced(this);
    }

    private static final Object FIND_PHONE_LOCK = new Object();
    private static android.media.AudioTrack findPhoneTrack;
    private static android.media.ToneGenerator findPhoneToneGen;
    private static android.media.AudioFocusRequest findPhoneFocusReq;
    private static android.os.PowerManager.WakeLock findPhoneWakeLock;
    private static android.os.Handler findPhoneHandler;
    private static Runnable findPhoneAutoStop;
    private static int findPhoneSavedAlarmVol = -1;
    private static short[] findPhonePingPcmCache;

    private static short[] buildFindPhonePingPcm() {
        if (findPhonePingPcmCache != null) return findPhonePingPcmCache;
        final int sr = 44_100;
        final double totalSec = 1.55;
        final int totalSamples = (int) (sr * totalSec);
        double[] mix = new double[totalSamples];

        // 3 bright resonant Find-My-style sonar chime pulses that cut clearly through bags/pockets
        final double[][] pulses = {
                {0.00, 0.34, 1318.5, 2637.0, 1975.5}, // E6 shimmer
                {0.38, 0.34, 1568.0, 3136.0, 2349.3}, // G6 shimmer
                {0.76, 0.76, 2093.0, 1046.5, 3136.0}  // C7 resonant bell tail
        };
        for (double[] p : pulses) {
            int start = (int) (p[0] * sr);
            int len = Math.min(totalSamples - start, (int) (p[1] * sr));
            double f1 = p[2], f2 = p[3], f3 = p[4];
            double decay = p[1] * 0.38;
            for (int i = 0; i < len; i++) {
                double t = i / (double) sr;
                double attack = 1.0 - Math.exp(-t / 0.0035);
                double env = attack * Math.exp(-t / decay);
                if (i > len - 600) {
                    env *= Math.max(0.0, (len - i) / 600.0);
                }
                double wave = 0.62 * Math.sin(2.0 * Math.PI * f1 * t)
                        + 0.28 * Math.sin(2.0 * Math.PI * f2 * t) * Math.exp(-t / (decay * 0.65))
                        + 0.22 * Math.sin(2.0 * Math.PI * f3 * t) * Math.exp(-t / (decay * 0.50));
                mix[start + i] += wave * env;
            }
        }
        double peak = 0.0;
        for (double v : mix) {
            double a = Math.abs(v);
            if (a > peak) peak = a;
        }
        double scale = peak > 1e-6 ? (0.95 / peak) : 1.0;
        short[] pcm = new short[totalSamples];
        for (int i = 0; i < totalSamples; i++) {
            double s = Math.tanh(mix[i] * scale * 1.15) / Math.tanh(1.15) * 0.94;
            int val = (int) Math.round(s * 32767.0);
            if (val > 32767) val = 32767;
            else if (val < -32768) val = -32768;
            pcm[i] = (short) val;
        }
        findPhonePingPcmCache = pcm;
        return pcm;
    }

    public static String startFindPhoneAlert(android.content.Context context) {
        if (context == null) return "no_context";
        android.content.Context app = context.getApplicationContext();
        synchronized (FIND_PHONE_LOCK) {
            try {
                android.media.AudioManager am = app.getSystemService(android.media.AudioManager.class);
                if (am != null) {
                    int mode = am.getMode();
                    if (mode == android.media.AudioManager.MODE_IN_CALL || mode == 4 || mode == 5) {
                        return "in_call";
                    }
                }
            } catch (Throwable ignored) { }

            // Stop any previous ping track without restoring volume yet so rapid taps stay seamless
            releaseFindPhonePlayersLocked();
            if (findPhoneHandler != null && findPhoneAutoStop != null) {
                findPhoneHandler.removeCallbacks(findPhoneAutoStop);
                findPhoneAutoStop = null;
            }

            try {
                android.os.PowerManager pm = app.getSystemService(android.os.PowerManager.class);
                if (pm != null) {
                    if (findPhoneWakeLock == null) {
                        findPhoneWakeLock = pm.newWakeLock(
                                android.os.PowerManager.PARTIAL_WAKE_LOCK, "iTamas:FindPhonePing");
                        findPhoneWakeLock.setReferenceCounted(false);
                    }
                    findPhoneWakeLock.acquire(3_500L);
                }
            } catch (Throwable ignored) { }

            android.media.AudioAttributes alarmAttrs = new android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_ALARM)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build();

            try {
                android.media.AudioManager am = app.getSystemService(android.media.AudioManager.class);
                if (am != null) {
                    int maxVol = am.getStreamMaxVolume(android.media.AudioManager.STREAM_ALARM);
                    int curVol = am.getStreamVolume(android.media.AudioManager.STREAM_ALARM);
                    int targetVol = Math.max(1, (int) Math.round(maxVol * 0.85));
                    if (curVol < targetVol) {
                        if (findPhoneSavedAlarmVol < 0) {
                            findPhoneSavedAlarmVol = curVol;
                        }
                        try { am.setStreamVolume(android.media.AudioManager.STREAM_ALARM, targetVol, 0); }
                        catch (Throwable ignored) { }
                    }
                    if (android.os.Build.VERSION.SDK_INT >= 26) {
                        findPhoneFocusReq = new android.media.AudioFocusRequest.Builder(
                                android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                                .setAudioAttributes(alarmAttrs)
                                .build();
                        try { am.requestAudioFocus(findPhoneFocusReq); } catch (Throwable ignored) { }
                    }
                }
            } catch (Throwable ignored) { }

            boolean played = false;
            try {
                short[] pcm = buildFindPhonePingPcm();
                int byteLen = pcm.length * 2;
                android.media.AudioFormat fmt = new android.media.AudioFormat.Builder()
                        .setSampleRate(44_100)
                        .setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(android.media.AudioFormat.CHANNEL_OUT_MONO)
                        .build();
                android.media.AudioTrack track = new android.media.AudioTrack.Builder()
                        .setAudioAttributes(alarmAttrs)
                        .setAudioFormat(fmt)
                        .setTransferMode(android.media.AudioTrack.MODE_STATIC)
                        .setBufferSizeInBytes(byteLen)
                        .build();
                if (track.getState() == android.media.AudioTrack.STATE_INITIALIZED) {
                    int written = track.write(pcm, 0, pcm.length);
                    if (written > 0) {
                        track.setVolume(android.media.AudioTrack.getMaxVolume());
                        track.play();
                        findPhoneTrack = track;
                        played = true;
                    } else {
                        track.release();
                    }
                } else {
                    track.release();
                }
            } catch (Throwable err) {
                BridgeLog.error("find_phone_track_failed", err);
            }

            if (!played) {
                try {
                    android.media.ToneGenerator tg = new android.media.ToneGenerator(
                            android.media.AudioManager.STREAM_ALARM, 100);
                    tg.startTone(android.media.ToneGenerator.TONE_PROP_BEEP2, 1_400);
                    findPhoneToneGen = tg;
                    played = true;
                } catch (Throwable ignored) { }
            }

            if (findPhoneHandler == null) {
                findPhoneHandler = new android.os.Handler(android.os.Looper.getMainLooper());
            }
            findPhoneAutoStop = () -> stopFindPhoneAlert(app);
            findPhoneHandler.postDelayed(findPhoneAutoStop, 1_900L);
            BridgeLog.info("find_phone_ping played=" + played);
            return played ? "pinged" : "audio_unavailable";
        }
    }

    public static void stopFindPhoneAlert(android.content.Context context) {
        android.content.Context app = context == null ? null : context.getApplicationContext();
        synchronized (FIND_PHONE_LOCK) {
            stopFindPhoneAlertLocked(app);
        }
    }

    private static void releaseFindPhonePlayersLocked() {
        if (findPhoneTrack != null) {
            try { findPhoneTrack.pause(); } catch (Throwable ignored) { }
            try { findPhoneTrack.flush(); } catch (Throwable ignored) { }
            try { findPhoneTrack.stop(); } catch (Throwable ignored) { }
            try { findPhoneTrack.release(); } catch (Throwable ignored) { }
            findPhoneTrack = null;
        }
        if (findPhoneToneGen != null) {
            try { findPhoneToneGen.stopTone(); } catch (Throwable ignored) { }
            try { findPhoneToneGen.release(); } catch (Throwable ignored) { }
            findPhoneToneGen = null;
        }
    }

    private static void stopFindPhoneAlertLocked(android.content.Context app) {
        if (findPhoneHandler != null && findPhoneAutoStop != null) {
            findPhoneHandler.removeCallbacks(findPhoneAutoStop);
            findPhoneAutoStop = null;
        }
        releaseFindPhonePlayersLocked();
        if (app != null) {
            try {
                android.media.AudioManager am = app.getSystemService(android.media.AudioManager.class);
                if (am != null) {
                    if (findPhoneFocusReq != null && android.os.Build.VERSION.SDK_INT >= 26) {
                        try { am.abandonAudioFocusRequest(findPhoneFocusReq); } catch (Throwable ignored) { }
                        findPhoneFocusReq = null;
                    }
                    if (findPhoneSavedAlarmVol >= 0) {
                        am.setStreamVolume(android.media.AudioManager.STREAM_ALARM, findPhoneSavedAlarmVol, 0);
                    }
                }
            } catch (Throwable ignored) { }
        }
        findPhoneSavedAlarmVol = -1;
        if (findPhoneWakeLock != null) {
            try {
                if (findPhoneWakeLock.isHeld()) findPhoneWakeLock.release();
            } catch (Throwable ignored) { }
        }
    }

    @Override public void onDestroy() {
        mainHandler.removeCallbacks(verifyBluetoothRestart);
        stopFindPhoneAlert(this);
        synchronized (mediaLifecycleLock) {
            destroyed = true;
            SessionContext endingSession = session;
            releaseOutgoingControlOwner();
            if (endingSession != null) {
                RemoteAudioSessionRegistry.remoteOwnerLost(endingSession.callId);
                session = null;
            }
            stopMedia("", 0);
        }
        stopRemoteRelayMedia();
        if (instance == this) instance = null;
        SimSlotJson.stopDisplayListeners();
        START_GATE.destroyed(this);
        clearPairingCode(this);
        diagnostics = VoBLEDiagnostics.idle(RuntimeMode.agentLabel(this));
        clearAdvertisingRetry();
        try {
            unregisterReceiver(bluetoothStateReceiver);
        } catch (RuntimeException ignored) {
            // Already unregistered by the platform during shutdown.
        }
        if (incomingSmsReceiverRegistered) {
            try { unregisterReceiver(incomingSmsReceiver); } catch (RuntimeException ignored) { }
            incomingSmsReceiverRegistered = false;
        }
        if (smsInboxObserverRegistered) {
            try { getContentResolver().unregisterContentObserver(smsInboxObserver); } catch (RuntimeException ignored) { }
            smsInboxObserverRegistered = false;
        }
        mainHandler.removeCallbacks(scanSmsInboxRunnable);
        cancelDozeHeartbeatAlarm();
        if (dozeHeartbeatReceiverRegistered) {
            try { unregisterReceiver(dozeHeartbeatReceiver); } catch (RuntimeException ignored) { }
            dozeHeartbeatReceiverRegistered = false;
        }
        unregisterInstantMetricsObservers();
        releaseCallWakeLock();
        controlQueue.shutdownNow();
        telecomQueue.shutdownNow();
        callMediaExecutor.shutdownNow();
        historyQueue.shutdownNow();
        networkQueue.shutdownNow();
        metricsPushScheduler.shutdownNow();
        mediaQueue.shutdownNow();
        if (gatt != null) gatt.close();
        super.onDestroy();
    }
}
