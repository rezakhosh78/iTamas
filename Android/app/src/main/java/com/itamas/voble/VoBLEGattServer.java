package com.itamas.voble;

import android.Manifest;
import android.annotation.SuppressLint;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothGattServerCallback;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertiseSettings;
import android.bluetooth.le.AdvertisingSet;
import android.bluetooth.le.AdvertisingSetCallback;
import android.bluetooth.le.AdvertisingSetParameters;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.ParcelUuid;

import com.itamas.AndroidAgentIdentity;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.ArrayDeque;
import java.util.HashSet;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.ConcurrentHashMap;

public final class VoBLEGattServer implements AutoCloseable {
    public interface Listener {
        void onPairingWrite(String deviceId, byte[] value);
        void onControlWrite(String deviceId, byte[] value);
        void onAudioWrite(String deviceId, byte[] value);
        void onDisconnected(String deviceId);
        default void onAdvertisingReady() {}
        default void onAdvertisingFailed(int code) {}
    }

    public static final UUID SERVICE_UUID = UUID.fromString("7e57a000-7a17-4d9f-9a3c-41a17b1e0001");
    public static final UUID CAPABILITY_UUID = UUID.fromString("7e57a001-7a17-4d9f-9a3c-41a17b1e0001");
    public static final UUID PAIRING_UUID = UUID.fromString("7e57a002-7a17-4d9f-9a3c-41a17b1e0001");
    public static final UUID CONTROL_RX_UUID = UUID.fromString("7e57a003-7a17-4d9f-9a3c-41a17b1e0001");
    public static final UUID CONTROL_TX_UUID = UUID.fromString("7e57a004-7a17-4d9f-9a3c-41a17b1e0001");
    public static final UUID AUDIO_UPLINK_UUID = UUID.fromString("7e57a005-7a17-4d9f-9a3c-41a17b1e0001");
    public static final UUID AUDIO_DOWNLINK_UUID = UUID.fromString("7e57a006-7a17-4d9f-9a3c-41a17b1e0001");
    public static final UUID DIAGNOSTICS_UUID = UUID.fromString("7e57a007-7a17-4d9f-9a3c-41a17b1e0001");
    private static final UUID CCCD_UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    /** Bluetooth 5.1 Robust Caching ATT error (Database Out of Sync). */
    private static final int GATT_DATABASE_OUT_OF_SYNC = 0x12;

    private final Context context;
    private final Listener listener;
    private final VoBLEControlChannel channel;
    private final Map<String, BluetoothDevice> devices = new ConcurrentHashMap<>();
    private final Map<String, Integer> negotiatedMtus = new ConcurrentHashMap<>();
    private final Map<String, Long> lastPeerActivityAt = new ConcurrentHashMap<>();
    private final Map<String, Integer> lastIndicationRttMs = new ConcurrentHashMap<>();
    private final Map<String, ArrayDeque<Outbound>> outbound = new ConcurrentHashMap<>();
    private final Set<String> sending = new HashSet<>();
    private final Set<String> audioBatchPeers = new HashSet<>();
    private final Map<String, Integer> sentFragmentCounts = new HashMap<>();
    private final Map<String, Long> sendingStartedAtNanos = new HashMap<>();
    private static final long IN_FLIGHT_STALL_TIMEOUT_NANOS = 300_000_000L;
    private final Map<String, AudioSendStats> audioSendStats = new HashMap<>();
    private static final class AudioSendStats {
        long attempts, accepted, queueFull, notSubscribed, previousFailure, sendRejected;
        long callbacks, callbackErrors, callbackNanos, maxCallbackNanos, callbacksOver40ms;
        long sentAtNanos, lastLogNanos;
        boolean audioInFlight;
        int lastStatus;
    }

    private AudioSendStats audioStats(String deviceId) {
        return audioSendStats.computeIfAbsent(deviceId, ignored -> new AudioSendStats());
    }

    public synchronized String audioSendSummary(String deviceId) {
        AudioSendStats s = audioSendStats.get(deviceId);
        if (s == null) return "available=false";
        return "attempts=" + s.attempts + " accepted=" + s.accepted + " queue_full=" + s.queueFull
                + " not_subscribed=" + s.notSubscribed + " previous_failure=" + s.previousFailure
                + " send_rejected=" + s.sendRejected + " callbacks=" + s.callbacks
                + " callback_errors=" + s.callbackErrors + " last_status=" + s.lastStatus
                + " callback_avg_ms=" + (s.callbacks == 0 ? 0 : s.callbackNanos / s.callbacks / 1_000_000)
                + " callback_max_ms=" + s.maxCallbackNanos / 1_000_000
                + " callbacks_over_40ms=" + s.callbacksOver40ms
                + " queued_fragments=" + (outbound.containsKey(deviceId) ? outbound.get(deviceId).size() : 0)
                + " in_flight=" + sending.contains(deviceId);
    }

    private void logAudioSendStats(String deviceId, AudioSendStats s) {
        long now = System.nanoTime();
        if (now - s.lastLogNanos < 2_000_000_000L) return;
        s.lastLogNanos = now;
        com.itamas.BridgeLog.info("voble_send_stats " + audioSendSummary(deviceId));
    }
    private final Set<String> notificationFailures = new HashSet<>();
    private final Map<String, VoBLEProtocol.MessageReassembler> inbound = new ConcurrentHashMap<>();
    private final AtomicInteger messageIds = new AtomicInteger();
    private BluetoothAdapter adapter;
    private BluetoothGattServer server;
    private BluetoothGattCharacteristic pairing;
    private BluetoothGattCharacteristic controlTx;
    private BluetoothGattCharacteristic audioDownlink;
    private BluetoothGattCharacteristic diagnostics;
    private AdvertiseCallback advertiseCallback;
    private AdvertisingSetCallback advertisingSetCallback;
    private String previousAdapterName;
    private boolean adapterNameChanged;
    private boolean includeAdvertisedName = true;
    private long generation;
    private long registeredGeneration = -1L;
    // Empty placeholder service toggled by Services Nudge (exact iTell BridgeService.z4 pattern).
    private static final UUID NUDGE_PLACEHOLDER_UUID =
            UUID.fromString("7e57a000-7a17-4d9f-9a3c-41a17b1e00f0");
    private static final String PEER_PREFS = "itamas_voble_peer_prefs";
    private static final String KEY_LAST_AUTH_PEER = "last_authenticated_peer_addr";
    private static final String KEY_LAST_PAIRING_HANDLE = "gatt_pairing_handle";
    private static final String KEY_LAST_SECURE_PAIRING_HANDLE = "gatt_pairing_handle_secure";
    private int currentPairingHandle = -1;
    private boolean handleShiftedSinceSecure = false;
    private BluetoothGattService activeService;
    private BluetoothGattService pendingServiceChangedTrigger;
    private long lastServiceChangedAt;
    private long lastAdvertisingStartedAt;
    private long lastProactiveConnectAt;
    private long lastServerReopenAt;
    private boolean advertisingRestartPending;
    private static final long IDLE_ADVERTISING_REFRESH_MS = 3L * 60L * 1_000L;
    private static final long ZOMBIE_PEER_GRACE_MS = 15_000L;
    // Allow two confirmed 25-second heartbeats when the OS peer list is incomplete.
    private static final long READY_PEER_GRACE_MS = 60_000L;
    private volatile boolean postBluetoothToggle;
    private volatile String lastAuthenticatedPeerAddr;
    private final Map<String, Long> lastValidHandshakeAt = new ConcurrentHashMap<>();
    private final Map<String, Integer> pairingSendRetries = new ConcurrentHashMap<>();
    private final Map<String, Integer> consecutiveStaleKicks = new ConcurrentHashMap<>();
    private int shortUnauthDropCount;
    private long shortUnauthDropWindowStart;

    public void markBluetoothToggled() {
        postBluetoothToggle = true;
        lastProactiveConnectAt = 0L;
    }

    public synchronized boolean hasReadyPeer() {
        return server != null && channel.hasReadyOwner();
    }

    public synchronized boolean hasFreshActiveLink() {
        return server != null && !devices.isEmpty();
    }

    public synchronized void markAuthenticated(String deviceId) {
        if (deviceId == null || deviceId.isEmpty()) return;
        lastAuthenticatedPeerAddr = deviceId;
        consecutiveStaleKicks.remove(deviceId);
        fastBondDropCounts.remove(deviceId);
        shortUnauthDropCount = 0;
        shortUnauthDropWindowStart = 0L;
        lastValidHandshakeAt.put(deviceId, android.os.SystemClock.elapsedRealtime());
        handleShiftedSinceSecure = false;
        postBluetoothToggle = false;
        // Request LE 2M PHY (iTell pattern) to double BLE audio throughput and halve 2.4GHz airtime!
        if (Build.VERSION.SDK_INT >= 26 && server != null && adapter != null && hasBluetoothPermissions()) {
            try {
                if (adapter.isLe2MPhySupported()) {
                    BluetoothDevice peer = devices.get(deviceId);
                    if (peer != null) {
                        server.setPreferredPhy(peer,
                                BluetoothDevice.PHY_LE_2M_MASK,
                                BluetoothDevice.PHY_LE_2M_MASK,
                                BluetoothDevice.PHY_OPTION_NO_PREFERRED);
                    }
                }
            } catch (Throwable ignored) { }
        }
        try {
            android.content.SharedPreferences.Editor ed = context
                    .getSharedPreferences(PEER_PREFS, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_LAST_AUTH_PEER, deviceId);
            if (currentPairingHandle >= 0) {
                ed.putInt(KEY_LAST_SECURE_PAIRING_HANDLE, currentPairingHandle);
            }
            ed.apply();
        } catch (Throwable ignored) { }
    }

    private String rememberedPeerAddress() {
        String cached = lastAuthenticatedPeerAddr;
        if (cached != null && !cached.isEmpty()) return cached;
        try {
            String stored = context.getSharedPreferences(PEER_PREFS, Context.MODE_PRIVATE)
                    .getString(KEY_LAST_AUTH_PEER, "");
            if (stored != null && !stored.isEmpty()) {
                lastAuthenticatedPeerAddr = stored;
                return stored;
            }
        } catch (Throwable ignored) { }
        return "";
    }

    private final Map<String, Long> peerConnectedAt = new ConcurrentHashMap<>();
    private final Map<String, Integer> fastBondDropCounts = new ConcurrentHashMap<>();

    // Up to 80 ms of audio, including the in-flight packet. Keep the next
    // frame queued so onNotificationSent can feed the stack immediately rather
    // than waiting for the PCM producer's 5 ms retry (which can miss a BLE event).
    private static final int MAX_QUEUED_AUDIO_FRAMES = 10;
    private record Outbound(BluetoothGattCharacteristic characteristic, byte[] value,
                            boolean confirm, boolean packetEnd) {}

    public VoBLEGattServer(Context context, Listener listener, VoBLEControlChannel channel) {
        this.context = context.getApplicationContext();
        this.listener = listener;
        this.channel = channel;
    }

    @SuppressLint("MissingPermission")
    public synchronized boolean start() {
        if (!hasBluetoothPermissions()) return false;
        if (server != null) return true;
        BluetoothManager manager = context.getSystemService(BluetoothManager.class);
        adapter = manager == null ? null : manager.getAdapter();
        if (adapter == null || !adapter.isEnabled() || adapter.getBluetoothLeAdvertiser() == null) return false;
        long token = ++generation;
        try {
            server = manager.openGattServer(context, callback(token));
            if (server == null) { failStart(-1); return false; }
            // Match iTell (BridgeService.Q4): never call clearServices() on a freshly opened server.
            BluetoothGattService service = createService();
            activeService = service;
            if (!server.addService(service)) { activeService = null; failStart(-2); return false; }
            // addService only queues registration. Some stacks lose the callback
            // during a rapid radio cycle. Never close a newer or ready session.
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                synchronized (VoBLEGattServer.this) {
                    if (!isCurrent(token) || registeredGeneration == token || hasReadyPeer()) return;
                    com.itamas.BridgeLog.info("voble_gatt_registration_timeout");
                    failStart(-6);
                }
            }, 8_000L);
            return true;
        } catch (RuntimeException error) {
            com.itamas.BridgeLog.info("voble_gatt_start_exception type=" + error.getClass().getSimpleName());
            failStart(-3);
            return false;
        }
    }

    @SuppressLint("MissingPermission")
    private synchronized void advertise(long token) {
        if (server == null || generation != token || advertiseCallback != null || advertisingSetCallback != null) return;
        applyAdvertisingName();
        android.bluetooth.le.BluetoothLeAdvertiser advertiser = adapter == null ? null : adapter.getBluetoothLeAdvertiser();
        if (advertiser == null) { failStart(-5); return; }
        AdvertiseData data = new AdvertiseData.Builder()
                .setIncludeDeviceName(false)
                .addServiceUuid(new ParcelUuid(SERVICE_UUID)).build();
        AdvertiseData scanResponse = new AdvertiseData.Builder()
                .setIncludeDeviceName(includeAdvertisedName).build();

        // Primary path (iTell-aligned): standard startAdvertising preserves the adapter's
        // IRK-resolvable BLE identity so iOS AccessorySetupKit & CBConnectPeripheralOptionEnableAutoReconnect
        // recognize the exact same paired Android device across Bluetooth off/on cycles!
        AdvertiseSettings settings = new AdvertiseSettings.Builder()
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
                .setConnectable(true).setTimeout(0).setTxPowerLevel(
                        AdvertiseSettings.ADVERTISE_TX_POWER_HIGH).build();
        advertiseCallback = new AdvertiseCallback() {
            @Override public void onStartSuccess(AdvertiseSettings ignored) {
                synchronized (VoBLEGattServer.this) {
                    if (!isCurrent(token)) return;
                    lastAdvertisingStartedAt = android.os.SystemClock.elapsedRealtime();
                }
                com.itamas.BridgeLog.info("voble_gatt_advertising_ready");
                listener.onAdvertisingReady();
            }
            @Override public void onStartFailure(int code) {
                synchronized (VoBLEGattServer.this) {
                    if (!isCurrent(token)) return;
                    advertiseCallback = null;
                    if (includeAdvertisedName && code == AdvertiseCallback.ADVERTISE_FAILED_DATA_TOO_LARGE) {
                        includeAdvertisedName = false;
                        com.itamas.BridgeLog.info("voble_gatt_advertising_name_too_large");
                        advertise(token);
                        return;
                    }
                    com.itamas.BridgeLog.info("voble_gatt_advertising_primary_fallback code=" + code);
                    advertiseSetFallbackLocked(token, data, scanResponse);
                }
            }
        };
        try {
            advertiser.startAdvertising(settings, data, scanResponse, advertiseCallback);
        } catch (RuntimeException error) {
            advertiseCallback = null;
            com.itamas.BridgeLog.info("voble_gatt_advertising_exception type=" + error.getClass().getSimpleName());
            advertiseSetFallbackLocked(token, data, scanResponse);
        }
    }

    @SuppressLint("MissingPermission")
    private synchronized void advertiseSetFallbackLocked(long token, AdvertiseData data, AdvertiseData scanResponse) {
        if (server == null || generation != token || advertisingSetCallback != null) return;
        android.bluetooth.le.BluetoothLeAdvertiser advertiser = adapter == null ? null : adapter.getBluetoothLeAdvertiser();
        if (advertiser == null) { failStart(-5); return; }
        AdvertisingSetParameters setParams = new AdvertisingSetParameters.Builder()
                .setLegacyMode(true)
                .setConnectable(true)
                .setScannable(true)
                .setInterval(AdvertisingSetParameters.INTERVAL_LOW)
                .setTxPowerLevel(AdvertisingSetParameters.TX_POWER_HIGH)
                .build();
        AdvertisingSetCallback setCb = new AdvertisingSetCallback() {
            @Override public void onAdvertisingSetStarted(AdvertisingSet advertisingSet, int txPower, int status) {
                synchronized (VoBLEGattServer.this) {
                    if (!isCurrent(token)) {
                        try {
                            if (adapter != null && adapter.getBluetoothLeAdvertiser() != null) {
                                adapter.getBluetoothLeAdvertiser().stopAdvertisingSet(this);
                            }
                        } catch (RuntimeException ignored) { }
                        return;
                    }
                    if (status == AdvertisingSetCallback.ADVERTISE_SUCCESS) {
                        lastAdvertisingStartedAt = android.os.SystemClock.elapsedRealtime();
                        com.itamas.BridgeLog.info("voble_gatt_advertising_set_ready");
                        listener.onAdvertisingReady();
                        return;
                    }
                    advertisingSetCallback = null;
                    com.itamas.BridgeLog.info("voble_gatt_advertising_failed code=" + status);
                    close();
                }
                listener.onAdvertisingFailed(status);
            }
            @Override public void onAdvertisingSetStopped(AdvertisingSet advertisingSet) {
                synchronized (VoBLEGattServer.this) {
                    if (advertisingSetCallback == this) advertisingSetCallback = null;
                }
            }
        };
        advertisingSetCallback = setCb;
        try {
            advertiser.startAdvertisingSet(setParams, data, scanResponse, null, null, setCb);
        } catch (RuntimeException error) {
            advertisingSetCallback = null;
            com.itamas.BridgeLog.info("voble_gatt_advertising_set_exception type=" + error.getClass().getSimpleName());
            failStart(-4);
        }
    }

    @SuppressLint("MissingPermission")
    private synchronized void applyAdvertisingName() {
        if (adapter == null || adapterNameChanged) return;
        String model = advertisingName();
        if (model.isEmpty()) return;
        try {
            String current = adapter.getName();
            if (model.equals(current)) return;
            previousAdapterName = current;
            if (adapter.setName(model)) {
                adapterNameChanged = true;
                com.itamas.BridgeLog.info("voble_adapter_name_set name=" + model);
            }
        } catch (SecurityException error) {
            com.itamas.BridgeLog.info("voble_adapter_name_rejected");
        }
    }

    /**
     * A 128-bit service UUID (18 bytes) and flags leave only eight bytes for the
     * GAP name in a legacy advertising packet. Use a compact form of the custom
     * Android device name; the full value is sent in authenticated device info.
     */
    private String advertisingName() {
        return "iTamas";
    }

    @SuppressLint("MissingPermission")
    private synchronized void restoreAdvertisingName() {
        if (!adapterNameChanged || adapter == null) return;
        String previous = previousAdapterName;
        previousAdapterName = null;
        adapterNameChanged = false;
        if (previous == null || previous.isEmpty()) return;
        try {
            if (adapter.isEnabled() && adapter.setName(previous)) {
                com.itamas.BridgeLog.info("voble_adapter_name_restored");
            }
        } catch (RuntimeException ignored) {
            com.itamas.BridgeLog.info("voble_adapter_name_restore_rejected");
        }
    }

    private synchronized boolean isCurrent(long token) { return server != null && generation == token; }

    public boolean hasBluetoothPermissions() {
        return Build.VERSION.SDK_INT < 31
                || (context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)
                    == PackageManager.PERMISSION_GRANTED
                && context.checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE)
                    == PackageManager.PERMISSION_GRANTED);
    }

    @SuppressLint("MissingPermission")
    public boolean indicatePairing(String deviceId, byte[] value) {
        return enqueueMessage(deviceId, pairing, value, VoBLEProtocol.MESSAGE_PAIRING, true, false);
    }

    @SuppressLint("MissingPermission")
    public synchronized void disconnectPeer(String deviceId) {
        BluetoothDevice device = devices.get(deviceId);
        if (server != null && device != null && hasBluetoothPermissions()) {
            server.cancelConnection(device);
        }
    }

    @SuppressLint("MissingPermission")
    public boolean indicateControl(String deviceId, byte[] value) {
        return indicateControl(deviceId, value, false);
    }

    boolean indicateControl(String deviceId, byte[] value, boolean shuttingDown) {
        // On iOS CoreBluetooth background restore/reconnect, controlTX.isNotifying can already be
        // cached true so iOS skips re-writing the CCCD over the air. Once the peer passed full
        // ECDH+HMAC authentication (channel.owns(deviceId)), auto-heal control subscription so
        // dial/device_info responses NEVER drop and trigger Bluetooth timeout!
        if (!channel.isControlSubscribed(deviceId)) {
            if (!channel.owns(deviceId)) return false;
            channel.subscribeControl(deviceId);
            com.itamas.BridgeLog.info("voble_control_subscription_auto_healed_outbound");
        }
        return enqueueMessage(deviceId, controlTx, value, VoBLEProtocol.MESSAGE_CONTROL, true, shuttingDown);
    }

    @SuppressLint("MissingPermission")
    public boolean notifyAudio(String deviceId, byte[] value) {
        return channel.isAudioSubscribed(deviceId) && enqueue(deviceId, audioDownlink, List.of(value), false);
    }

    @SuppressLint("MissingPermission")
    public synchronized boolean notifyAudioPacket(
            String deviceId, VoBLEProtocol.AudioPacket packet) {
        AudioSendStats stats = audioStats(deviceId);
        logAudioSendStats(deviceId, stats);
        stats.attempts++;
        if (!channel.isAudioSubscribed(deviceId) || !devices.containsKey(deviceId)) {
            stats.notSubscribed++; return false;
        }
        if (notificationFailures.remove(deviceId)) { stats.previousFailure++; return false; }
        recoverStalledInFlightLocked(deviceId);
        ArrayDeque<Outbound> queue = outbound.get(deviceId);
        if (queue != null) {
            long queuedAudio = queue.stream().filter(
                    value -> value.characteristic == audioDownlink && value.packetEnd).count();
            if (queuedAudio >= MAX_QUEUED_AUDIO_FRAMES) {
                // Real-time voice (iTell pattern): drop oldest queued audio frame rather than
                // rejecting newest so downlink stays fresh and never builds delay.
                if (!dropOldestQueuedAudioFrameLocked(deviceId, queue)) {
                    stats.queueFull++;
                    return false;
                }
            }
        }
        int packetLength = Math.min(512, Math.max(20, negotiatedMtus.getOrDefault(deviceId, 23) - 3));
        List<byte[]> fragments = VoBLEProtocol.encodeAudioFragments(packet, packetLength);
        boolean accepted = enqueue(deviceId, audioDownlink, fragments, false);
        if (accepted) stats.accepted++;
        return accepted;
    }

    // Called only after authenticated media-start admission. Old clients never
    // opt in and continue receiving one protocol fragment per ATT notification.
    public synchronized void setAudioBatching(String deviceId, boolean enabled) {
        audioSendStats.put(deviceId, new AudioSendStats());
        if (enabled && devices.containsKey(deviceId)) audioBatchPeers.add(deviceId);
        else audioBatchPeers.remove(deviceId);
    }

    public int negotiatedMtu(String deviceId) {
        return negotiatedMtus.getOrDefault(deviceId, 23);
    }

    public int lastLinkLatencyMs(String deviceId) {
        if (deviceId == null) return -1;
        Integer ms = lastIndicationRttMs.get(deviceId);
        return ms == null ? -1 : ms;
    }

    public long lastActivityAgeMs(String deviceId) {
        if (deviceId == null) return -1L;
        Long ts = lastPeerActivityAt.get(deviceId);
        if (ts == null || ts <= 0L) return -1L;
        return Math.max(0L, android.os.SystemClock.elapsedRealtime() - ts);
    }

    @SuppressLint("MissingPermission")
    public void updateDiagnostics(byte[] value) {
        BluetoothGattCharacteristic diagChar = diagnostics;
        if (diagChar == null || value == null) return;
        diagChar.setValue(value);
        for (String deviceId : devices.keySet()) {
            enqueue(deviceId, diagChar, List.of(value), false);
        }
    }

    private boolean enqueueMessage(String deviceId, BluetoothGattCharacteristic characteristic,
                                   byte[] value, int type, boolean confirm, boolean shuttingDown) {
        // Android's notification attribute is capped at 512 bytes even when the
        // negotiated MTU is larger. 514 failed with "notification should not be
        // longer..."; 512 fits and keeps a 4 KB response to a few fragments instead
        // of hundreds of 20-byte indications that exceed the iPhone command timeout.
        int packetLength = Math.min(512,
                Math.max(20, negotiatedMtus.getOrDefault(deviceId, 23) - 3));
        int id = messageIds.updateAndGet(previous -> (previous + 1) & 0xffff);
        List<byte[]> fragments = VoBLEProtocol.encodeMessageFragments(value, packetLength, type, id);
        return enqueue(deviceId, characteristic, fragments, confirm, shuttingDown);
    }

    private boolean enqueue(String deviceId, BluetoothGattCharacteristic characteristic,
                            List<byte[]> values, boolean confirm) {
        return enqueue(deviceId, characteristic, values, confirm, false);
    }

    private synchronized boolean enqueue(String deviceId, BluetoothGattCharacteristic characteristic,
                                         List<byte[]> values, boolean confirm, boolean shuttingDown) {
        // Preserve the in-flight batch and finish any partially delivered envelope.
        // Queue the shutdown notice ahead of the remaining complete messages.

        if (!devices.containsKey(deviceId) || characteristic == null) return false;
        ArrayDeque<Outbound> queue = outbound.computeIfAbsent(deviceId, ignored -> new ArrayDeque<>());
        ArrayDeque<Outbound> deferred = null;
        if (shuttingDown && !queue.isEmpty()) {
            int inFlight = sentFragmentCounts.getOrDefault(deviceId, 1);
            ArrayDeque<Outbound> head = new ArrayDeque<>();
            while (!queue.isEmpty()) {
                Outbound part = queue.removeFirst();
                head.addLast(part);
                if (head.size() >= inFlight && part.packetEnd()) break;
            }
            deferred = queue;
            queue = head;
            outbound.put(deviceId, queue);
        }
        for (int index = 0; index < values.size(); index++) {
            queue.add(new Outbound(characteristic, values.get(index).clone(), confirm,
                    index == values.size() - 1));
        }
        if (deferred != null) queue.addAll(deferred);
        recoverStalledInFlightLocked(deviceId);
        if (!sending.add(deviceId)) return true;
        return sendNext(deviceId);
    }

    private synchronized boolean sendNext(String deviceId) {
        ArrayDeque<Outbound> queue = outbound.get(deviceId);
        Outbound next = queue == null ? null : queue.peek();
        if (next == null) {
            sending.remove(deviceId);
            sendingStartedAtNanos.remove(deviceId);
            return true;
        }
        byte[] value = next.value;
        int count = 1;
        if (next.characteristic == audioDownlink && !next.confirm && audioBatchPeers.contains(deviceId)) {
            int limit = Math.min(512, negotiatedMtus.getOrDefault(deviceId, 23) - 3);
            var batch = new java.io.ByteArrayOutputStream();
            count = 0;
            for (Outbound part : queue) {
                if (part.characteristic != audioDownlink || part.confirm
                        || batch.size() + part.value.length > limit) break;
                batch.write(part.value, 0, part.value.length);
                count++;
            }
            if (count > 0) value = batch.toByteArray();
            else count = 1;
        }
        sentFragmentCounts.put(deviceId, count);
        AudioSendStats stats = audioStats(deviceId);
        stats.audioInFlight = next.characteristic == audioDownlink;
        long nowNanos = System.nanoTime();
        stats.sentAtNanos = nowNanos;
        sendingStartedAtNanos.put(deviceId, nowNanos);
        if (send(deviceId, next.characteristic, value, next.confirm)) {
            if (next.characteristic == pairing) pairingSendRetries.remove(deviceId);
            return true;
        }
        if (next.characteristic == pairing) {
            int attempt = pairingSendRetries.getOrDefault(deviceId, 0) + 1;
            if (attempt <= 4) {
                pairingSendRetries.put(deviceId, attempt);
                stats.audioInFlight = false;
                sentFragmentCounts.remove(deviceId);
                sendingStartedAtNanos.remove(deviceId);
                sending.remove(deviceId);
                final long retryToken = generation;
                new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                    synchronized (VoBLEGattServer.this) {
                        if (!isCurrent(retryToken) || !devices.containsKey(deviceId)) return;
                        ArrayDeque<Outbound> pending = outbound.get(deviceId);
                        if (pending != null && !pending.isEmpty() && sending.add(deviceId)) {
                            sendNext(deviceId);
                        }
                    }
                }, 140L);
                return true;
            }
            pairingSendRetries.remove(deviceId);
        }
        if (stats.audioInFlight) stats.sendRejected++;
        stats.audioInFlight = false;
        sentFragmentCounts.remove(deviceId);
        sendingStartedAtNanos.remove(deviceId);
        for (int i = 0; i < count; i++) queue.poll();
        sending.remove(deviceId);
        // Never leave subsequent control responses (e.g. dial reply) stranded behind a failed frame!
        if (!queue.isEmpty()) {
            final long retryToken = generation;
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                synchronized (VoBLEGattServer.this) {
                    if (!isCurrent(retryToken) || !devices.containsKey(deviceId)) return;
                    ArrayDeque<Outbound> pending = outbound.get(deviceId);
                    if (pending != null && !pending.isEmpty() && sending.add(deviceId)) {
                        sendNext(deviceId);
                    }
                }
            }, 30L);
        }
        return false;
    }

    @SuppressLint("MissingPermission")
    private boolean send(String deviceId, BluetoothGattCharacteristic characteristic,
                         byte[] value, boolean confirm) {
        BluetoothGattServer active = server;
        BluetoothDevice device = devices.get(deviceId);
        if (active == null || device == null || characteristic == null) return false;
        if (Build.VERSION.SDK_INT >= 33) {
            return active.notifyCharacteristicChanged(device, characteristic, confirm, value)
                    == BluetoothStatusCodes.SUCCESS;
        }
        characteristic.setValue(value);
        return active.notifyCharacteristicChanged(device, characteristic, confirm);
    }

    private BluetoothGattService createService() {
        BluetoothGattService service = new BluetoothGattService(
                SERVICE_UUID, BluetoothGattService.SERVICE_TYPE_PRIMARY);
        // Application-layer ECDH + HMAC-SHA256 + AES-256-GCM authenticates and encrypts
        // all VoBLE control/media traffic. Avoiding OS-level GATT *_ENCRYPTED permissions
        // prevents Android/iOS LTK desync (CBError 15) across Bluetooth off/on cycles.
        BluetoothGattCharacteristic capability = characteristic(
                CAPABILITY_UUID, BluetoothGattCharacteristic.PROPERTY_READ
                        | BluetoothGattCharacteristic.PROPERTY_NOTIFY,
                BluetoothGattCharacteristic.PERMISSION_READ, true);
        capability.setValue("VoBLE/1;g711;control-auth-required".getBytes(StandardCharsets.UTF_8));
        pairing = characteristic(PAIRING_UUID,
                BluetoothGattCharacteristic.PROPERTY_WRITE
                        | BluetoothGattCharacteristic.PROPERTY_INDICATE,
                BluetoothGattCharacteristic.PERMISSION_WRITE, true);
        BluetoothGattCharacteristic controlRx = characteristic(
                CONTROL_RX_UUID, BluetoothGattCharacteristic.PROPERTY_WRITE,
                BluetoothGattCharacteristic.PERMISSION_WRITE, false);
        controlTx = characteristic(CONTROL_TX_UUID,
                BluetoothGattCharacteristic.PROPERTY_INDICATE,
                BluetoothGattCharacteristic.PERMISSION_READ, true);
        BluetoothGattCharacteristic audioUplink = characteristic(
                AUDIO_UPLINK_UUID, BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,
                BluetoothGattCharacteristic.PERMISSION_WRITE, false);
        audioDownlink = characteristic(AUDIO_DOWNLINK_UUID,
                BluetoothGattCharacteristic.PROPERTY_NOTIFY,
                BluetoothGattCharacteristic.PERMISSION_READ, true);
        diagnostics = characteristic(DIAGNOSTICS_UUID,
                BluetoothGattCharacteristic.PROPERTY_READ
                        | BluetoothGattCharacteristic.PROPERTY_NOTIFY,
                BluetoothGattCharacteristic.PERMISSION_READ, true);
        diagnostics.setValue("idle".getBytes(StandardCharsets.UTF_8));
        service.addCharacteristic(capability);
        service.addCharacteristic(pairing);
        service.addCharacteristic(controlRx);
        service.addCharacteristic(controlTx);
        service.addCharacteristic(audioUplink);
        service.addCharacteristic(audioDownlink);
        service.addCharacteristic(diagnostics);
        return service;
    }

    private static BluetoothGattCharacteristic characteristic(
            UUID uuid, int properties, int permissions, boolean cccd) {
        BluetoothGattCharacteristic value = new BluetoothGattCharacteristic(uuid, properties, permissions);
        if (cccd) value.addDescriptor(new BluetoothGattDescriptor(
                CCCD_UUID, BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE));
        return value;
    }

    private BluetoothGattServerCallback callback(long token) { return new BluetoothGattServerCallback() {
        @Override public void onServiceAdded(int status, BluetoothGattService service) {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(token)) return;
                if (NUDGE_PLACEHOLDER_UUID.equals(service.getUuid())) {
                    // Match iTell (Lh4.onServiceAdded): leave the empty placeholder service present
                    // until the next toggle so the GATT database change & 0x2A05 indication stick!
                    com.itamas.BridgeLog.info("voble_gatt_nudge_placeholder_added status=" + status);
                    return;
                }
                if (!SERVICE_UUID.equals(service.getUuid())) return;
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    com.itamas.BridgeLog.info("voble_gatt_service_failed code=" + status);
                    failStart(status);
                    return;
                }
                registeredGeneration = token;
                int newHandle = -1;
                int prevSecureHandle = -1;
                try {
                    BluetoothGattCharacteristic pairChar = service.getCharacteristic(PAIRING_UUID);
                    if (pairChar != null) newHandle = pairChar.getInstanceId();
                    android.content.SharedPreferences sp = context.getSharedPreferences(PEER_PREFS, Context.MODE_PRIVATE);
                    prevSecureHandle = sp.getInt(KEY_LAST_SECURE_PAIRING_HANDLE, -1);
                    if (newHandle >= 0) {
                        sp.edit().putInt(KEY_LAST_PAIRING_HANDLE, newHandle).apply();
                    }
                } catch (Throwable ignored) { }
                currentPairingHandle = newHandle;
                handleShiftedSinceSecure = (prevSecureHandle >= 0 && newHandle >= 0 && newHandle != prevSecureHandle);
                com.itamas.BridgeLog.info("voble_gatt_service_ready characteristics="
                        + service.getCharacteristics().size()
                        + " pairing_handle=" + newHandle
                        + " prev_secure_handle=" + prevSecureHandle
                        + " shifted=" + handleShiftedSinceSecure);
                adoptConnectedGattPeersLocked(token);
                advertise(token);
                // Keep `postBluetoothToggle = true` until `markAuthenticated()` confirms the
                // iPhone reconnected cleanly so the first post-toggle link gets the fast 250ms nudge!
                proactiveAutoConnectRememberedPeerLocked(token);
            }
        }
        @Override @SuppressLint("MissingPermission") public void onConnectionStateChange(
                BluetoothDevice device, int status, int newState) {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(token)) return;
                com.itamas.BridgeLog.info("voble_gatt_connection status=" + status
                        + " state=" + newState);
                String id = device.getAddress();
                if (newState == android.bluetooth.BluetoothProfile.STATE_CONNECTED) {
                    if (!channel.owns(id) && channel.hasReadyOwner()) {
                        // Do not evict an active phone for an unrelated connection.
                        long now=android.os.SystemClock.elapsedRealtime();
                        for (String peer:devices.keySet()) {
                            if (channel.isReady(peer) && channel.protectCurrentPeer(id,now,lastPeerActivityAt.getOrDefault(peer,0L))) {
                                try { server.cancelConnection(device); } catch(RuntimeException ignored) {}
                                return;
                            }
                        }
                    }
                    // One iPhone must own at most one GATT connection. A rotated BLE
                    // address or a stale session otherwise leaves control subscribed on
                    // one link while responses are queued on another.
                    for (Map.Entry<String, BluetoothDevice> entry :
                            new java.util.ArrayList<>(devices.entrySet())) {
                        if (entry.getKey().equals(id)) continue;
                        com.itamas.BridgeLog.info("voble_gatt_stale_connection_closed");
                        devices.remove(entry.getKey());
                        peerConnectedAt.remove(entry.getKey());
                        lastPeerActivityAt.remove(entry.getKey());
                        lastValidHandshakeAt.remove(entry.getKey());
                        negotiatedMtus.remove(entry.getKey());
                        outbound.remove(entry.getKey());
                        sending.remove(entry.getKey());
                        sendingStartedAtNanos.remove(entry.getKey());
                        sentFragmentCounts.remove(entry.getKey());
                        audioBatchPeers.remove(entry.getKey());
                        audioSendStats.remove(entry.getKey());
                        inbound.keySet().removeIf(key -> key.startsWith(entry.getKey() + ":"));
                        channel.disconnect(entry.getKey());
                        listener.onDisconnected(entry.getKey());
                        try { server.cancelConnection(entry.getValue()); } catch(RuntimeException ignored) {}
                    }
                    devices.put(id, device);
                    peerConnectedAt.put(id, android.os.SystemClock.elapsedRealtime());
                    scheduleIdleUnauthenticatedKickLocked(id, device, token);
                    // Android can reuse an existing ATT connection without another
                    // onMtuChanged callback. Retain its last negotiated value for
                    // this peer instead of treating a reconnect as MTU 23.
                    negotiatedMtus.putIfAbsent(id, 23);
                    try {
                        int bondState = device.getBondState();
                        if (bondState != BluetoothDevice.BOND_NONE) {
                            com.itamas.BridgeLog.info("voble_gatt_bond_state=" + bondState);
                        }
                    } catch (Throwable ignored) { }
                } else if (newState == android.bluetooth.BluetoothProfile.STATE_DISCONNECTED) {
                    Long connectedAtMs = peerConnectedAt.remove(id);
                    boolean wasReady = channel.isReady(id);
                    if (!wasReady && connectedAtMs != null
                            && (android.os.SystemClock.elapsedRealtime() - connectedAtMs) < 4_500L) {
                        long nowMs = android.os.SystemClock.elapsedRealtime();
                        if (shortUnauthDropWindowStart == 0L || nowMs - shortUnauthDropWindowStart > 30_000L) {
                            shortUnauthDropWindowStart = nowMs;
                            shortUnauthDropCount = 1;
                        } else {
                            shortUnauthDropCount++;
                        }
                        if (shortUnauthDropCount >= 3) {
                            shortUnauthDropCount = 0;
                            shortUnauthDropWindowStart = 0L;
                            scheduleServerReopenLocked(token, "short_unauth_drops");
                        }
                    }
                    lastPeerActivityAt.remove(id);
                    lastIndicationRttMs.remove(id);
                    lastValidHandshakeAt.remove(id);
                    pairingSendRetries.remove(id);
                    fastBondDropCounts.remove(id);
                    if (devices.remove(id) == null) return;
                    outbound.remove(id);
                    sentFragmentCounts.remove(id);
                    audioBatchPeers.remove(id);
                    audioSendStats.remove(id);
                    inbound.keySet().removeIf(key -> key.startsWith(id + ":"));
                    synchronized (VoBLEGattServer.this) {
                        sending.remove(id);
                        sendingStartedAtNanos.remove(id);
                    }
                    channel.disconnect(id);
                    listener.onDisconnected(id);
                    scheduleAdvertisingResumeAfterDisconnect(token);
                }
            }
        }

        @Override public void onMtuChanged(BluetoothDevice device, int mtu) {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(token)) return;
                // Do not treat OS-level MTU negotiation as authenticated app traffic;
                // keep the idle-unauthenticated kick timer armed if iOS stays suspended.
                ensurePeerRegisteredLocked(device, false);
                com.itamas.BridgeLog.info("voble_gatt_mtu mtu=" + mtu);
                negotiatedMtus.put(device.getAddress(), Math.max(23, mtu));
            }
        }

        private boolean ensureBondedOrChallenge(BluetoothDevice device, int requestId, int offset, boolean responseNeeded) {
            // Security is enforced at the VoBLE application layer (ECDH + HMAC-SHA256 + AES-256-GCM).
            // Never reject GATT traffic for missing OS BLE bond, avoiding MediaTek/iOS CBError 15 loops.
            return true;
        }

        @Override @SuppressLint("MissingPermission") public void onCharacteristicReadRequest(
                BluetoothDevice device, int requestId, int offset,
                BluetoothGattCharacteristic characteristic) {
            synchronized (VoBLEGattServer.this) {
            if (!isCurrent(token)) return;
            // Read requests (like cached capability reads) must NOT cancel stale-cache Service Changed!
            ensurePeerRegisteredLocked(device, false);
            if (!ensureBondedOrChallenge(device, requestId, offset, true)) return;
            byte[] value = characteristic.getValue();
            if (value == null) value = new byte[0];
            if (offset < 0 || offset > value.length) {
                server.sendResponse(device, requestId, BluetoothGatt.GATT_INVALID_OFFSET, offset, null);
                return;
            }
            server.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset,
                    Arrays.copyOfRange(value, offset, value.length));
            }
        }

        @Override @SuppressLint("MissingPermission") public void onCharacteristicWriteRequest(
                BluetoothDevice device, int requestId, BluetoothGattCharacteristic characteristic,
                boolean preparedWrite, boolean responseNeeded, int offset, byte[] value) {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(token)) return;
                ensurePeerRegisteredLocked(device);
                if (!ensureBondedOrChallenge(device, requestId, offset, responseNeeded)) return;
                int status = preparedWrite || offset != 0 || value == null
                        ? BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED : BluetoothGatt.GATT_SUCCESS;
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    String id = device.getAddress();
                    lastPeerActivityAt.put(id, android.os.SystemClock.elapsedRealtime());
                    // A non-prepared write longer than 20 bytes proves this ATT
                    // link negotiated a larger MTU even if Android omits the MTU
                    // callback after reconnecting an existing iPhone.
                    if (value.length > 20) negotiatedMtus.merge(id,
                            Math.min(517, value.length + 3), Math::max);
                    if (!AUDIO_UPLINK_UUID.equals(characteristic.getUuid())) {
                        com.itamas.BridgeLog.info("voble_gatt_write bytes="
                                + (value == null ? 0 : value.length));
                    }
                    if (PAIRING_UUID.equals(characteristic.getUuid())) {
                        // A valid VoBLE framed pairing write is always >= 8 bytes. A 2-byte write
                        // (e.g. 0x02 0x00) means iOS's cached PAIRING CCCD handle shifted onto the
                        // PAIRING value handle! Reply GATT_DATABASE_OUT_OF_SYNC (0x12) + Service Changed.
                        if (value.length == 2 && !channel.isReady(id)) {
                            com.itamas.BridgeLog.info("voble_stale_gatt_cache_detected bytes=2 channel=pairing");
                            status = GATT_DATABASE_OUT_OF_SYNC;
                            triggerServiceChangedLocked();
                        } else {
                            lastValidHandshakeAt.put(id, android.os.SystemClock.elapsedRealtime());
                            acceptMessage(id, value, VoBLEProtocol.MESSAGE_PAIRING);
                        }
                    }
                    else if (CONTROL_RX_UUID.equals(characteristic.getUuid())) {
                        if (value.length == 2 && !channel.isReady(id)) {
                            com.itamas.BridgeLog.info("voble_stale_gatt_cache_detected bytes=2 channel=control");
                            status = GATT_DATABASE_OUT_OF_SYNC;
                            triggerServiceChangedLocked();
                        } else {
                            if (channel.owns(id) && !channel.isControlSubscribed(id)) {
                                // CoreBluetooth kept controlTX subscribed across background restore/reconnect.
                                channel.subscribeControl(id);
                                com.itamas.BridgeLog.info("voble_control_subscription_auto_healed_inbound");
                            }
                            if (!channel.isReady(id)) {
                                com.itamas.BridgeLog.info("voble_control_unauthenticated_reject_and_drop");
                                status = BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION;
                                final BluetoothDevice stalePeer = device;
                                final Long staleEpoch = peerConnectedAt.get(id);
                                final long kickToken = token;
                                new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                                    synchronized (VoBLEGattServer.this) {
                                        if (isCurrent(kickToken) && server != null && staleEpoch != null && peerConnectedAt.get(id)==staleEpoch && !channel.isReady(id) && !channel.owns(id)) {
                                            try { server.cancelConnection(stalePeer); } catch (RuntimeException ignored) { }
                                        }
                                    }
                                }, 5_000L);
                            } else {
                                acceptMessage(id, value, VoBLEProtocol.MESSAGE_CONTROL);
                            }
                        }
                    }
                    else if (AUDIO_UPLINK_UUID.equals(characteristic.getUuid())) {
                        if (value.length == 2 && !channel.isReady(id)) {
                            com.itamas.BridgeLog.info("voble_stale_gatt_cache_detected bytes=2 channel=audio");
                            status = GATT_DATABASE_OUT_OF_SYNC;
                            triggerServiceChangedLocked();
                        } else {
                            if (channel.owns(id) && !channel.isAudioSubscribed(id)) {
                                // CoreBluetooth kept audioDownlink subscribed across background restore.
                                channel.subscribeAudio(id);
                                com.itamas.BridgeLog.info("voble_audio_subscription_auto_healed_uplink");
                            }
                            listener.onAudioWrite(id, value.clone());
                        }
                    }
                    else status = BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED;
                }
                if (responseNeeded) server.sendResponse(device, requestId, status, offset, null);
            }
        }

        @Override public void onNotificationSent(BluetoothDevice device, int status) {
            if (!isCurrent(token)) return;
            String id = device.getAddress();
            synchronized (VoBLEGattServer.this) {
                Long sentStartedNanos = sendingStartedAtNanos.remove(id);
                ArrayDeque<Outbound> queue = outbound.get(id);
                Outbound completed = queue == null ? null : queue.peek();
                if (status == BluetoothGatt.GATT_SUCCESS && completed != null && completed.confirm
                        && sentStartedNanos != null) {
                    long rttMs = Math.max(1L, (System.nanoTime() - sentStartedNanos) / 1_000_000L);
                    if (rttMs < 5_000L) {
                        Integer prev = lastIndicationRttMs.get(id);
                        int smoothed = (prev != null && prev > 0)
                                ? (int) Math.round(prev * 0.6 + rttMs * 0.4)
                                : (int) rttMs;
                        lastIndicationRttMs.put(id, Math.max(1, smoothed));
                    }
                    lastPeerActivityAt.put(id, android.os.SystemClock.elapsedRealtime());
                }
                AudioSendStats stats = audioStats(id);
                if (stats.audioInFlight) {
                    long elapsed = Math.max(0, System.nanoTime() - stats.sentAtNanos);
                    stats.callbacks++; stats.callbackNanos += elapsed;
                    stats.maxCallbackNanos = Math.max(stats.maxCallbackNanos, elapsed);
                    if (elapsed > 40_000_000L) stats.callbacksOver40ms++;
                    if (status != BluetoothGatt.GATT_SUCCESS) stats.callbackErrors++;
                    stats.lastStatus = status;
                    stats.audioInFlight = false;
                }
                int count = sentFragmentCounts.getOrDefault(id, 0);
                sentFragmentCounts.remove(id);
                if (queue != null) for (int i = 0; i < count; i++) queue.poll();
                if (completed != null && completed.characteristic == controlTx) {
                    com.itamas.BridgeLog.info(
                            "voble_control_indication status=" + status);
                }
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    if (queue != null && completed != null) {
                        BluetoothGattCharacteristic characteristic = completed.characteristic;
                        if (characteristic == audioDownlink) notificationFailures.add(id);
                        queue.removeIf(value -> value.characteristic == characteristic);
                    }
                    sending.remove(id);
                    // Drain any remaining control/pairing indications queued behind a failed audio frame!
                    if (queue != null && !queue.isEmpty() && sending.add(device.getAddress())) {
                        sendNext(device.getAddress());
                    }
                    return;
                }
                sendNext(id);
            }
        }

        @Override @SuppressLint("MissingPermission") public void onDescriptorWriteRequest(
                BluetoothDevice device, int requestId, BluetoothGattDescriptor descriptor,
                boolean preparedWrite, boolean responseNeeded, int offset, byte[] value) {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(token)) return;
                ensurePeerRegisteredLocked(device);
                if (!ensureBondedOrChallenge(device, requestId, offset, responseNeeded)) return;
                int status = preparedWrite || offset != 0 || !CCCD_UUID.equals(descriptor.getUuid())
                        ? BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED : BluetoothGatt.GATT_SUCCESS;
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    boolean enabled = Arrays.equals(value, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                            || Arrays.equals(value, BluetoothGattDescriptor.ENABLE_INDICATION_VALUE);
                    UUID owner = descriptor.getCharacteristic().getUuid();
                    String id = device.getAddress();
                    lastPeerActivityAt.put(id, android.os.SystemClock.elapsedRealtime());
                    String subscriptionChannel = PAIRING_UUID.equals(owner) ? "pairing"
                            : CONTROL_TX_UUID.equals(owner) ? "control"
                            : AUDIO_DOWNLINK_UUID.equals(owner) ? "audio"
                            : DIAGNOSTICS_UUID.equals(owner) ? "diagnostics" : "other";
                    com.itamas.BridgeLog.info("voble_gatt_subscription channel=" + subscriptionChannel
                            + " enabled=" + enabled + " authenticated=" + channel.isReady(id));
                    if (PAIRING_UUID.equals(owner) && enabled) {
                        lastValidHandshakeAt.put(id, android.os.SystemClock.elapsedRealtime());
                    }
                    if (PAIRING_UUID.equals(owner) && enabled && !channel.isReady(id)) {
                        // A freshly subscribed unauthenticated peer is starting a clean handshake;
                        // drop any wedged pre-toggle indication so op=begin responses are never blocked.
                        ArrayDeque<Outbound> pending = outbound.get(id);
                        if (pending != null) pending.clear();
                        sending.remove(id);
                        sentFragmentCounts.remove(id);
                    } else if (CONTROL_TX_UUID.equals(owner)) {
                        if (enabled) channel.subscribeControl(id); else channel.unsubscribeControl(id);
                    } else if (AUDIO_DOWNLINK_UUID.equals(owner)) {
                        if (enabled) channel.subscribeAudio(id); else channel.unsubscribeAudio(id);
                    }
                    descriptor.setValue(value);
                }
                if (responseNeeded) server.sendResponse(device, requestId, status, offset, null);
            }
        }
    }; }

    private void acceptMessage(String deviceId, byte[] fragment, int expectedType) {
        try {
            String key = deviceId + ":" + expectedType;
            VoBLEProtocol.Message message = inbound.computeIfAbsent(
                    key, ignored -> new VoBLEProtocol.MessageReassembler())
                    .append(fragment, System.currentTimeMillis());
            if (message == null || message.type() != expectedType) return;
            if (expectedType == VoBLEProtocol.MESSAGE_PAIRING) {
                listener.onPairingWrite(deviceId, message.payload());
            } else {
                listener.onControlWrite(deviceId, message.payload());
            }
        } catch (IllegalArgumentException ignored) {
            // Invalid or stale fragments never reach pairing/control dispatch.
        }
    }

    @SuppressLint("MissingPermission")
    private void scheduleIdleUnauthenticatedKickLocked(String id, BluetoothDevice device, long watchToken) {
        // Retain the exact connection token so old timers cannot cancel a reconnect.
        final Long connectedAt = peerConnectedAt.get(id);
        if (connectedAt == null) return;
        lastPeerActivityAt.put(id, connectedAt);
        lastValidHandshakeAt.put(id, connectedAt);
        android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
        // Step 1a (250ms when handle shifted / post-BT-toggle, else 550ms) — iTell Services Nudge #1:
        // toggles the empty placeholder service so AOSP emits a genuine Service Changed (0x2A05)
        // indication immediately while SERVICE_UUID handles remain 100% static!
        final long firstNudgeDelay = (handleShiftedSinceSecure || postBluetoothToggle) ? 250L : 550L;
        main.postDelayed(() -> {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(watchToken) || server == null) return;
                if (peerConnectedAt.get(id) != connectedAt || channel.isReady(id) || channel.owns(id)) return;
                int bondState = BluetoothDevice.BOND_NONE;
                try { bondState = device.getBondState(); } catch (Throwable ignored) { }
                if (bondState == BluetoothDevice.BOND_BONDING) return;
                Long hs = lastValidHandshakeAt.get(id);
                if (hs == null || hs.longValue() <= connectedAt) {
                    com.itamas.BridgeLog.info("voble_gatt_services_nudge_ms=" + firstNudgeDelay);
                    triggerServiceChangedLocked();
                }
            }
        }, firstNudgeDelay);
        // Step 1b (1,500ms) — Services Nudge #2 (flips empty placeholder service back to the opposite state).
        main.postDelayed(() -> {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(watchToken) || server == null) return;
                if (peerConnectedAt.get(id) != connectedAt || channel.isReady(id) || channel.owns(id)) return;
                int bondState = BluetoothDevice.BOND_NONE;
                try { bondState = device.getBondState(); } catch (Throwable ignored) { }
                if (bondState == BluetoothDevice.BOND_BONDING) return;
                Long hs = lastValidHandshakeAt.get(id);
                if (hs == null || hs.longValue() <= connectedAt) {
                    com.itamas.BridgeLog.info("voble_gatt_services_nudge_ms=1500");
                    triggerServiceChangedLocked();
                }
            }
        }, 1_500L);
        // Step 2 (15s) — Safe stale-link drop: ONLY cancelConnection(), NEVER
        // server.connect(device, false) which triggers BOND_BONDED -> BOND_NONE bond loss
        // on Android 15 MediaTek stacks!
        main.postDelayed(() -> {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(watchToken) || server == null) return;
                if (peerConnectedAt.get(id) != connectedAt || channel.isReady(id) || channel.owns(id)) return;
                int bondState = BluetoothDevice.BOND_NONE;
                try { bondState = device.getBondState(); } catch (Throwable ignored) { }
                if (bondState == BluetoothDevice.BOND_BONDING) return;
                Long hs = lastValidHandshakeAt.get(id);
                long last = Math.max(lastPeerActivityAt.getOrDefault(id, connectedAt), hs == null ? 0L : hs);
                if (android.os.SystemClock.elapsedRealtime() - last >= 10_000L) {
                    int kicks = consecutiveStaleKicks.getOrDefault(id, 0) + 1;
                    consecutiveStaleKicks.put(id, kicks);
                    com.itamas.BridgeLog.info("voble_gatt_stale_link_drop_cancel kicks=" + kicks);
                    try { server.cancelConnection(device); } catch (RuntimeException ignored) { }
                    restartAdvertisingLocked(watchToken);
                    if (kicks >= 2) {
                        consecutiveStaleKicks.remove(id);
                        scheduleServerReopenLocked(watchToken, "repeated_stale_kicks");
                    }
                }
            }
        }, 15_000L);
        // Step 3 (30s) — GATT server reopen if the link STILL did not drop or handshake.
        main.postDelayed(() -> {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(watchToken) || server == null) return;
                if (peerConnectedAt.get(id) != connectedAt || channel.isReady(id) || channel.owns(id)) return;
                int bondState = BluetoothDevice.BOND_NONE;
                try { bondState = device.getBondState(); } catch (Throwable ignored) { }
                if (bondState == BluetoothDevice.BOND_BONDING) return;
                Long hs = lastValidHandshakeAt.get(id);
                long last = Math.max(lastPeerActivityAt.getOrDefault(id, connectedAt), hs == null ? 0L : hs);
                if (android.os.SystemClock.elapsedRealtime() - last >= 10_000L) {
                    scheduleServerReopenLocked(watchToken, "stale_link_30s");
                }
            }
        }, 30_000L);
    }

    @SuppressLint("MissingPermission")
    private void proactiveAutoConnectRememberedPeerLocked(long watchToken) {
        // Intentionally a no-op: initiating Peripheral->Central server.connect(peer, true)
        // when iPhone returns from out-of-range creates an ACL link invisible to iOS
        // CBCentralManager and triggers MediaTek Android 15 bond loss (BOND_BONDED -> BOND_NONE).
        // Let iOS (BLE Central) initiate reconnect cleanly while Android keeps advertising alive.
    }

    @SuppressLint("MissingPermission")
    private void scheduleServerReopenLocked(long expectedToken, String reason) {
        long now = android.os.SystemClock.elapsedRealtime();
        if (now - lastServerReopenAt < 10_000L) return;
        lastServerReopenAt = now;
        com.itamas.BridgeLog.info("voble_gatt_server_reopen_scheduled reason=" + reason);
        new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(expectedToken) || channel.hasReadyOwner()) return;
                if (adapter == null || !adapter.isEnabled()) return;
                close();
            }
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                boolean started;
                synchronized (VoBLEGattServer.this) {
                    if (server != null) return;
                    if (adapter == null || !adapter.isEnabled()) return;
                    started = start();
                }
                if (!started) {
                    listener.onAdvertisingFailed(-6);
                }
            }, 180L);
        }, 80L);
    }

    @SuppressLint("MissingPermission")
    private void ensurePeerRegisteredLocked(BluetoothDevice device) {
        ensurePeerRegisteredLocked(device, true);
    }

    @SuppressLint("MissingPermission")
    private void ensurePeerRegisteredLocked(BluetoothDevice device, boolean recordTraffic) {
        if (device == null) return;
        String id = device.getAddress();
        if (id == null || id.isEmpty()) return;
        boolean newlyAdopted = !devices.containsKey(id);
        if (newlyAdopted) {
            devices.put(id, device);
            peerConnectedAt.put(id,android.os.SystemClock.elapsedRealtime());
            negotiatedMtus.putIfAbsent(id, 23);
            com.itamas.BridgeLog.info("voble_gatt_peer_adopted");
        }
        if (recordTraffic) {
            lastPeerActivityAt.put(id, android.os.SystemClock.elapsedRealtime());
        }
    }

    @SuppressLint("MissingPermission")
    private void adoptConnectedGattPeersLocked(long watchToken) {
        if (!hasBluetoothPermissions()) return;
        try {
            BluetoothManager manager = context.getSystemService(BluetoothManager.class);
            if (manager == null) return;
            java.util.LinkedHashMap<String, BluetoothDevice> found = new java.util.LinkedHashMap<>();
            // Query BOTH GATT_SERVER (8) and GATT (7) so peers already connected when openGattServer()
            // finishes after Android BT STATE_ON are ALWAYS adopted!
            int[] profiles = {android.bluetooth.BluetoothProfile.GATT_SERVER, android.bluetooth.BluetoothProfile.GATT};
            for (int profile : profiles) {
                try {
                    List<BluetoothDevice> list = manager.getConnectedDevices(profile);
                    if (list == null) continue;
                    for (BluetoothDevice peer : list) {
                        if (peer != null && peer.getAddress() != null && !peer.getAddress().isEmpty()) {
                            found.putIfAbsent(peer.getAddress(), peer);
                        }
                    }
                } catch (RuntimeException ignored) { }
            }
            for (Map.Entry<String, BluetoothDevice> entry : found.entrySet()) {
                String id = entry.getKey();
                BluetoothDevice peer = entry.getValue();
                boolean alreadyTracked = devices.containsKey(id);
                ensurePeerRegisteredLocked(peer, false);
                if (!alreadyTracked && !channel.isReady(id)) {
                    scheduleIdleUnauthenticatedKickLocked(id, peer, watchToken);
                }
            }
        } catch (RuntimeException ignored) { }
    }

    private void scheduleAdvertisingResumeAfterDisconnect(long expectedToken) {
        new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
            synchronized (VoBLEGattServer.this) {
                if (!isCurrent(expectedToken) || server == null || !devices.isEmpty()) return;
                restartAdvertisingLocked(expectedToken);
            }
        }, 250L);
    }

    @SuppressLint("MissingPermission")
    public synchronized void refreshAdvertisingIfIdle() {
        if (server == null || !devices.isEmpty() || adapter == null || !adapter.isEnabled()) return;
        restartAdvertisingLocked(generation);
    }

    /** Reconcile tracked GATT peers against the OS stack to prune zombie links whose disconnect callback was lost. */
    @SuppressLint("MissingPermission")
    private List<String> pruneZombiePeersLocked(BluetoothManager manager) {
        if (devices.isEmpty() || manager == null) return java.util.Collections.emptyList();
        java.util.Set<String> liveAddresses = new java.util.HashSet<>();
        boolean queriedAny = false;
        int[] profiles = {android.bluetooth.BluetoothProfile.GATT_SERVER, android.bluetooth.BluetoothProfile.GATT};
        for (int profile : profiles) {
            try {
                List<BluetoothDevice> list = manager.getConnectedDevices(profile);
                if (list == null) continue;
                queriedAny = true;
                for (BluetoothDevice peer : list) {
                    if (peer != null && peer.getAddress() != null && !peer.getAddress().isEmpty()) {
                        liveAddresses.add(peer.getAddress());
                    }
                }
            } catch (RuntimeException ignored) { }
        }
        if (!queriedAny) return java.util.Collections.emptyList();
        long now = android.os.SystemClock.elapsedRealtime();
        List<String> pruned = new java.util.ArrayList<>();
        for (String id : new java.util.ArrayList<>(devices.keySet())) {
            if (liveAddresses.contains(id)) continue;
            Long connectedAt = peerConnectedAt.get(id);
            Long lastActivity = lastPeerActivityAt.get(id);
            long grace = channel.isReady(id) ? READY_PEER_GRACE_MS : ZOMBIE_PEER_GRACE_MS;
            if (connectedAt != null && now - connectedAt < grace) continue;
            if (lastActivity != null && now - lastActivity < grace) continue;
            BluetoothDevice stale = devices.remove(id);
            peerConnectedAt.remove(id);
            lastPeerActivityAt.remove(id);
            lastIndicationRttMs.remove(id);
            lastValidHandshakeAt.remove(id);
            pairingSendRetries.remove(id);
            fastBondDropCounts.remove(id);
            outbound.remove(id);
            sentFragmentCounts.remove(id);
            audioBatchPeers.remove(id);
            audioSendStats.remove(id);
            inbound.keySet().removeIf(key -> key.startsWith(id + ":"));
            sending.remove(id);
            sendingStartedAtNanos.remove(id);
            if (stale != null && server != null) {
                try { server.cancelConnection(stale); } catch (RuntimeException ignored) { }
            }
            channel.disconnect(id);
            pruned.add(id);
            com.itamas.BridgeLog.info("voble_gatt_zombie_peer_pruned");
        }
        return pruned;
    }

    /** Periodic idle watchdog: keeps BLE server & advertising alive after hours of connection or out-of-range idle. */
    @SuppressLint("MissingPermission")
    public synchronized boolean ensureAdvertisingAlive() {
        return ensureAdvertisingAlive(false);
    }

    @SuppressLint("MissingPermission")
    public synchronized boolean ensureAdvertisingAlive(boolean forceRefreshIfIdle) {
        if (!hasBluetoothPermissions()) return false;
        BluetoothManager manager = context.getSystemService(BluetoothManager.class);
        BluetoothAdapter currentAdapter = manager == null ? null : manager.getAdapter();
        if (currentAdapter == null || !currentAdapter.isEnabled()) return false;
        if (server == null) {
            return start();
        }
        // The registration callback starts advertising, or its timeout retries.
        if (registeredGeneration != generation) return true;
        List<String> pruned = pruneZombiePeersLocked(manager);
        for (String prunedId : pruned) {
            listener.onDisconnected(prunedId);
        }
        if (devices.isEmpty() && !channel.hasReadyOwner()) {
            long now = android.os.SystemClock.elapsedRealtime();
            long advAgeMs = lastAdvertisingStartedAt <= 0L
                    ? Long.MAX_VALUE
                    : Math.max(0L, now - lastAdvertisingStartedAt);
            if (advertisingSetCallback == null && advertiseCallback == null) {
                if (!advertisingRestartPending) {
                    com.itamas.BridgeLog.info("voble_gatt_watchdog_reviving_advertising");
                    advertise(generation);
                }
            } else if (!pruned.isEmpty()
                    || (forceRefreshIfIdle && advAgeMs >= 8_000L)
                    || advAgeMs >= IDLE_ADVERTISING_REFRESH_MS) {
                String reason = !pruned.isEmpty() ? "zombie_pruned"
                        : (forceRefreshIfIdle ? "foreground_refresh" : "idle_ttl");
                com.itamas.BridgeLog.info("voble_gatt_watchdog_refreshing_idle_advertising reason=" + reason);
                restartAdvertisingLocked(generation);
            }
            proactiveAutoConnectRememberedPeerLocked(generation);
        }
        return true;
    }

    @SuppressLint("MissingPermission")
    private synchronized void restartAdvertisingLocked(long token) {
        if (server == null || generation != token || adapter == null || !adapter.isEnabled()) return;
        if (advertisingRestartPending) return;
        android.bluetooth.le.BluetoothLeAdvertiser advertiser = adapter.getBluetoothLeAdvertiser();
        boolean hadActive = advertisingSetCallback != null || advertiseCallback != null;
        if (advertisingSetCallback != null) {
            try {
                if (advertiser != null) advertiser.stopAdvertisingSet(advertisingSetCallback);
            } catch (RuntimeException ignored) { }
            advertisingSetCallback = null;
        }
        if (advertiseCallback != null) {
            try {
                if (advertiser != null) advertiser.stopAdvertising(advertiseCallback);
            } catch (RuntimeException ignored) { }
            advertiseCallback = null;
        }
        lastAdvertisingStartedAt = 0L;
        if (!hadActive) {
            advertise(token);
            return;
        }
        // Leave a 120ms controller settle gap between stopAdvertisingSet and startAdvertisingSet
        // so Android 14/15 BT stacks never drop the new advertising slot on back-to-back calls.
        advertisingRestartPending = true;
        new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
            synchronized (VoBLEGattServer.this) {
                advertisingRestartPending = false;
                if (!isCurrent(token) || server == null || !devices.isEmpty()) return;
                advertise(token);
            }
        }, 120L);
    }

    /** Recover if the Android BLE stack drops an onNotificationSent callback mid-call. */
    private void recoverStalledInFlightLocked(String deviceId) {
        if (!sending.contains(deviceId)) return;
        Long startedAt = sendingStartedAtNanos.get(deviceId);
        if (startedAt == null || (System.nanoTime() - startedAt) < IN_FLIGHT_STALL_TIMEOUT_NANOS) return;
        ArrayDeque<Outbound> queue = outbound.get(deviceId);
        int inFlight = sentFragmentCounts.getOrDefault(deviceId, 1);
        sentFragmentCounts.remove(deviceId);
        sendingStartedAtNanos.remove(deviceId);
        sending.remove(deviceId);
        if (queue != null) {
            for (int i = 0; i < inFlight && !queue.isEmpty(); i++) queue.poll();
        }
        com.itamas.BridgeLog.info("voble_gatt_in_flight_stall_recovered dropped=" + inFlight);
        if (queue != null && !queue.isEmpty() && sending.add(deviceId)) {
            sendNext(deviceId);
        }
    }

    /** Drop the oldest non-in-flight queued audio frame to keep downlink latency bounded. */
    private boolean dropOldestQueuedAudioFrameLocked(String deviceId, ArrayDeque<Outbound> queue) {
        int skip = sending.contains(deviceId) ? Math.max(1, sentFragmentCounts.getOrDefault(deviceId, 1)) : 0;
        var kept = new ArrayDeque<Outbound>(queue.size());
        int index = 0;
        boolean dropping = false;
        boolean dropped = false;
        for (Outbound item : queue) {
            if (index < skip) {
                kept.add(item);
            } else if (!dropped && (dropping || item.characteristic == audioDownlink)) {
                dropping = true;
                if (item.packetEnd) {
                    dropping = false;
                    dropped = true;
                }
            } else {
                kept.add(item);
            }
            index++;
        }
        if (!dropped) return false;
        queue.clear();
        queue.addAll(kept);
        return true;
    }

    private void failStart(int code) {
        close();
        listener.onAdvertisingFailed(code);
    }

    /**
     * Force Android's GATT stack to emit a BLE Service Changed (0x2A05) indication
     * to connected bonded peers (such as iOS) whose ATT handle cache drifted after
     * repeated Bluetooth off/on cycles.
     */
    @SuppressLint("MissingPermission")
    private boolean removeStaleBondIfNeeded(BluetoothDevice device, String reason) {
        if (device == null) return false;
        try {
            if (device.getBondState() != BluetoothDevice.BOND_BONDED) return false;
            java.lang.reflect.Method rm = BluetoothDevice.class.getMethod("removeBond");
            Object removed = rm.invoke(device);
            com.itamas.BridgeLog.info("voble_gatt_stale_bond_removed reason=" + reason + " result=" + removed);
            return Boolean.TRUE.equals(removed);
        } catch (Throwable rmErr) {
            com.itamas.BridgeLog.info("voble_gatt_stale_bond_remove_failed reason=" + reason
                    + " type=" + rmErr.getClass().getSimpleName());
            return false;
        }
    }

    @SuppressLint("MissingPermission")
    private void refreshPrimaryServiceLocked(long expectedToken) {
        if (server == null || activeService == null || !isCurrent(expectedToken)) return;
        long now = android.os.SystemClock.elapsedRealtime();
        if (now - lastServiceChangedAt < 700L) return;
        lastServiceChangedAt = now;
        final BluetoothGattServer targetServer = server;
        final BluetoothGattService oldService = activeService;
        try {
            targetServer.removeService(oldService);
            activeService = null;
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                synchronized (VoBLEGattServer.this) {
                    if (!isCurrent(expectedToken) || server != targetServer || targetServer == null) return;
                    if (activeService != null) return;
                    BluetoothGattService fresh = createService();
                    activeService = fresh;
                    if (!targetServer.addService(fresh)) {
                        activeService = null;
                        com.itamas.BridgeLog.info("voble_gatt_primary_service_refresh_add_failed");
                    }
                }
            }, 160L);
        } catch (RuntimeException error) {
            com.itamas.BridgeLog.info("voble_gatt_primary_service_refresh_failed type=" + error.getClass().getSimpleName());
        }
    }

    @SuppressLint("MissingPermission")
    private void triggerServiceChangedLocked() {
        if (server == null || activeService == null) return;
        long now = android.os.SystemClock.elapsedRealtime();
        if (now - lastServiceChangedAt < 400L) return;
        lastServiceChangedAt = now;
        final BluetoothGattServer targetServer = server;
        try {
            // Exact iTell (BridgeService.z4) Services Nudge: toggle an EMPTY primary placeholder
            // service (add if absent, remove if present) and LEAVE it in its new state so AOSP
            // updates the BT 5.1 Database Hash & emits a real Service Changed (0x2A05) indication
            // while keeping SERVICE_UUID handles 100% static!
            BluetoothGattService existing = targetServer.getService(NUDGE_PLACEHOLDER_UUID);
            if (existing != null) {
                boolean removed = targetServer.removeService(existing);
                pendingServiceChangedTrigger = null;
                com.itamas.BridgeLog.info("voble_gatt_services_nudge action=removed ok=" + removed);
            } else {
                BluetoothGattService placeholder = new BluetoothGattService(
                        NUDGE_PLACEHOLDER_UUID, BluetoothGattService.SERVICE_TYPE_PRIMARY);
                pendingServiceChangedTrigger = placeholder;
                boolean added = targetServer.addService(placeholder);
                if (!added) pendingServiceChangedTrigger = null;
                com.itamas.BridgeLog.info("voble_gatt_services_nudge action=added ok=" + added);
            }
        } catch (RuntimeException error) {
            com.itamas.BridgeLog.info("voble_gatt_service_refresh_failed type=" + error.getClass().getSimpleName());
        }
    }

    @Override @SuppressLint("MissingPermission") public synchronized void close() {
        activeService = null;
        pendingServiceChangedTrigger = null;
        ++generation;
        // Fence callbacks before closing, then retire all ownership ourselves:
        // callbacks from the old server are intentionally ignored after this point.
        var peerDevices = new java.util.ArrayList<>(devices.values());
        var peers = new java.util.HashSet<>(devices.keySet());
        peers.addAll(channel.disconnectAll());
        BluetoothGattServer previousServer = server;
        AdvertiseCallback previousAdvertise = advertiseCallback;
        AdvertisingSetCallback previousSet = advertisingSetCallback;
        server = null;
        advertiseCallback = null;
        advertisingSetCallback = null;
        devices.clear();
        lastValidHandshakeAt.clear();
        pairingSendRetries.clear();
        advertisingRestartPending = false;
        lastAdvertisingStartedAt = 0L;
        negotiatedMtus.clear();
        lastIndicationRttMs.clear();
        outbound.clear();
        inbound.clear();
        sending.clear();
        sendingStartedAtNanos.clear();
        sentFragmentCounts.clear();
        audioBatchPeers.clear();
        audioSendStats.clear();
        notificationFailures.clear();
        includeAdvertisedName = true;
        try {
            android.bluetooth.le.BluetoothLeAdvertiser advertiser = adapter == null ? null : adapter.getBluetoothLeAdvertiser();
            if (advertiser != null) {
                if (previousSet != null) advertiser.stopAdvertisingSet(previousSet);
                if (previousAdvertise != null) advertiser.stopAdvertising(previousAdvertise);
            }
        } catch (RuntimeException error) {
            com.itamas.BridgeLog.info("voble_gatt_stop_advertising_exception type=" + error.getClass().getSimpleName());
        }
        restoreAdvertisingName();
        if (previousServer != null && hasBluetoothPermissions()) {
            for (BluetoothDevice peer : peerDevices) {
                try { previousServer.cancelConnection(peer); } catch (RuntimeException ignored) { }
            }
        }
        try {
            if (previousServer != null) previousServer.close();
        } catch (RuntimeException error) {
            com.itamas.BridgeLog.info("voble_gatt_close_exception type=" + error.getClass().getSimpleName());
        }
        for (String peer : peers) listener.onDisconnected(peer);
    }
}
