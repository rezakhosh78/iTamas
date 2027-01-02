package com.itamas;

import android.content.Context;
import android.content.Intent;
import android.os.Handler;
import android.os.Looper;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;

public final class ItamasBridgeManager {
    interface DialerRoleCallback {
        void onResult(boolean success, String detail);
    }

    private static volatile ItamasBridgeManager instance;

    private final Context app;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    // A contacts refresh or an SMS query must never hold up call setup or mute release.
    private final ExecutorService micWorker = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "itamas-call-mic");
        t.setDaemon(true);
        return t;
    });
    private final java.util.concurrent.atomic.AtomicLong micRevision = new java.util.concurrent.atomic.AtomicLong();
    private final ExecutorService rootWorker = Executors.newSingleThreadExecutor();
    private final java.util.concurrent.atomic.AtomicLong privilegeGeneration = new java.util.concurrent.atomic.AtomicLong();
    private final PrivilegedBridgeCoordinator coordinator = new PrivilegedBridgeCoordinator();
    private final MuteRequestRetrier muteRetrier;
    private final AtomicBoolean statusRefreshInFlight = new AtomicBoolean();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final Object roleLock = new Object();
    private volatile String status = "Waiting for direct audio bridge";
    private volatile RootBridgeTransport rootTransport;
    private DirectAdbConnection directAdb;
    private final AtomicBoolean directStarting = new AtomicBoolean();
    private volatile long lastPcmRestartAt;
    private volatile long lastDirectAutoRecoverAt;
    private volatile long lastDirectBridgeConnectedAt;
    private final java.util.concurrent.atomic.AtomicBoolean stabilitySettingsAppliedOnce = new java.util.concurrent.atomic.AtomicBoolean();
    private volatile long directAutoRecoverBackoffMs = 15_000L;
    private volatile boolean cachedHotspotKnown;
    private volatile boolean cachedHotspotEnabled;
    private volatile long cachedHotspotAt;
    private final java.util.concurrent.ScheduledExecutorService directKeepalive =
            Executors.newSingleThreadScheduledExecutor(r -> {
                Thread t = new Thread(r, "itamas-direct-keepalive");
                t.setDaemon(true);
                return t;
            });

    private final java.util.concurrent.atomic.AtomicLong pairingGeneration = new java.util.concurrent.atomic.AtomicLong();
    private volatile boolean directSettingsSuspended;
    void cancelDirectPairing() { pairingGeneration.incrementAndGet(); }

    void pauseDirectChannelForWirelessSettings() {
        directSettingsSuspended = true;
        privilegeGeneration.incrementAndGet();
        directStarting.set(false);
        rootWorker.execute(() -> {
            RootBridgeTransport active = rootTransport;
            rootTransport = null;
            if (active != null) active.close();
            if (directAdb != null) try { directAdb.disconnect(); } catch (Exception ignored) { }
            coordinator.disconnect();
        });
    }

    void resumeDirectChannelAfterWirelessSettings() {
        if (!directSettingsSuspended) return;
        directSettingsSuspended = false;
        if (channel == PrivilegeChannelPreference.Channel.ADB) startDirectChannel();
    }

    void pairDirectCode(String rawCode, java.util.function.Consumer<String> result) {
        String code = PairingCode.normalize(rawCode);
        if (code == null) { result.accept("Enter the six-digit pairing code"); return; }
        long attempt = pairingGeneration.incrementAndGet();
        directSettingsSuspended = false;
        rootWorker.execute(() -> {
            try {
                LocalAdbDiscovery.Endpoint endpoint = LocalAdbDiscovery.find(app, true, 25000);
                if (attempt != pairingGeneration.get()) return;
                if (directAdb == null) directAdb = new DirectAdbConnection(app);
                if (!directAdb.pair(endpoint.host(), endpoint.port(), code))
                    throw new java.io.IOException("pairing_rejected");
                if (attempt != pairingGeneration.get()) return;
                android.content.SharedPreferences prefs = app.getSharedPreferences("direct_adb", 0);
                prefs.edit()
                        .putBoolean("paired", true)
                        .remove("bridge_port")
                        .remove("bridge_token")
                        .apply();
                BridgeLog.info("direct_adb_pair_succeeded");
                mainHandler.post(() -> {
                    if (attempt == pairingGeneration.get()) result.accept("Paired. Connecting automatically…");
                });
                // Give adbd ~450ms to persist the newly paired key before TLS connect.
                try { Thread.sleep(450); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); return; }
                if (attempt != pairingGeneration.get()) return;
                channel = PrivilegeChannelPreference.Channel.ADB;
                PrivilegeChannelPreference.set(app, PrivilegeChannelPreference.Channel.ADB);
                directSettingsSuspended = false;
                long gen = privilegeGeneration.incrementAndGet();
                detachRootChannel();
                directStarting.set(true);
                RootBridgeTransport freshTransport = null;
                try {
                    if (connectDirectAdbWithRetry(gen)) {
                        freshTransport = RootBridgeTransport.startAdb(app, directAdb);
                        RootBridgeTransport ready = freshTransport;
                        worker.execute(() -> {
                            try {
                                if (gen == privilegeGeneration.get()
                                        && channel == PrivilegeChannelPreference.Channel.ADB) connectRoot(ready);
                                else ready.close();
                            } finally { directStarting.set(false); }
                        });
                    } else {
                        directStarting.set(false);
                    }
                } catch (Exception connErr) {
                    if (freshTransport != null) freshTransport.close();
                    directStarting.set(false);
                    String reason = connErr.getMessage() != null ? connErr.getMessage() : connErr.getClass().getSimpleName();
                    if (gen == privilegeGeneration.get())
                        status = "Direct connection failed: " + reason;
                    BridgeLog.info("direct_adb_post_pair_connect_failed type=" + connErr.getClass().getSimpleName()
                            + " reason=" + BridgeFailure.describe(connErr));
                }
            } catch (Exception error) {
                String failMsg = "Pairing failed. Keep the pairing-code window open and enter its current code again.";
                BridgeLog.info("direct_adb_pair_failed type=" + error.getClass().getSimpleName()
                        + " reason=" + BridgeFailure.describe(error));
                mainHandler.post(() -> { if (attempt == pairingGeneration.get()) result.accept(failMsg); });
            }
        });
    }

    void connectDirectPort(int port, java.util.function.Consumer<String> result) {
        if (port < 1024 || port > 65535) {
            if (result != null) mainHandler.post(() -> result.accept("Invalid port"));
            return;
        }
        app.getSharedPreferences("direct_adb", 0).edit()
                .putBoolean("paired", true)
                .putInt("manual_connect_port", port)
                .putInt("last_connect_port", port)
                .remove("bridge_port")
                .remove("bridge_token")
                .apply();
        channel = PrivilegeChannelPreference.Channel.ADB;
        PrivilegeChannelPreference.set(app, PrivilegeChannelPreference.Channel.ADB);
        directSettingsSuspended = false;
        long gen = privilegeGeneration.incrementAndGet();
        detachRootChannel();
        directStarting.set(true);
        status = "Connecting directly to port " + port + "…";
        rootWorker.execute(() -> {
            RootBridgeTransport freshTransport = null;
            try {
                if (directAdb == null) directAdb = new DirectAdbConnection(app);
                directAdb.disconnect();
                directAdb.setTimeout(5, java.util.concurrent.TimeUnit.SECONDS);
                boolean connected = false;
                Exception primaryErr = null;
                try {
                    connected = directAdb.connect("127.0.0.1", port);
                } catch (io.github.muntashirakon.adb.AdbPairingRequiredException pairingErr) {
                    throw pairingErr;
                } catch (Exception err) {
                    primaryErr = err;
                    String wifiIp = LocalAdbDiscovery.findBestLocalWifiIpv4();
                    if (wifiIp != null && !wifiIp.isEmpty()) {
                        try {
                            directAdb.disconnect();
                            connected = directAdb.connect(wifiIp, port);
                        } catch (io.github.muntashirakon.adb.AdbPairingRequiredException pairingErr) {
                            throw pairingErr;
                        } catch (Exception ignoredWifi) {
                            try { directAdb.disconnect(); } catch (Exception ignored2) { }
                        }
                    }
                } finally {
                    directAdb.setTimeout(15, java.util.concurrent.TimeUnit.SECONDS);
                }
                if (!connected) {
                    throw primaryErr != null ? primaryErr : new java.io.IOException("port_rejected:" + port);
                }
                if (directAdb.enableUsbDebuggingIfNeeded()) {
                    try { Thread.sleep(500); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
                    try { directAdb.disconnect(); directAdb.connect("127.0.0.1", port); } catch (Exception ignoredReconnect) { }
                }
                directAdb.applyStabilitySettings(app.getPackageName());
                if (app.getSharedPreferences("direct_adb", 0).getBoolean("offline_tcpip_5555", true)) {
                    if (directAdb.enableTcpip5555IfNeeded()) {
                        try { Thread.sleep(600); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
                        try {
                            directAdb.disconnect();
                            directAdb.setTimeout(3, java.util.concurrent.TimeUnit.SECONDS);
                            if (!directAdb.connect("127.0.0.1", 5555)) {
                                directAdb.connect("127.0.0.1", port);
                            }
                        } catch (Exception ignored5555) {
                            try { directAdb.connect("127.0.0.1", port); } catch (Exception ignored2) { }
                        } finally {
                            directAdb.setTimeout(15, java.util.concurrent.TimeUnit.SECONDS);
                        }
                    }
                }
                if (gen != privilegeGeneration.get()) {
                    directStarting.set(false);
                    return;
                }
                freshTransport = RootBridgeTransport.startAdb(app, directAdb);
                RootBridgeTransport ready = freshTransport;
                BridgeLog.info("direct_adb_manual_port_connected port=" + port);
                worker.execute(() -> {
                    try {
                        if (gen == privilegeGeneration.get()
                                && channel == PrivilegeChannelPreference.Channel.ADB) {
                            connectRoot(ready);
                        } else {
                            ready.close();
                        }
                    } finally {
                        directStarting.set(false);
                        if (result != null) mainHandler.post(() -> result.accept("Connected"));
                    }
                });
            } catch (io.github.muntashirakon.adb.AdbPairingRequiredException pairingRequired) {
                if (freshTransport != null) freshTransport.close();
                directStarting.set(false);
                String msg = AppLocalization.isPersian()
                        ? "ابتدا جفت‌سازی با کد ۶ رقمی لازم است، سپس پورت ۵ رقمی را وارد کنید."
                        : "Pairing required first. Pair with the 6-digit code, then connect by port.";
                if (gen == privilegeGeneration.get()) status = msg;
                BridgeLog.info("direct_adb_manual_port_pairing_required port=" + port);
                if (result != null) mainHandler.post(() -> result.accept(msg));
            } catch (Exception err) {
                if (freshTransport != null) freshTransport.close();
                directStarting.set(false);
                String reason = err.getMessage() != null ? err.getMessage() : err.getClass().getSimpleName();
                String msg = AppLocalization.isPersian()
                        ? "اتصال به پورت " + port + " ناموفق بود (" + reason + "). مطمئن شوید Wireless debugging روشن است."
                        : "Direct connection to port " + port + " failed: " + reason;
                if (gen == privilegeGeneration.get()) status = "Direct connection failed: " + reason;
                BridgeLog.info("direct_adb_manual_port_failed port=" + port + " reason=" + BridgeFailure.describe(err));
                if (result != null) mainHandler.post(() -> result.accept(msg));
            }
        });
    }

    void reconnectDirect() {
        if (channel == PrivilegeChannelPreference.Channel.ADB)
            worker.execute(this::handoffToDirectChannel);
        else setPrivilegeChannel(PrivilegeChannelPreference.Channel.ADB);
    }

    void applyOfflineTcpip5555Now() {
        rootWorker.execute(() -> {
            try {
                if (directAdb == null) directAdb = new DirectAdbConnection(app);
                LocalAdbDiscovery.Endpoint endpoint = LocalAdbDiscovery.find(app, false, 3000L);
                if (endpoint != null && directAdb.connect(endpoint.host(), endpoint.port())) {
                    if (directAdb.enableTcpip5555IfNeeded()) {
                        BridgeLog.info("direct_adb_tcpip_5555_applied_live");
                        Thread.sleep(800);
                        RootBridgeTransport current = rootTransport;
                        boolean alive = false;
                        if (current != null) {
                            try { current.status(); alive = true; } catch (Exception ignored2) { }
                        }
                        if (!alive && channel == PrivilegeChannelPreference.Channel.ADB && !directSettingsSuspended) {
                            detachRootChannel();
                            startDirectChannel();
                        }
                    }
                }
            } catch (Exception ignored) { }
        });
    }

    /** Stop the previous privileged PCM owner before the ADB shell claims port 17580. */
    private void handoffToDirectChannel() {
        if (directSettingsSuspended || channel != PrivilegeChannelPreference.Channel.ADB) return;
        if (rootTransport != null && bridgeRunning()) return;
        if (directStarting.get()) return;
        detachRootChannel();
        startDirectChannel();
    }

    /** Wireless-debugging pairing and the separate connect service are published asynchronously. */
    private boolean connectDirectAdbWithRetry(long generation) throws Exception {
        long deadline = android.os.SystemClock.elapsedRealtime() + 28_000;
        int attempts = 0;
        boolean usbDebugTried = false;
        boolean tcpip5555Tried = false;
        java.util.HashSet<String> failedEndpoints = new java.util.HashSet<>();
        Exception lastFailure = null;
        boolean stabilityApplied = false;
        boolean offlineTcpipEnabled = app.getSharedPreferences("direct_adb", 0)
                .getBoolean("offline_tcpip_5555", true);
        if (offlineTcpipEnabled) {
            try {
                directAdb.disconnect();
                directAdb.setTimeout(1, java.util.concurrent.TimeUnit.SECONDS);
                if (directAdb.connect("127.0.0.1", 5555)) {
                    directAdb.setTimeout(5, java.util.concurrent.TimeUnit.SECONDS);
                    if (stabilitySettingsAppliedOnce.compareAndSet(false, true)) {
                        if (directAdb.applyStabilitySettings(app.getPackageName())) {
                            BridgeLog.info("direct_adb_stability_settings_applied via=tcpip_5555");
                        } else {
                            stabilitySettingsAppliedOnce.set(false);
                        }
                    }
                    BridgeLog.info("direct_adb_connect_succeeded via=tcpip_5555");
                    return true;
                }
            } catch (Exception ignored) {
                // Port 5555 not open yet; proceed directly to wireless debugging discovery.
            } finally {
                directAdb.setTimeout(15, java.util.concurrent.TimeUnit.SECONDS);
            }
        }
        java.util.ArrayDeque<LocalAdbDiscovery.Endpoint> localCandidates = new java.util.ArrayDeque<>();
        while (android.os.SystemClock.elapsedRealtime() < deadline
                && generation == privilegeGeneration.get()
                && channel == PrivilegeChannelPreference.Channel.ADB) {
            attempts++;
            long remaining = deadline - android.os.SystemClock.elapsedRealtime();
            LocalAdbDiscovery.Endpoint endpoint = null;
            if (attempts % 4 == 1) failedEndpoints.clear();
            if (!localCandidates.isEmpty()) {
                endpoint = localCandidates.poll();
            } else {
                try {
                    endpoint = LocalAdbDiscovery.find(app, false, Math.min(2500L, remaining), failedEndpoints);
                } catch (Exception error) {
                    if (error instanceof InterruptedException) {
                        Thread.currentThread().interrupt();
                        throw error;
                    }
                    lastFailure = error;
                }
                // Automatic zero-mDNS local port discovery fallback (immune to VPN & OEM mDNS blocks)
                if (endpoint == null
                        && generation == privilegeGeneration.get()
                        && channel == PrivilegeChannelPreference.Channel.ADB) {
                    java.util.List<LocalAdbDiscovery.Endpoint> scanned =
                            LocalAdbDiscovery.discoverLocalConnectCandidates(app, failedEndpoints);
                    if (!scanned.isEmpty()) {
                        localCandidates.addAll(scanned);
                        endpoint = localCandidates.poll();
                    }
                }
            }
            if (generation != privilegeGeneration.get()
                    || channel != PrivilegeChannelPreference.Channel.ADB) return false;
            if (endpoint != null) {
                try {
                    directAdb.disconnect();
                    directAdb.setTimeout(3, java.util.concurrent.TimeUnit.SECONDS);
                    boolean connected = false;
                    try {
                        connected = directAdb.connect(endpoint.host(), endpoint.port());
                    } catch (io.github.muntashirakon.adb.AdbPairingRequiredException pairingErr) {
                        throw pairingErr;
                    } catch (Exception primaryErr) {
                        lastFailure = primaryErr;
                        String altHost = "127.0.0.1".equals(endpoint.host())
                                ? LocalAdbDiscovery.findBestLocalWifiIpv4() : "127.0.0.1";
                        if (altHost != null && !altHost.isEmpty()) {
                            try {
                                directAdb.disconnect();
                                connected = directAdb.connect(altHost, endpoint.port());
                            } catch (io.github.muntashirakon.adb.AdbPairingRequiredException pairingErr) {
                                throw pairingErr;
                            } catch (Exception ignoredAlt) {
                                try { directAdb.disconnect(); } catch (Exception ignored) { }
                            }
                        }
                    }
                    if (connected) {
                        app.getSharedPreferences("direct_adb", 0).edit()
                                .putInt("last_connect_port", endpoint.port()).apply();
                        if (!usbDebugTried) {
                            usbDebugTried = true;
                            if (directAdb.enableUsbDebuggingIfNeeded()) {
                                BridgeLog.info("direct_adb_usb_debugging_enabled reconnecting=true");
                                directAdb.disconnect();
                                failedEndpoints.clear();
                                Thread.sleep(600);
                                continue;
                            }
                        }
                        if (!stabilityApplied) {
                            stabilityApplied = true;
                            if (directAdb.applyStabilitySettings(app.getPackageName())) {
                                BridgeLog.info("direct_adb_stability_settings_applied via=wireless");
                            }
                        }
                        if (offlineTcpipEnabled && !tcpip5555Tried) {
                            tcpip5555Tried = true;
                            if (directAdb.enableTcpip5555IfNeeded()) {
                                BridgeLog.info("direct_adb_tcpip_5555_enabled_pre_launch reconnecting=true");
                                directAdb.disconnect();
                                failedEndpoints.clear();
                                Thread.sleep(750);
                                try {
                                    directAdb.setTimeout(2, java.util.concurrent.TimeUnit.SECONDS);
                                    if (directAdb.connect("127.0.0.1", 5555)) {
                                        BridgeLog.info("direct_adb_connect_succeeded via=tcpip_5555_post_enable");
                                        return true;
                                    }
                                } catch (Exception ignoredTcp) {
                                    try { directAdb.disconnect(); } catch (Exception ignored2) { }
                                } finally {
                                    directAdb.setTimeout(15, java.util.concurrent.TimeUnit.SECONDS);
                                }
                                continue;
                            }
                        }
                        BridgeLog.info("direct_adb_connect_succeeded attempts=" + attempts + " port=" + endpoint.port());
                        return true;
                    }
                    failedEndpoints.add(endpoint.host() + ":" + endpoint.port());
                    lastFailure = new java.io.IOException("adb_connect_rejected:" + endpoint.port());
                } catch (io.github.muntashirakon.adb.AdbPairingRequiredException error) {
                    lastFailure = error;
                    // Right after pairing, adbd may take a moment to commit the new key; retry a few times.
                    if (attempts >= 5) throw error;
                } catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt();
                    throw interrupted;
                } catch (java.io.IOException error) {
                    failedEndpoints.add(endpoint.host() + ":" + endpoint.port());
                    lastFailure = error;
                } finally {
                    directAdb.setTimeout(15, java.util.concurrent.TimeUnit.SECONDS);
                }
            }
            if (attempts == 1 || attempts % 5 == 0) {
                BridgeLog.info("direct_adb_connect_retry attempt=" + attempts
                        + " phase=" + (endpoint == null ? "discover" : "connect")
                        + " reason=" + (lastFailure == null ? "endpoint_unavailable"
                            : lastFailure.getClass().getSimpleName()));
            }
            long pause = Math.min(350L, deadline - android.os.SystemClock.elapsedRealtime());
            if (pause > 0) Thread.sleep(pause);
        }
        if (generation != privilegeGeneration.get()
                || channel != PrivilegeChannelPreference.Channel.ADB) return false;
        BridgeLog.info("direct_adb_connect_exhausted attempts=" + attempts
                + " reason=" + (lastFailure == null ? "connection_service_not_found"
                    : lastFailure.getClass().getSimpleName()));
        if (lastFailure != null) throw lastFailure;
        throw new java.io.IOException("connection_service_not_found");
    }

    private static boolean isLocalAdbHost(String host) throws Exception {
        java.net.InetAddress address = java.net.InetAddress.getByName(host);
        return address.isLoopbackAddress() || java.net.NetworkInterface.getByInetAddress(address) != null;
    }

    boolean useSu() {
        return app.getSharedPreferences("direct_adb", 0).getBoolean("prefer_su", false);
    }

    void selectSu(boolean enable) {
        if (directStarting.get() || !CallRepository.callIDs().isEmpty()) return;
        directSettingsSuspended = false;
        app.getSharedPreferences("direct_adb", 0).edit().putBoolean("prefer_su", enable).apply();
        worker.execute(this::restartRootChannel);
    }

    private void startDirectChannel() {
        if (directSettingsSuspended || channel != PrivilegeChannelPreference.Channel.ADB || rootTransport != null
                || !directStarting.compareAndSet(false, true)) return;
        long generation = privilegeGeneration.get();
        boolean su = useSu();
        status = su ? "Waiting for superuser authorization…" : "Connecting directly…";
        rootWorker.execute(() -> {
            RootBridgeTransport transport = null;
            try {
                transport = RootBridgeTransport.reconnectExisting(app);
                if (transport == null && su) transport = RootBridgeTransport.startSu(app);
                if (transport == null) {
                    android.content.SharedPreferences prefs = app.getSharedPreferences("direct_adb", 0);
                    if (!prefs.getBoolean("paired", false) && prefs.getString("host", "").isEmpty())
                        throw new IllegalStateException("pairing_required");
                    if (directAdb == null) directAdb = new DirectAdbConnection(app);
                    if (!connectDirectAdbWithRetry(generation)) return;
                    transport = RootBridgeTransport.startAdb(app, directAdb);
                }
                RootBridgeTransport ready = transport;
                worker.execute(() -> {
                    try {
                        if (generation == privilegeGeneration.get()
                                && channel == PrivilegeChannelPreference.Channel.ADB) connectRoot(ready);
                        else ready.close();
                    } finally { directStarting.set(false); }
                });
                return;
            } catch (Exception error) {
                if (transport != null) {
                    try { transport.close(); } finally { transport = null; }
                }
                directAutoRecoverBackoffMs = Math.min(directAutoRecoverBackoffMs * 2L, 120_000L);
                if (generation == privilegeGeneration.get()) {
                    if (su) {
                        app.getSharedPreferences("direct_adb", 0).edit().putBoolean("prefer_su", false).apply();
                        status = "Root unavailable. Check superuser authorization and shell support.";
                        if (app.getSharedPreferences("direct_adb", 0).getBoolean("paired", false))
                            mainHandler.postDelayed(this::startDirectChannel, 1500);
                    } else status = "Direct connection unavailable. Open direct setup and check Wireless debugging.";
                }
                BridgeLog.info("direct_adb_start_failed type=" + error.getClass().getSimpleName() + " reason=" + BridgeFailure.describe(error));
            } finally {
                if (transport == null) {
                    directStarting.set(false);
                    if (generation==privilegeGeneration.get() && !directSettingsSuspended
                            && channel==PrivilegeChannelPreference.Channel.ADB
                            && app.getSharedPreferences("direct_adb",0).getBoolean("paired",false)) {
                        long delay=Math.min(directAutoRecoverBackoffMs,30_000L);
                        mainHandler.postDelayed(()->{
                            if (generation==privilegeGeneration.get() && !directSettingsSuspended
                                    && !coordinator.connected() && !directStarting.get()
                                    && channel==PrivilegeChannelPreference.Channel.ADB)
                                refreshBridgeStatus();
                        },delay);
                    }
                }
            }
        });
    }

    private volatile PrivilegeChannelPreference.Channel channel;
    private final java.util.concurrent.atomic.AtomicLong audioWatchdogGeneration = new java.util.concurrent.atomic.AtomicLong();
    private volatile boolean audioWatchdogActive;
    private String audioWatchdogKey = "";
    private final ExecutorService audioProbeWorker = Executors.newSingleThreadExecutor();
    private final AtomicBoolean audioProbeInFlight = new AtomicBoolean();
    private volatile String lastPCMHealthReport = "";
    private final AudioHealthReportCache audioHealthReport = new AudioHealthReportCache();
    private volatile long lastPCMHealthLogAt;
    private DialerRoleCallback pendingRoleCallback;
    private boolean roleRequestInFlight;

    // Serialize mute and restore, independently of status polling and ADB maintenance.
    private final ExecutorService outputWorker = Executors.newSingleThreadExecutor(
            task -> new Thread(task, "itamas-call-output"));

    private void applyCallOutput(boolean muted, String transport) throws Exception {
        boolean incoming = false;
        if (muted && (android.os.Build.VERSION.SDK_INT >= 33 || PrivilegedBridgeProtocol.TRANSPORT_VOBLE.equals(transport))) {
            for (String id : CallRepository.callIDs()) {
                if (CallRepository.isRemoteOwned(id) && !CallRepository.isOutgoing(id)) {
                    incoming = true;
                    break;
                }
            }
        }
        // Only a single remotely answered ringing call can reserve a physical route.
        java.util.Set<String> ids = CallRepository.callIDs();
        boolean reserve = incoming && android.os.Build.VERSION.SDK_INT >= 33 && ids.size() == 1
                && ids.stream().anyMatch(id -> CallRepository.isRemoteOwned(id)
                    && !CallRepository.isLocallyOwnedOnAndroid(id)
                    && CallRepository.state(id) == android.telecom.Call.STATE_RINGING);
        boolean passive = muted && !incoming && android.os.Build.VERSION.SDK_INT >= 33
                && ids.size() == 1 && CallRepository.state(ids.iterator().next()) == android.telecom.Call.STATE_RINGING;
        coordinator.setLocalOutputMuted(muted, transport, incoming, reserve, passive);
    }

    private ItamasBridgeManager(Context context) {
        app = context.getApplicationContext();
        try { coordinator.setOutputPolicy(AppConfig.callAudioVolumePolicy(app)); }
        catch (Exception error) { throw new IllegalStateException(error); }
        muteRetrier = new MuteRequestRetrier(new MuteRequestRetrier.Scheduler() {
            @Override public void execute(Runnable task) { outputWorker.execute(task); }
            @Override public void schedule(Runnable task, long delayMillis) {
                mainHandler.postDelayed(() -> outputWorker.execute(task), delayMillis);
            }
        }, new MuteRequestRetrier.Action() {
            @Override public void apply(boolean muted) throws Exception {
                applyCallOutput(muted, PrivilegedBridgeProtocol.TRANSPORT_VOWLAN);
            }
            @Override public void apply(boolean muted, String transport) throws Exception {
                applyCallOutput(muted, transport);
            }
        }, (muted, error) -> {
            if (error != null) {
                status = "Native call volume control failed";
                BridgeLog.error("itamas_local_output_failed target_muted=" + muted, error);
            } else if (coordinator.connected()) {
                status = "Direct ADB Connected · " + coordinator.lastResult();
                BridgeLog.info("direct_local_output target_muted=" + muted
                        + " result=" + coordinator.lastResult());
            } else {
                BridgeLog.info("privileged_local_output_queued target_muted=" + muted);
            }
            BridgeLog.watchdog("audio_watchdog phase=" + (muted ? "mute" : "restore")
                    + " success=" + (error == null && coordinator.connected())
                    + " result=" + coordinator.lastResult()
                    + " error=" + (error == null ? "none" : error.getClass().getSimpleName())
                    + " acoustic_check=unavailable");
        });
        channel = PrivilegeChannelPreference.Channel.ADB;
        handoffToDirectChannel();
        SMSCommandExecutor.setPrivilegedSender(this::sendSms);
        directKeepalive.scheduleWithFixedDelay(() -> {
            try {
                if (channel == PrivilegeChannelPreference.Channel.ADB && !directSettingsSuspended) {
                    refreshBridgeStatus();
                    if (android.os.Build.VERSION.SDK_INT >= 33) refreshStandbyOutput(true);
                }
            } catch (Throwable ignored) { }
        }, 45L, 45L, java.util.concurrent.TimeUnit.SECONDS);
        registerDirectWifiCallback();
    }

    void requestBackgroundAccess(java.util.function.Consumer<String> done) {
        rootWorker.execute(() -> {
            String result = "unavailable";
            try {
                RootBridgeTransport current = rootTransport;
                if (current != null) result = current.allowOwnBackgroundUsage();
            } catch (Exception error) { BridgeLog.error("background_access_failed", error); }
            String outcome = result;
            mainHandler.postDelayed(() -> done.accept(outcome), 800L);
        });
    }

    private void registerDirectWifiCallback() {
        try {
            android.net.ConnectivityManager cm =
                    (android.net.ConnectivityManager) app.getSystemService(Context.CONNECTIVITY_SERVICE);
            if (cm == null) return;
            android.net.NetworkRequest request = new android.net.NetworkRequest.Builder()
                    .addTransportType(android.net.NetworkCapabilities.TRANSPORT_WIFI)
                    .build();
            cm.registerNetworkCallback(request, new android.net.ConnectivityManager.NetworkCallback() {
                @Override public void onAvailable(android.net.Network network) {
                    directAutoRecoverBackoffMs = 15_000L;
                    lastDirectAutoRecoverAt = 0L;
                    if (channel == PrivilegeChannelPreference.Channel.ADB
                            && !directSettingsSuspended
                            && !coordinator.connected()
                            && !directStarting.get()) {
                        android.content.SharedPreferences prefs = app.getSharedPreferences("direct_adb", 0);
                        if (prefs.getBoolean("paired", false) || !prefs.getString("host", "").isEmpty()) {
                            BridgeLog.info("direct_adb_wifi_available_recover");
                            mainHandler.postDelayed(() -> {
                                if (channel == PrivilegeChannelPreference.Channel.ADB
                                        && !directSettingsSuspended
                                        && !coordinator.connected()
                                        && !directStarting.get()) {
                                    startDirectChannel();
                                }
                            }, 1_500L);
                        }
                    }
                }
            });
        } catch (Throwable ignored) { }
    }

    private boolean isWifiConnected() {
        try {
            android.net.ConnectivityManager cm =
                    (android.net.ConnectivityManager) app.getSystemService(Context.CONNECTIVITY_SERVICE);
            if (cm == null) return false;
            android.net.Network active = cm.getActiveNetwork();
            if (active == null) return false;
            android.net.NetworkCapabilities caps = cm.getNetworkCapabilities(active);
            return caps != null && caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI);
        } catch (Throwable ignored) {
            return false;
        }
    }

    static ItamasBridgeManager initialize(Context context) {
        return get(context);
    }

    static ItamasBridgeManager get(Context context) {
        ItamasBridgeManager value = instance;
        if (value != null) return value;
        synchronized (ItamasBridgeManager.class) {
            if (instance == null) instance = new ItamasBridgeManager(context);
            return instance;
        }
    }

    private void connectRoot(RootBridgeTransport root) {
        synchronized (this) {
            if (rootTransport == root) return;
            if (rootTransport != null && coordinator.connected()) {
                // A reattached handle can point to the running daemon. close()
                // sends shutdown, so only detach the duplicate client.
                if (root.sameDaemon(rootTransport)) root.detach();
                else root.close();
                return;
            }
            if (rootTransport != null) detachRootChannel();
            try {
                rootTransport = root;
                coordinator.connect(root);
                if (android.os.Build.VERSION.SDK_INT >= 33) refreshStandbyOutput(true);
                lastDirectBridgeConnectedAt = android.os.SystemClock.elapsedRealtime();
                directAutoRecoverBackoffMs = 15_000L;
                status = activePrivilegeLabel() + " Connected · " + root.status();
                BridgeLog.info("direct_bridge_connected " + status);
                runPendingRootDialerRoleRequest(root);
            } catch (Exception error) {
                rootTransport = null;
                coordinator.disconnect();
                root.close();
                status = "Audio Bridge startup failed: " + error.getMessage();
                BridgeLog.error("direct_pcm_connect_failed", error);
            }
        }
    }

    void setPrivilegeChannel(PrivilegeChannelPreference.Channel value) {
        channel = PrivilegeChannelPreference.Channel.ADB;
        PrivilegeChannelPreference.set(app, PrivilegeChannelPreference.Channel.ADB);
        worker.execute(this::handoffToDirectChannel);
    }

    private void detachRootChannel() {
        RootBridgeTransport old;
        synchronized (this) {
            old = rootTransport;
            rootTransport = null;
            coordinator.disconnect();
        }
        if (old != null) old.detach();
    }

    void requestPermission() {
        startDirectChannel();
    }

    void ensureStarted() {
        startDirectChannel();
    }

    String smsPreflight() {
        return "direct_adb";
    }

    private static ItamasBridgeManager requireManager(Context context) {
        if (context != null) return get(context);
        ItamasBridgeManager manager = instance;
        if (manager == null) throw new IllegalStateException("Direct ADB bridge unavailable");
        return manager;
    }

    public static void setMobileData(Context context, boolean enabled) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        RootBridgeTransport root = manager.awaitDirectControlBridge();
        if ("ok".equals(root.setMobileData(enabled))) return;
        throw new IllegalStateException("Android mobile data command failed");
    }

    private static boolean isLocalPcmBridgeListening() {
        try (java.net.Socket probe = new java.net.Socket()) {
            probe.connect(new java.net.InetSocketAddress("127.0.0.1", 17580), 200);
            return true;
        } catch (Exception ignored) {
            return false;
        }
    }

    /** Ensure localhost DirectBridgeMain and its PCM listener (port 17580) are alive before a call. */
    public static boolean ensureAudioBridgeReady(Context context) {
        if (isLocalPcmBridgeListening()) return true;
        ItamasBridgeManager manager = instance != null ? instance : (context != null ? get(context) : null);
        if (manager == null) return false;
        RootBridgeTransport active = manager.rootTransport;
        if (active == null && manager.channel == PrivilegeChannelPreference.Channel.ADB) {
            active = RootBridgeTransport.reconnectExisting(context);
            if (active != null) {
                manager.connectRoot(active);
                active = manager.rootTransport;
            }
        }
        if (active != null) {
            try {
                active.startBridge();
                return true;
            } catch (Exception ignored) {
                if (manager.channel == PrivilegeChannelPreference.Channel.ADB) {
                    RootBridgeTransport retry = RootBridgeTransport.reconnectExisting(context);
                    if (retry != null) {
                        synchronized(manager) {
                            if (manager.rootTransport==active) manager.detachRootChannel();
                            manager.connectRoot(retry);
                        }
                        if (manager.bridgeRunning()) return true;
                    }
                }
            }
        }
        if (manager.channel == PrivilegeChannelPreference.Channel.ADB && !manager.directSettingsSuspended) {
            // Never kill a bridge that is already starting or just connected while port 17580 binds.
            if (manager.directStarting.get()) return false;
            if (android.os.SystemClock.elapsedRealtime() - manager.lastDirectBridgeConnectedAt < 3_500L
                    && manager.rootTransport != null) {
                return false;
            }
            synchronized(manager) {
                if (manager.rootTransport==active && active!=null && !isLocalPcmBridgeListening())
                    manager.detachRootChannel();
            }
            manager.startDirectChannel();
        }
        return false;
    }

    public static boolean isMobileDataEnabled(Context context) {
        try {
            Context appCtx = context != null ? context.getApplicationContext()
                    : (instance != null ? instance.app : null);
            if (appCtx != null) {
                android.telephony.TelephonyManager tm = appCtx.getSystemService(android.telephony.TelephonyManager.class);
                if (tm != null && android.os.Build.VERSION.SDK_INT >= 26) {
                    try {
                        int dataSub = android.telephony.SubscriptionManager.getDefaultDataSubscriptionId();
                        if ((android.os.Build.VERSION.SDK_INT < 29 ? dataSub >= 0 : android.telephony.SubscriptionManager.isValidSubscriptionId(dataSub))) {
                            return tm.createForSubscriptionId(dataSub).isDataEnabled();
                        }
                        return tm.isDataEnabled();
                    } catch (SecurityException ignored) { }
                }
                return android.provider.Settings.Global.getInt(
                        appCtx.getContentResolver(), "mobile_data", 1) != 0;
            }
            return true;
        } catch (Exception ignored) {
            return true;
        }
    }

    public static void setAirplaneMode(boolean enabled) throws Exception {
        setAirplaneMode(null, enabled);
    }

    public static void setAirplaneMode(Context context, boolean enabled) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        RootBridgeTransport root = manager.awaitDirectControlBridge();
        if ("ok".equals(root.setAirplaneMode(enabled))) return;
        throw new IllegalStateException("Android airplane mode command failed");
    }

    public static String getHotspotConfig(Context context) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().getHotspotConfig();
    }

    public static String setHotspotConfig(Context context, String configJson) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().setHotspotConfig(configJson);
    }

    public static boolean isWifiEnabled(Context context) {
        try {
            Context appCtx = context != null ? context.getApplicationContext()
                    : (instance != null ? instance.app : null);
            if (appCtx != null) {
                android.net.wifi.WifiManager wm = appCtx.getSystemService(android.net.wifi.WifiManager.class);
                if (wm != null) return wm.isWifiEnabled();
            }
        } catch (Exception ignored) { }
        return false;
    }

    public static String connectedWifiSsid(Context context) {
        try {
            Context appCtx = context != null ? context.getApplicationContext()
                    : (instance != null ? instance.app : null);
            if (appCtx != null) {
                android.net.wifi.WifiManager wm = appCtx.getSystemService(android.net.wifi.WifiManager.class);
                if (wm != null && wm.isWifiEnabled()) {
                    @SuppressWarnings("deprecation")
                    android.net.wifi.WifiInfo info = wm.getConnectionInfo();
                    if (info != null && info.getSSID() != null) {
                        String raw = info.getSSID().trim();
                        if (raw.startsWith("\"") && raw.endsWith("\"") && raw.length() >= 2) {
                            raw = raw.substring(1, raw.length() - 1);
                        }
                        if (!raw.isEmpty() && !"<unknown ssid>".equalsIgnoreCase(raw)) return raw;
                    }
                }
            }
        } catch (Exception ignored) { }
        return "";
    }

    public static void setWifiEnabled(Context context, boolean enabled) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        if ("ok".equals(manager.awaitDirectControlBridge().setWifiEnabled(enabled))) return;
        throw new IllegalStateException("Android Wi-Fi command failed");
    }

    public static String wifiScan(Context context) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().wifiScan();
    }

    public static String wifiConnect(Context context, String configJson) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().wifiConnect(configJson);
    }

    public static void wifiForget(Context context, int networkId) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        if ("ok".equals(manager.awaitDirectControlBridge().wifiForget(networkId))) return;
        throw new IllegalStateException("Android Wi-Fi forget failed");
    }

    public static String sendUssd(Context context, int subscription, String code) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().sendUssd(subscription, code);
    }

    public static String ussdReply(Context context, String input) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().ussdReply(input);
    }

    public static void ussdCancel(Context context) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        manager.awaitDirectControlBridge().ussdCancel();
    }

    public static String waitUssdDialog(Context context, boolean forceDismiss) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().waitUssdDialog(forceDismiss);
    }

    public static String radioSnapshot(Context context) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().radioSnapshot();
    }

    public static String preferredNetworks(Context context) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        return manager.awaitDirectControlBridge().preferredNetworks();
    }

    public static String setHotspot(boolean enabled) throws Exception {
        return setHotspot(null, enabled);
    }

    public static String setHotspot(Context context, boolean enabled) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        manager.cachedHotspotKnown = false;
        RootBridgeTransport root = manager.awaitDirectControlBridge();
        BridgeLog.info("network_hotspot_route=direct_adb");
        String result;
        try {
            result = root.setHotspot(enabled);
        } catch (RootBridgeTransport.RemoteCommandException commandErr) {
            // DirectBridgeMain (Audio Bridge) is still alive; never tear it down on a command error.
            Thread.sleep(800);
            try {
                if (isHotspotEnabled(context, true) == enabled) {
                    return new org.json.JSONObject().put("enabled", enabled).put("ssid", "").put("password", "").toString();
                }
            } catch (Exception ignored) { }
            throw commandErr;
        } catch (java.net.SocketTimeoutException timeoutErr) {
            Thread.sleep(350);
            try {
                if (isHotspotEnabled(context, true) == enabled) {
                    return new org.json.JSONObject().put("enabled", enabled).put("ssid", "").put("password", "").toString();
                }
            } catch (Exception ignored) { }
            throw timeoutErr;
        } catch (java.io.IOException transportErr) {
            Thread.sleep(350);
            try {
                if (isHotspotEnabled(context, true) == enabled) {
                    return new org.json.JSONObject().put("enabled", enabled).put("ssid", "").put("password", "").toString();
                }
            } catch (Exception ignored) { }
            // Only invalidate if the local DirectBridgeMain socket itself is truly dead.
            boolean alive = false;
            try { root.status(); alive = true; } catch (Exception ignored) { }
            if (!alive) {
                manager.invalidateStaleDirectTransport(root);
                root = manager.awaitDirectControlBridge();
                result = root.setHotspot(enabled);
            } else {
                throw transportErr;
            }
        }
        if (result == null || (!"ok".equals(result) && !result.startsWith("{"))) {
            throw new IllegalStateException("Android hotspot command failed");
        }
        manager.cachedHotspotEnabled = enabled;
        manager.cachedHotspotAt = android.os.SystemClock.elapsedRealtime();
        manager.cachedHotspotKnown = true;
        return result;
    }

    public static boolean isHotspotEnabled() throws Exception {
        return isHotspotEnabled(null, false);
    }

    public static boolean isHotspotEnabled(Context context) throws Exception {
        return isHotspotEnabled(context, false);
    }

    private static boolean isHotspotEnabled(Context context, boolean forceFresh) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        try {
            android.net.wifi.WifiManager wifi = manager.app.getSystemService(android.net.wifi.WifiManager.class);
            if (wifi != null) {
                Object state = wifi.getClass().getMethod("getWifiApState").invoke(wifi);
                if (state instanceof Integer code) {
                    boolean active = code == 13;
                    manager.cachedHotspotEnabled = active;
                    manager.cachedHotspotAt = android.os.SystemClock.elapsedRealtime();
                    manager.cachedHotspotKnown = true;
                    return active;
                }
            }
        } catch (Exception ignored) { }
        long now = android.os.SystemClock.elapsedRealtime();
        if (!forceFresh && manager.cachedHotspotKnown && now - manager.cachedHotspotAt < 4_000L) {
            return manager.cachedHotspotEnabled;
        }
        RootBridgeTransport root = manager.rootTransport;
        if (root != null) {
            String result = root.hotspotStatus();
            if ("true".equals(result) || "false".equals(result)) {
                boolean active = Boolean.parseBoolean(result);
                manager.cachedHotspotEnabled = active;
                manager.cachedHotspotAt = android.os.SystemClock.elapsedRealtime();
                manager.cachedHotspotKnown = true;
                return active;
            }
        }
        if (!forceFresh && manager.cachedHotspotKnown) {
            return manager.cachedHotspotEnabled;
        }
        throw new IllegalStateException("Android hotspot status unavailable");
    }

    public static String changeNetworkMode(int subscription, String mode) throws Exception {
        return changeNetworkMode(null, subscription, mode);
    }

    public static String changeNetworkMode(Context context, int subscription, String mode) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        RootBridgeTransport root = manager.awaitDirectControlBridge();
        BridgeLog.info("network_mode_route=direct_adb");
        try {
            return root.setNetworkMode(subscription, mode);
        } catch (RootBridgeTransport.RemoteCommandException commandErr) {
            throw commandErr;
        } catch (java.io.IOException transportClosed) {
            boolean alive = false;
            try { root.status(); alive = true; } catch (Exception ignored) { }
            if (!alive) {
                manager.invalidateStaleDirectTransport(root);
                return manager.awaitDirectControlBridge().setNetworkMode(subscription, mode);
            }
            throw transportClosed;
        }
    }

    public static String changeApn(int subscription, String value) throws Exception {
        return changeApn(null, subscription, value);
    }

    public static String changeApn(Context context, int subscription, String value) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        RootBridgeTransport root = manager.awaitDirectControlBridge();
        BridgeLog.info("network_apn_route=direct_adb");
        try {
            return root.apn(subscription, value);
        } catch (RootBridgeTransport.RemoteCommandException commandErr) {
            throw commandErr;
        } catch (java.net.SocketTimeoutException timeout) {
            // Never tear down the live localhost audio bridge on a slow OEM APN query (e.g. screen off).
            throw timeout;
        } catch (java.io.IOException transportClosed) {
            boolean alive = false;
            try { root.status(); alive = true; } catch (Exception ignored) { }
            if (!alive) {
                manager.invalidateStaleDirectTransport(root);
                return manager.awaitDirectControlBridge().apn(subscription, value);
            }
            throw transportClosed;
        }
    }

    public static String changeDataSIM(int subscription) throws Exception {
        return changeDataSIM(null, subscription);
    }

    public static String changeDataSIM(Context context, int subscription) throws Exception {
        ItamasBridgeManager manager = requireManager(context);
        RootBridgeTransport root = manager.awaitDirectControlBridge();
        return root.setDataSIM(subscription);
    }

    private synchronized void invalidateStaleDirectTransport(RootBridgeTransport stale) {
        if (stale != null && rootTransport == stale) {
            rootTransport = null;
            coordinator.disconnect();
            stale.close();
        }
    }

    /**
     * Ensures the Direct ADB shell bridge (DirectBridgeMain, same as the Audio Bridge)
     * is connected without iTamas. If Direct ADB is not paired yet, launches the
     * Wireless Debugging pairing notification automatically.
     */
    private RootBridgeTransport awaitDirectControlBridge() throws Exception {
        RootBridgeTransport ready = rootTransport;
        if (ready != null) {
            try {
                ready.status();
                return ready;
            } catch (Exception dead) {
                invalidateStaleDirectTransport(ready);
            }
        }
        RootBridgeTransport reattached = RootBridgeTransport.reconnectExisting(app);
        if (reattached != null) {
            connectRoot(reattached);
            return reattached;
        }
        android.content.SharedPreferences pairing = app.getSharedPreferences("direct_adb", 0);
        if (!useSu() && !pairing.getBoolean("paired", false) && pairing.getString("host", "").isEmpty()) {
            triggerDirectAdbPairingSetup();
            throw new IllegalStateException("Direct ADB not paired yet; Wireless debugging pairing notification started on Android (no iTamas needed)");
        }
        directSettingsSuspended = false;
        startDirectChannel();
        long deadline = android.os.SystemClock.elapsedRealtime() + 8_000;
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            ready = rootTransport;
            if (ready != null) return ready;
            Thread.sleep(150);
        }
        BridgeLog.info("network_direct_adb_timeout status=" + status);
        throw new IllegalStateException("Direct ADB did not connect; turn on Wireless debugging on Android (no iTamas needed)");
    }

    private void triggerDirectAdbPairingSetup() {
        try {
            android.content.SharedPreferences prefs = app.getSharedPreferences("direct_adb", 0);
            if (!prefs.getBoolean("paired", false)) {
                prefs.edit().putBoolean("pairing_in_progress", true).apply();
                app.startForegroundService(new Intent(app, DirectPairingService.class)
                        .setAction(DirectPairingService.BEGIN));
                BridgeLog.info("direct_adb_auto_pairing_prompt_started");
            }
        } catch (Exception error) {
            BridgeLog.info("direct_adb_auto_pairing_prompt_failed reason=" + error.getClass().getSimpleName());
        }
    }

    String sendSms(String destination, String body, int subscriptionId) {
        RootBridgeTransport root = rootTransport;
        if (root == null) return "unavailable";
        try {
            return root.sendSms(destination, body, subscriptionId);
        } catch (Exception error) {
            return "error:direct";
        }
    }

    boolean dialerRoleAutomationAuthorized() {
        return rootTransport != null;
    }

    boolean dialerRoleAutomationAvailable() {
        return rootTransport != null;
    }

    void ensureDialerRole(boolean requestPermission, DialerRoleCallback callback) {
        synchronized (roleLock) {
            pendingRoleCallback = callback;
        }
        RootBridgeTransport root = rootTransport;
        if (root != null) {
            runPendingRootDialerRoleRequest(root);
            return;
        }
        finishDialerRoleRequest(false, "Direct ADB channel unavailable");
    }

    private void runPendingRootDialerRoleRequest(RootBridgeTransport root) {
        DialerRoleCallback callback;
        synchronized (roleLock) {
            if (pendingRoleCallback == null || roleRequestInFlight) return;
            roleRequestInFlight = true;
            callback = pendingRoleCallback;
        }
        worker.execute(() -> {
            try {
                String result = root.ensureDialerRole();
                BridgeLog.info("direct_dialer_role_applied result=" + result);
                finishDialerRoleRequest(callback, true, result);
            } catch (Exception error) {
                BridgeLog.error("direct_dialer_role_failed", error);
                finishDialerRoleRequest(callback, false, "Default Phone Roles Not Accepted by System");
            }
        });
    }

    private void finishDialerRoleRequest(boolean success, String detail) {
        DialerRoleCallback callback;
        synchronized (roleLock) {
            callback = pendingRoleCallback;
        }
        if (callback != null) finishDialerRoleRequest(callback, success, detail);
    }

    private void finishDialerRoleRequest(
            DialerRoleCallback callback, boolean success, String detail) {
        boolean deliver;
        synchronized (roleLock) {
            deliver = pendingRoleCallback == callback;
            if (deliver) pendingRoleCallback = null;
            roleRequestInFlight = false;
        }
        if (deliver) mainHandler.post(() -> callback.onResult(success, detail));
    }

    void refreshCallAudioVolumePolicy() {
        worker.execute(() -> {
            try {
                coordinator.setOutputPolicy(AppConfig.callAudioVolumePolicy(app));
                status = coordinator.connected() ? "Volume strategy applied · " + coordinator.lastResult() : "Volume policy saved, waiting for permission service connection";
                BridgeLog.info("call_audio_volume_policy=" + AppConfig.callAudioVolumePolicy(app));
            } catch (Exception error) {
                status = "Volume policy application failed, please restart permissions service";
                BridgeLog.error("call_audio_volume_policy_failed", error);
            }
        });
    }

    void refreshStandbyOutput(boolean heartbeat) {
        if (android.os.Build.VERSION.SDK_INT < 33) return;
        outputWorker.execute(() -> {
            RootBridgeTransport root = rootTransport;
            if (root == null) return;
            try {
                boolean local = CallRepository.callIDs().stream().anyMatch(id ->
                        CallRepository.isLocallyOwnedOnAndroid(id)
                        && CallRepository.state(id) != android.telecom.Call.STATE_DISCONNECTED);
                root.updateStandby(local, heartbeat);
            } catch (Exception error) { BridgeLog.error("standby_output_failed", error); }
        });
    }

    void afterPendingOutput(Runnable completion) {
        outputWorker.execute(() -> mainHandler.post(completion));
    }

    void setLocalOutputMuted(boolean muted) {
        setLocalOutputMuted(muted, PrivilegedBridgeProtocol.TRANSPORT_VOWLAN);
    }

    /** VoBLE and VoWLAN need different stream policies; other callers default to VoWLAN. */
    void setLocalOutputMuted(boolean muted, String transport) {
        muteRetrier.requestWithTransport(muted, transport);
    }

    void setLocalMicMuted(boolean muted) {
        long revision = micRevision.incrementAndGet();
        micWorker.execute(() -> {
            if (micRevision.get() != revision) return;
            String result = "local_only";
            try {
                RootBridgeTransport root = rootTransport;
                if (root != null) {
                    result = root.setLocalMicMuted(muted);
                }
            } catch (Throwable error) {
                result = "privileged_error:" + error.getClass().getSimpleName();
            }
            if (micRevision.get() != revision) return;
            try {
                android.media.AudioManager am = app.getSystemService(android.media.AudioManager.class);
                if (am != null) am.setMicrophoneMute(muted);
            } catch (Throwable ignored) { }
            BridgeLog.info("local_mic_privileged_mute target=" + muted + " result=" + result);
        });
    }

    String queryRecentSmsPrivileged(long sinceMs, int limit) {
        try {
            RootBridgeTransport root = rootTransport;
            if (root != null) {
                return root.recentSms(sinceMs, limit);
            }
        } catch (Throwable ignored) { }
        return "[]";
    }

    void sleepScreen() {
        worker.execute(() -> {
            String result = "unavailable";
            try {
                RootBridgeTransport root = rootTransport;
                if (root != null) {
                    result = root.sleepScreen();
                }
            } catch (Throwable error) {
                result = "error:" + error.getClass().getSimpleName();
            }
            BridgeLog.info("remote_call_screen_sleep result=" + result);
        });
    }

    // Invalidate queued checks immediately when the remote owner or native call changes.
    synchronized void updateAudioWatchdog(boolean active, String key, String transports) {
        if (audioWatchdogActive == active && audioWatchdogKey.equals(key)) return;
        audioWatchdogActive = active;
        audioWatchdogKey = key;
        AutomaticCallRoute.watch(active ? key : "");
        long generation = audioWatchdogGeneration.incrementAndGet();
        if (!active) {
            worker.execute(() -> BridgeLog.watchdog("audio_watchdog phase=stop generation=" + generation));
            return;
        }
        worker.execute(() -> {
            if (!watchdogCurrent(generation)) return;
            BridgeLog.watchdog("audio_watchdog phase=start generation=" + generation + " " + transports
                    + " app=" + AppInformation.version(app) + " sdk=" + android.os.Build.VERSION.SDK_INT
                    + " manufacturer=" + android.os.Build.MANUFACTURER + " model=" + android.os.Build.MODEL);
            RemoteAudioWatchdog monitor = new RemoteAudioWatchdog(new RemoteAudioWatchdog.Backend() {
                public AudioWatchdogSnapshot probe() throws Exception {
                    AudioWatchdogSnapshot sample = boundedAudioProbe();
                    if (watchdogCurrent(generation) && coordinator.desiredMuted()) {
                        try { AutomaticCallRoute.learn(sample); }
                        catch (RuntimeException ignored) { /* Preference failures must not trigger transport repair. */ }
                    }
                    return sample;
                }
                public void repair(int step) throws Exception {
                    if (!watchdogCurrent(generation)) return;
                    if (step >= 2) iTamasInCallService.refreshAudioPolicy();
                    if (step >= 3 && !coordinator.connected()) recoverWatchdogTransport(generation);
                    if (watchdogCurrent(generation)) coordinator.reassertLocalOutputMuted();
                }
                public void reconnect() { recoverWatchdogTransport(generation); }
            }, value -> BridgeLog.watchdog("generation=" + generation + " " + value));
            // Give initial call answer + PCM startup 2.5s to settle before the first watchdog probe.
            mainHandler.postDelayed(() -> {
                if (watchdogCurrent(generation)) worker.execute(() -> runAudioWatchdog(monitor, generation));
            }, 2_500L);
        });
    }

    private boolean watchdogCurrent(long generation) {
        return audioWatchdogActive && audioWatchdogGeneration.get() == generation;
    }

    private void runAudioWatchdog(RemoteAudioWatchdog monitor, long generation) {
        if (!watchdogCurrent(generation)) return;
        monitor.tick(android.os.SystemClock.elapsedRealtime(),
                () -> watchdogCurrent(generation) && coordinator.desiredMuted());
        if (watchdogCurrent(generation)) mainHandler.postDelayed(() -> {
            if (watchdogCurrent(generation)) worker.execute(() -> runAudioWatchdog(monitor, generation));
        }, 2_000);
    }

    private void recoverWatchdogTransport(long generation) {
        if (!watchdogCurrent(generation)) return;
        // NEVER kill DirectBridgeMain / PhoneAudioBridge during an active call when port 17580 is alive!
        if (isLocalPcmBridgeListening()) {
            BridgeLog.watchdog("generation=" + generation + " audio_watchdog action=reconnect_skipped_pcm_alive");
            return;
        }
        if (rootTransport != null) {
            restartRootChannel();
            return;
        }
        // Rebind, never remove the user service or kill a live PCM bridge.
        mainHandler.post(() -> { if (watchdogCurrent(generation)) ensureStarted(); });
    }

    private void restartRootChannel() {
        if (directSettingsSuspended) return;
        RootBridgeTransport old = rootTransport;
        if (old != null) {
            rootTransport = null;
            coordinator.disconnect();
            old.close();
        }
        startDirectChannel();
    }

    AudioWatchdogSnapshot boundedAudioProbe() throws Exception {
        if (!audioProbeInFlight.compareAndSet(false, true)) throw new java.io.IOException("previous audio probe still busy");
        java.util.concurrent.Future<AudioWatchdogSnapshot> query = audioProbeWorker.submit(() -> {
            try { return coordinator.audioSnapshot(); }
            finally { audioProbeInFlight.set(false); }
        });
        // Binder cannot safely be interrupted. Keep at most one actual probe alive, never queue more.
        try { return query.get(1, java.util.concurrent.TimeUnit.SECONDS); }
        catch (java.util.concurrent.ExecutionException error) {
            if (error.getCause() instanceof Exception cause) throw cause;
            throw error;
        }
    }

    String status() {
        return status;
    }

    boolean isDirectConnecting() { return directStarting.get(); }
    boolean privilegeConnected() { return coordinator.connected(); }
    String activePrivilegeLabel() { return useSu() ? "Root · Shell" : "Direct ADB"; }

    boolean bridgeRunning() {
        return coordinator.bridgeRunning();
    }

    void refreshBridgeStatus() {
        boolean canAutoRecoverDirect = !coordinator.connected()
                && channel == PrivilegeChannelPreference.Channel.ADB
                && !directSettingsSuspended
                && !directStarting.get();
        if ((!coordinator.connected() && !canAutoRecoverDirect)
                || !statusRefreshInFlight.compareAndSet(false, true)) return;
        worker.execute(() -> {
            try {
                if (!coordinator.connected() && channel == PrivilegeChannelPreference.Channel.ADB
                        && !directSettingsSuspended && !directStarting.get()) {
                    RootBridgeTransport reattached = RootBridgeTransport.reconnectExisting(app);
                    if (reattached != null) {
                        connectRoot(reattached);
                    } else {
                        long now = android.os.SystemClock.elapsedRealtime();
                        if (now - lastDirectAutoRecoverAt >= directAutoRecoverBackoffMs) {
                            android.content.SharedPreferences prefs = app.getSharedPreferences("direct_adb", 0);
                            boolean paired = prefs.getBoolean("paired", false) || !prefs.getString("host", "").isEmpty();
                            boolean canReachAdb = isWifiConnected() || prefs.getBoolean("offline_tcpip_5555", true);
                            if (useSu() || (paired && canReachAdb)) {
                                lastDirectAutoRecoverAt = now;
                                // A detached coordinator can still retain a dead transport.
                                if (rootTransport != null && !coordinator.connected()) detachRootChannel();
                                BridgeLog.info("direct_adb_auto_recover_triggered backoff_ms=" + directAutoRecoverBackoffMs);
                                startDirectChannel();
                            }
                        }
                    }
                }
                if (coordinator.connected()) {
                    long generation = coordinator.connectionGeneration();
                    String report = coordinator.refreshStatus();
                    RootBridgeTransport liveRoot=rootTransport;
                    long checkedAt=android.os.SystemClock.elapsedRealtime();
                    if (liveRoot!=null && !directSettingsSuspended && !directStarting.get()
                            && generation==coordinator.connectionGeneration() && !PCMBridgeStatus.isRunning(report)
                            && checkedAt-lastPcmRestartAt>=15_000 && !isLocalPcmBridgeListening()) {
                        lastPcmRestartAt=checkedAt;
                        BridgeLog.info("direct_pcm_restart_existing_transport");
                        liveRoot.startBridge();
                        report=coordinator.refreshStatus();
                    }
                    audioHealthReport.update(report, generation, android.os.SystemClock.elapsedRealtime());
                    status = "Direct ADB Connected · " + report;
                    // Idle PCM stays at bridge_listening / initialized=false by design.
                    // Log every probe only during a call (where it is diagnostic); when
                    // idle, log state changes and a 30s heartbeat instead of every second.
                    boolean inCall = !CallRepository.callIDs().isEmpty();
                    long now = android.os.SystemClock.elapsedRealtime();
                    String stableReport = report.replaceAll(" pcm_(session_age|stats_age|down_idle|up_idle)_ms=-?[0-9]+", "");
                    boolean changed = !stableReport.equals(lastPCMHealthReport);
                    boolean heartbeat = now - lastPCMHealthLogAt >= 30_000;
                    if (inCall || changed || heartbeat) {
                        lastPCMHealthReport = stableReport;
                        lastPCMHealthLogAt = now;
                        BridgeLog.watchdog("pcm_health in_call=" + inCall + " " + report);
                    }
                }
            } catch (Exception error) {
                audioHealthReport.clear();
                status = "Direct ADB Audio Bridge Status Check Failed";
                BridgeLog.error("pcm_status_refresh_failed", error);
                if (channel == PrivilegeChannelPreference.Channel.ADB) {
                    RootBridgeTransport current = rootTransport;
                    boolean localAlive = false;
                    if (current != null) {
                        try { current.status(); localAlive = true; } catch (Exception ignored) { }
                    }
                    if (!localAlive) {
                        RootBridgeTransport reattached = RootBridgeTransport.reconnectExisting(app);
                        if (reattached != null) {
                            detachRootChannel();
                            connectRoot(reattached);
                            localAlive = true;
                        }
                    }
                    if (!localAlive) {
                        detachRootChannel();
                        if (!directSettingsSuspended) {
                            lastDirectAutoRecoverAt = android.os.SystemClock.elapsedRealtime();
                            status = "Direct audio bridge disconnected. Reconnecting automatically…";
                            BridgeLog.info("direct_adb_dead_auto_restarting");
                            startDirectChannel();
                        } else {
                            status = "Direct connection unavailable. Open direct setup and check Wireless debugging.";
                        }
                    }
                }
            } finally {
                statusRefreshInFlight.set(false);
            }
        });
    }

    String freshAudioHealthReport() {
        return audioHealthReport.current(coordinator.connectionGeneration(), android.os.SystemClock.elapsedRealtime());
    }
}
