package com.itamas;

import android.content.Context;
import android.content.SharedPreferences;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.os.Build;

import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.net.Socket;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Base64;
import java.util.Collections;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;

import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import javax.net.ssl.SNIHostName;
import javax.net.ssl.SSLParameters;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.SSLSocketFactory;

/**
 * Zero-dependency RFC 6455 WebSocket + AES-256-GCM end-to-end encrypted Remote Relay client.
 * Supports SNI/ALPN http/1.1 for Nginx TLS, Android Bypass-VPN network binding, binary voice audio,
 * and strictly off-main-thread socket lifecycle (never throws NetworkOnMainThreadException).
 */
public final class RemoteRelayClient {
    public interface CommandHandler {
        JSONObject handleRemoteCommand(String action, String callId, long generation, JSONObject body) throws Exception;
    }

    public interface BinaryAudioListener {
        void onAudioFrame(byte[] pcm16);
    }

    public interface StatusListener {
        void onStatusChanged();
    }

    private static final byte AUDIO_MAGIC = (byte) 0xA1;
    private static final byte AUDIO_DIR_DOWNLINK = 0x01;
    private static final byte AUDIO_DIR_UPLINK = 0x02;

    private static final String PREFS = "remote_relay_prefs";
    private static final String KEY_ENABLED = "enabled";
    private static final String KEY_SERVER_URL = "server_url";
    private static final String KEY_ROOM_ID = "room_id";
    private static final String KEY_SECRET = "secret";
    private static final String KEY_TOKEN = "auth_token";
    private static final String KEY_BYPASS_VPN = "bypass_vpn";
    private static final String SMS_OUTBOX_PREFS = "remote_relay_sms_outbox";
    private static final String SMS_OUTBOX_KEY = "pending_json";
    private static final int SMS_OUTBOX_MAX = 50;
    private static final long SMS_OUTBOX_TTL_MS = 24L * 60L * 60L * 1000L;
    private static final Object SMS_OUTBOX_LOCK = new Object();
    private final AtomicLong connectionSessionSeq = new AtomicLong(0L);
    private static final char[] ROOM_CHARS = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".toCharArray();

    private static volatile RemoteRelayClient instance;

    public static RemoteRelayClient get(Context context) {
        RemoteRelayClient value = instance;
        if (value == null) {
            synchronized (RemoteRelayClient.class) {
                value = instance;
                if (value == null) {
                    instance = value = new RemoteRelayClient(context.getApplicationContext());
                }
            }
        }
        return value;
    }

    private final Context app;
    private final SharedPreferences prefs;
    private final SecureRandom random = new SecureRandom();
    private final ExecutorService sendQueue = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "itamas-relay-send");
        t.setDaemon(true);
        return t;
    });
    private final ExecutorService commandQueue = Executors.newFixedThreadPool(3, r -> {
        Thread t = new Thread(r, "itamas-relay-cmd");
        t.setDaemon(true);
        return t;
    });
    private final ExecutorService closeQueue = Executors.newCachedThreadPool(r -> {
        Thread t = new Thread(r, "itamas-relay-close");
        t.setDaemon(true);
        return t;
    });
    private final java.util.concurrent.ArrayBlockingQueue<byte[]> audioOutQueue =
            new java.util.concurrent.ArrayBlockingQueue<>(4);
    private final java.util.concurrent.atomic.AtomicInteger audioOutSeq = new java.util.concurrent.atomic.AtomicInteger();
    private volatile Thread audioSendThread;
    private volatile BinaryAudioListener audioListener;
    private volatile StatusListener statusListener;
    private final Object socketLock = new Object();
    private final AtomicBoolean running = new AtomicBoolean(false);
    private final AtomicLong loopGeneration = new AtomicLong(0L);
    private volatile Thread loopThread;
    private volatile Socket activeSocket;
    private volatile OutputStream activeOut;
    private volatile boolean connected;
    private volatile boolean partnerOnline;
    private volatile boolean e2eeVerified;
    private volatile String statusText = "Disconnected";
    private volatile String lastError = "";
    private volatile String activeRouteLabel = "";
    private volatile int lastPingMs = -1;
    private volatile long lastPingAtMs = 0L;
    private volatile long pendingPingSentAtNanos = 0L;
    private volatile long lastManualPingReqAtMs = 0L;
    private volatile CommandHandler commandHandler;
    private final Set<Network> trackedNonVpnNetworks = ConcurrentHashMap.newKeySet();
    private final AtomicBoolean directNetworkCallbackRegistered = new AtomicBoolean(false);

    private RemoteRelayClient(Context app) {
        this.app = app;
        this.prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        ensureDefaultRoomAndSecret();
        registerNonVpnNetworkTracker();
    }

    private void registerNonVpnNetworkTracker() {
        if (!directNetworkCallbackRegistered.compareAndSet(false, true)) return;
        try {
            ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
            if (cm == null) { directNetworkCallbackRegistered.set(false); return; }
            NetworkRequest request = new NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                    .build();
            cm.registerNetworkCallback(request, new ConnectivityManager.NetworkCallback() {
                @Override public void onAvailable(Network network) {
                    if (network != null) trackedNonVpnNetworks.add(network);
                }
                @Override public void onLost(Network network) {
                    if (network != null) trackedNonVpnNetworks.remove(network);
                    boolean noActiveInternet = trackedNonVpnNetworks.isEmpty();
                    if (!noActiveInternet) {
                        try {
                            noActiveInternet = (cm.getActiveNetwork() == null);
                        } catch (Throwable ignored) { }
                    }
                    if (noActiveInternet && connected) {
                        BridgeLog.info("remote_relay_network_lost_closing_socket");
                        sendQueue.execute(RemoteRelayClient.this::closeActiveSocketSync);
                    }
                }
            });
        } catch (Throwable ignored) {
            directNetworkCallbackRegistered.set(false);
        }
    }

    private synchronized void ensureDefaultRoomAndSecret() {
        SharedPreferences.Editor ed = null;
        if (prefs.getString(KEY_ROOM_ID, "").trim().isEmpty()) {
            ed = prefs.edit().putString(KEY_ROOM_ID, randomCode(8));
        }
        if (prefs.getString(KEY_SECRET, "").trim().isEmpty()) {
            if (ed == null) ed = prefs.edit();
            ed.putString(KEY_SECRET, randomCode(16));
        }
        if (ed != null) ed.apply();
    }

    private String randomCode(int length) {
        StringBuilder sb = new StringBuilder(length);
        for (int i = 0; i < length; i++) {
            sb.append(ROOM_CHARS[random.nextInt(ROOM_CHARS.length)]);
        }
        return sb.toString();
    }

    public boolean isEnabled() { return prefs.getBoolean(KEY_ENABLED, false); }
    public boolean isBypassVpn() { return prefs.getBoolean(KEY_BYPASS_VPN, true); }
    public String serverUrl() { return prefs.getString(KEY_SERVER_URL, "").trim(); }
    public String roomId() { ensureDefaultRoomAndSecret(); return prefs.getString(KEY_ROOM_ID, "").trim(); }
    public String secret() { ensureDefaultRoomAndSecret(); return prefs.getString(KEY_SECRET, "").trim(); }
    public String authToken() { return prefs.getString(KEY_TOKEN, "").trim(); }
    public boolean isConnected() { return connected; }
    public boolean isPartnerOnline() { return connected && partnerOnline; }
    public boolean isE2eVerified() { return connected && partnerOnline && e2eeVerified; }
    public String statusText() { return statusText; }
    public String lastError() { return lastError; }
    public String activeRouteLabel() { return activeRouteLabel; }
    public int lastPingMs() { return connected ? lastPingMs : -1; }
    public long lastPingAgeMs() {
        return (connected && lastPingAtMs > 0L)
                ? Math.max(0L, android.os.SystemClock.elapsedRealtime() - lastPingAtMs) : -1L;
    }
    public int pingQualityLevel() {
        if (!connected) return 0;
        int ms = lastPingMs;
        if (ms < 0) return 3;
        if (ms <= 90) return 4;
        if (ms <= 190) return 3;
        if (ms <= 340) return 2;
        return 1;
    }
    public void requestLivePingNow() {
        if (!connected) return;
        long now = android.os.SystemClock.elapsedRealtime();
        if (now - lastManualPingReqAtMs < 1_200L) return;
        lastManualPingReqAtMs = now;
        sendQueue.execute(() -> {
            if (!connected) return;
            try {
                pendingPingSentAtNanos = System.nanoTime();
                sendWsFrame(0x1, "{\"relay_ping\":true}".getBytes(StandardCharsets.UTF_8));
            } catch (Exception ignored) { }
        });
    }

    public void setStatusListener(StatusListener listener) {
        this.statusListener = listener;
    }

    private void notifyStatusChanged() {
        StatusListener l = statusListener;
        if (l != null) {
            try { l.onStatusChanged(); } catch (Throwable ignored) { }
        }
        try { BridgeNotification.refreshPinnedWidget(app); } catch (Throwable ignored) { }
    }

    public String buildShareURI() {
        try {
            String u = URLEncoder.encode(serverUrl(), "UTF-8");
            String r = URLEncoder.encode(roomId(), "UTF-8");
            String s = URLEncoder.encode(secret(), "UTF-8");
            String tok = authToken();
            String base = "itamas-relay://connect?url=" + u + "&room=" + r + "&secret=" + s;
            if (!tok.isEmpty()) base += "&token=" + URLEncoder.encode(tok, "UTF-8");
            return base;
        } catch (Exception ignored) {
            return serverUrl();
        }
    }

    public void regenerateCredentials() {
        prefs.edit()
                .putString(KEY_ROOM_ID, randomCode(8))
                .putString(KEY_SECRET, randomCode(16))
                .apply();
        if (isEnabled() && !serverUrl().isEmpty()) {
            restart();
        } else {
            notifyStatusChanged();
        }
    }

    public void saveConfig(boolean enabled, String url, String room, String sec, String token) {
        saveConfig(enabled, url, room, sec, token, isBypassVpn());
    }

    public void saveConfig(boolean enabled, String url, String room, String sec, String token, boolean bypassVpn) {
        String cleanUrl = url == null ? "" : url.trim();
        while (cleanUrl.endsWith("/")) cleanUrl = cleanUrl.substring(0, cleanUrl.length() - 1);
        String cleanRoom = room == null ? "" : room.trim().replaceAll("[^A-Za-z0-9_-]", "");
        if (cleanRoom.length() < 4) cleanRoom = randomCode(8);
        String cleanSec = sec == null ? "" : sec.trim();
        if (cleanSec.length() < 6) cleanSec = randomCode(16);
        String cleanTok = token == null ? "" : token.trim();
        prefs.edit()
                .putBoolean(KEY_ENABLED, enabled)
                .putBoolean(KEY_BYPASS_VPN, bypassVpn)
                .putString(KEY_SERVER_URL, cleanUrl)
                .putString(KEY_ROOM_ID, cleanRoom)
                .putString(KEY_SECRET, cleanSec)
                .putString(KEY_TOKEN, cleanTok)
                .apply();
        if (enabled && !cleanUrl.isEmpty()) {
            ensureDefaultHandler();
            StandaloneAgentService.start(app);
            restart();
        } else {
            stop();
        }
    }

    /** Cleanly disables Remote Server and closes the active WebSocket on a background thread. */
    public void disconnect() {
        prefs.edit().putBoolean(KEY_ENABLED, false).apply();
        lastError = "";
        stop();
    }

    public void setCommandHandler(CommandHandler handler) {
        this.commandHandler = handler;
    }

    public void ensureDefaultHandler() {
        // Keep Remote Relay command handling permanently decoupled from VoBLEGatewayService.
        this.commandHandler = (action, callId, generation, body) ->
                RemoteRelayBridge.executeCommand(app, action, callId, generation, body);
    }

    public void setAudioListener(BinaryAudioListener listener) {
        this.audioListener = listener;
    }

    public void sendAudioPcm(byte[] pcm16) {
        if (!connected || !partnerOnline || !isEnabled() || pcm16 == null || pcm16.length == 0) return;
        while (!audioOutQueue.offer(pcm16)) {
            audioOutQueue.poll();
        }
        ensureAudioSendThread();
    }

    public void clearAudioQueues() {
        audioOutQueue.clear();
        audioOutSeq.set(0);
    }

    private synchronized void ensureAudioSendThread() {
        Thread existing = audioSendThread;
        if (existing != null && existing.isAlive()) return;
        Thread t = new Thread(() -> {
            try { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
            while (running.get()) {
                try {
                    byte[] pcm16 = audioOutQueue.take();
                    if (!connected || !partnerOnline) continue;
                    byte[] mulaw = com.itamas.voble.VoBLEMediaSession.encodeMuLaw(pcm16);
                    int seq = audioOutSeq.getAndIncrement();
                    byte[] packet = encryptBinaryAudio(AUDIO_DIR_DOWNLINK, seq, mulaw);
                    sendWsFrame(0x2, packet);
                } catch (InterruptedException interrupted) {
                    break;
                } catch (Exception ignored) { }
            }
        }, "itamas-relay-audio-tx");
        t.setDaemon(true);
        audioSendThread = t;
        t.start();
    }

    public void startIfEnabled() {
        ensureDefaultHandler();
        if (isEnabled() && !serverUrl().isEmpty()) {
            start();
        }
    }

    public synchronized void start() {
        ensureDefaultHandler();
        if (serverUrl().isEmpty()) {
            statusText = "Server URL not set";
            notifyStatusChanged();
            return;
        }
        if (running.getAndSet(true)) return;
        final long myGen = loopGeneration.incrementAndGet();
        lastError = "";
        statusText = "Connecting…";
        notifyStatusChanged();
        Thread t = new Thread(() -> connectionLoop(myGen), "itamas-relay-loop");
        t.setDaemon(true);
        loopThread = t;
        t.start();
    }

    public synchronized void restart() {
        stop();
        start();
    }

    public synchronized void stop() {
        loopGeneration.incrementAndGet();
        running.set(false);
        connected = false;
        partnerOnline = false;
        e2eeVerified = false;
        statusText = "Disconnected";
        activeRouteLabel = "";
        lastPingMs = -1;
        lastPingAtMs = 0L;
        pendingPingSentAtNanos = 0L;
        audioOutQueue.clear();
        closeActiveSocketAsync();
        Thread at = audioSendThread;
        audioSendThread = null;
        if (at != null) at.interrupt();
        Thread t = loopThread;
        loopThread = null;
        if (t != null) t.interrupt();
        notifyStatusChanged();
    }

    private static String smsDeliveryId(JSONObject event) {
        if (event == null) return "";
        String id = event.optString("delivery_id", "").trim();
        if (!id.isEmpty()) return id;
        return event.optString("sender", "") + "|" + event.optString("timestamp", "")
                + "|" + event.optString("content", "").hashCode();
    }

    private void enqueueRemoteSmsOutbox(JSONObject event) {
        if (event == null) return;
        String deliveryId = smsDeliveryId(event);
        if (deliveryId.isEmpty()) return;
        synchronized (SMS_OUTBOX_LOCK) {
            try {
                SharedPreferences sp = app.getSharedPreferences(SMS_OUTBOX_PREFS, Context.MODE_PRIVATE);
                org.json.JSONArray arr = new org.json.JSONArray(sp.getString(SMS_OUTBOX_KEY, "[]"));
                long now = System.currentTimeMillis();
                org.json.JSONArray next = new org.json.JSONArray();
                for (int i = 0; i < arr.length(); i++) {
                    JSONObject entry = arr.optJSONObject(i);
                    if (entry == null) continue;
                    if (now - entry.optLong("queued_at", 0L) > SMS_OUTBOX_TTL_MS) continue;
                    if (deliveryId.equals(entry.optString("id", ""))) return;
                    next.put(entry);
                }
                next.put(new JSONObject()
                        .put("id", deliveryId)
                        .put("queued_at", now)
                        .put("last_sent_at", 0L)
                        .put("last_sent_session", 0L)
                        .put("attempts", 0)
                        .put("event", new JSONObject(event.toString())));
                while (next.length() > SMS_OUTBOX_MAX) {
                    org.json.JSONArray trimmed = new org.json.JSONArray();
                    for (int i = 1; i < next.length(); i++) trimmed.put(next.get(i));
                    next = trimmed;
                }
                sp.edit().putString(SMS_OUTBOX_KEY, next.toString()).apply();
            } catch (Exception ignored) { }
        }
    }

    private void markRemoteSmsSent(String deliveryId, long sessionSeq, long sentAt) {
        if (deliveryId == null || deliveryId.isEmpty()) return;
        synchronized (SMS_OUTBOX_LOCK) {
            try {
                SharedPreferences sp = app.getSharedPreferences(SMS_OUTBOX_PREFS, Context.MODE_PRIVATE);
                org.json.JSONArray arr = new org.json.JSONArray(sp.getString(SMS_OUTBOX_KEY, "[]"));
                boolean changed = false;
                for (int i = 0; i < arr.length(); i++) {
                    JSONObject entry = arr.optJSONObject(i);
                    if (entry == null) continue;
                    if (deliveryId.equals(entry.optString("id", ""))) {
                        entry.put("last_sent_at", sentAt);
                        entry.put("last_sent_session", sessionSeq);
                        entry.put("attempts", entry.optInt("attempts", 0) + 1);
                        changed = true;
                        break;
                    }
                }
                if (changed) sp.edit().putString(SMS_OUTBOX_KEY, arr.toString()).apply();
            } catch (Exception ignored) { }
        }
    }

    public void acknowledgeSms(String deliveryId) {
        if (deliveryId == null || deliveryId.isEmpty()) return;
        synchronized (SMS_OUTBOX_LOCK) {
            try {
                SharedPreferences sp = app.getSharedPreferences(SMS_OUTBOX_PREFS, Context.MODE_PRIVATE);
                org.json.JSONArray arr = new org.json.JSONArray(sp.getString(SMS_OUTBOX_KEY, "[]"));
                org.json.JSONArray next = new org.json.JSONArray();
                boolean changed = false;
                for (int i = 0; i < arr.length(); i++) {
                    JSONObject entry = arr.optJSONObject(i);
                    if (entry == null) continue;
                    if (deliveryId.equals(entry.optString("id", ""))) {
                        changed = true;
                        continue;
                    }
                    next.put(entry);
                }
                if (changed) {
                    sp.edit().putString(SMS_OUTBOX_KEY, next.toString()).apply();
                    BridgeLog.info("remote_relay_sms_acked delivery_id=" + DebugRedactor.safeIdentifier(deliveryId));
                }
            } catch (Exception ignored) { }
        }
    }

    public void flushPendingRemoteSmsAsync() {
        if (!isEnabled() || !connected || !partnerOnline) return;
        final long currentSession = connectionSessionSeq.get();
        sendQueue.execute(() -> {
            if (!isEnabled() || !connected || !partnerOnline) return;
            List<JSONObject> due = new ArrayList<>();
            synchronized (SMS_OUTBOX_LOCK) {
                try {
                    SharedPreferences sp = app.getSharedPreferences(SMS_OUTBOX_PREFS, Context.MODE_PRIVATE);
                    org.json.JSONArray arr = new org.json.JSONArray(sp.getString(SMS_OUTBOX_KEY, "[]"));
                    long now = System.currentTimeMillis();
                    org.json.JSONArray kept = new org.json.JSONArray();
                    boolean pruned = false;
                    for (int i = 0; i < arr.length(); i++) {
                        JSONObject entry = arr.optJSONObject(i);
                        if (entry == null) continue;
                        long queuedAt = entry.optLong("queued_at", 0L);
                        long lastSentAt = entry.optLong("last_sent_at", 0L);
                        long lastSession = entry.optLong("last_sent_session", 0L);
                        int attempts = entry.optInt("attempts", 0);
                        if (now - queuedAt > SMS_OUTBOX_TTL_MS) { pruned = true; continue; }
                        if (attempts >= 6 && lastSentAt > 0L && (now - lastSentAt) > 10L * 60L * 1000L) {
                            pruned = true; continue;
                        }
                        kept.put(entry);
                        boolean neverSent = (lastSentAt == 0L);
                        boolean newSession = (lastSession != currentSession);
                        boolean retryDue = (attempts < 6) && ((now - lastSentAt) >= 4_500L);
                        if (neverSent || newSession || retryDue) {
                            JSONObject ev = entry.optJSONObject("event");
                            if (ev != null) due.add(new JSONObject(ev.toString()));
                        }
                    }
                    if (pruned) sp.edit().putString(SMS_OUTBOX_KEY, kept.toString()).apply();
                } catch (Exception ignored) { }
            }
            if (due.isEmpty()) return;
            int sentCount = 0;
            for (JSONObject ev : due) {
                if (!connected || !partnerOnline) break;
                try {
                    JSONObject envelope = new JSONObject()
                            .put("type", "event")
                            .put("command", "sms_event")
                            .put("call_id", "")
                            .put("generation", 0)
                            .put("body", ev)
                            .put("ts", System.currentTimeMillis());
                    sendEncryptedJson(envelope, "incoming_sms");
                    markRemoteSmsSent(smsDeliveryId(ev), currentSession, System.currentTimeMillis());
                    sentCount++;
                } catch (Exception err) {
                    BridgeLog.error("remote_relay_sms_flush_failed", err);
                    break;
                }
            }
            if (sentCount > 0) {
                BridgeLog.info("remote_relay_sms_flushed count=" + sentCount);
            }
        });
    }

    public void publishEvent(String command, String callId, long generation, JSONObject body) {
        if (!isEnabled()) return;
        final boolean isSms = "sms_event".equals(command);
        if (isSms && body != null) {
            // Persist in durable Remote SMS outbox BEFORE attempting delivery so momentary
            // WebSocket reconnects or background transitions NEVER drop an incoming SMS!
            enqueueRemoteSmsOutbox(body);
        }
        if (!connected) return;
        final String wakeHint;
        if (isSms) {
            wakeHint = "incoming_sms";
        } else if ("call_state".equals(command) && body != null
                && ("incoming".equals(body.optString("state", "")) || "waiting".equals(body.optString("state", "")))) {
            wakeHint = "incoming_call";
        } else {
            wakeHint = null;
        }
        final long currentSession = connectionSessionSeq.get();
        sendQueue.execute(() -> {
            try {
                JSONObject envelope = new JSONObject()
                        .put("type", "event")
                        .put("command", command)
                        .put("call_id", callId == null ? "" : callId)
                        .put("generation", generation)
                        .put("body", body == null ? new JSONObject() : body)
                        .put("ts", System.currentTimeMillis());
                sendEncryptedJson(envelope, wakeHint);
                if (isSms && body != null && partnerOnline) {
                    markRemoteSmsSent(smsDeliveryId(body), currentSession, System.currentTimeMillis());
                }
            } catch (Exception error) {
                BridgeLog.error("remote_relay_publish_failed cmd=" + command, error);
            }
        });
    }

    private List<Network> findNonVpnNetworks() {
        List<Network> validatedWifi = new ArrayList<>();
        List<Network> validatedCell = new ArrayList<>();
        List<Network> validatedOther = new ArrayList<>();
        List<Network> fallbackWifi = new ArrayList<>();
        List<Network> fallbackCell = new ArrayList<>();
        List<Network> fallbackOther = new ArrayList<>();
        try {
            ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
            if (cm == null) return Collections.emptyList();
            registerNonVpnNetworkTracker();
            Set<Network> pool = new LinkedHashSet<>(trackedNonVpnNetworks);
            try {
                Network[] all = cm.getAllNetworks();
                if (all != null) Collections.addAll(pool, all);
            } catch (Throwable ignored) { }
            for (Network net : pool) {
                if (net == null) continue;
                NetworkCapabilities caps = cm.getNetworkCapabilities(net);
                if (caps == null) continue;
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue;
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue;
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue;
                boolean validated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED);
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                    (validated ? validatedWifi : fallbackWifi).add(net);
                } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                    (validated ? validatedCell : fallbackCell).add(net);
                } else {
                    (validated ? validatedOther : fallbackOther).add(net);
                }
            }
        } catch (Throwable ignored) { }
        List<Network> ordered = new ArrayList<>();
        ordered.addAll(validatedWifi);
        ordered.addAll(validatedCell);
        ordered.addAll(validatedOther);
        ordered.addAll(fallbackWifi);
        ordered.addAll(fallbackCell);
        ordered.addAll(fallbackOther);
        return ordered;
    }

    private String describeTransport(Network net) {
        try {
            ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
            NetworkCapabilities caps = cm == null ? null : cm.getNetworkCapabilities(net);
            if (caps == null) return "Direct";
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return "Wi-Fi";
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) return "Cellular";
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) return "Ethernet";
        } catch (Throwable ignored) { }
        return "Direct";
    }

    private boolean isVpnInterfaceActive() {
        try {
            ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
            if (cm == null) return false;
            Network active = cm.getActiveNetwork();
            if (active != null) {
                NetworkCapabilities caps = cm.getNetworkCapabilities(active);
                if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return true;
            }
            Network[] all = cm.getAllNetworks();
            if (all != null) {
                for (Network n : all) {
                    NetworkCapabilities c = cm.getNetworkCapabilities(n);
                    if (c != null && c.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return true;
                }
            }
        } catch (Throwable ignored) { }
        return false;
    }

    private static List<InetAddress> preferIPv4First(InetAddress[] raw) {
        List<InetAddress> v4 = new ArrayList<>();
        List<InetAddress> v6 = new ArrayList<>();
        if (raw != null) {
            for (InetAddress a : raw) {
                if (a instanceof Inet4Address) v4.add(a);
                else if (a != null) v6.add(a);
            }
        }
        v4.addAll(v6);
        return v4;
    }

    private Socket openTcpSocket(String host, int port) throws IOException {
        boolean vpnActive = isVpnInterfaceActive();
        boolean bypassBlockedByVpn = false;
        if (isBypassVpn()) {
            List<Network> directNetworks = findNonVpnNetworks();
            for (Network directNet : directNetworks) {
                List<InetAddress> addrs = Collections.emptyList();
                try {
                    addrs = preferIPv4First(directNet.getAllByName(host));
                } catch (Exception dnsErr) {
                    BridgeLog.info("remote_relay_bypass_vpn_net_dns_err reason=" + dnsErr.getMessage());
                }
                if (addrs.isEmpty()) {
                    try {
                        addrs = preferIPv4First(InetAddress.getAllByName(host));
                    } catch (Exception ignored) { }
                }
                IOException lastErr = null;
                for (InetAddress addr : addrs) {
                    Socket s = null;
                    try {
                        javax.net.SocketFactory sf = directNet.getSocketFactory();
                        s = sf != null ? sf.createSocket() : new Socket();
                        directNet.bindSocket(s);
                        s.connect(new InetSocketAddress(addr, port), 8_000);
                        String via = describeTransport(directNet);
                        activeRouteLabel = vpnActive
                                ? ("Direct · Bypass VPN (" + via + ")")
                                : ("Direct (" + via + ")");
                        return s;
                    } catch (IOException err) {
                        lastErr = err;
                        String msg = err.getMessage() == null ? "" : err.getMessage();
                        if (msg.contains("EPERM") || msg.contains("Permission denied")) {
                            bypassBlockedByVpn = true;
                        }
                        if (s != null) {
                            try { s.close(); } catch (IOException ignored) { }
                        }
                    }
                }
                if (lastErr != null) {
                    BridgeLog.info("remote_relay_bypass_vpn_net_failed via=" + describeTransport(directNet)
                            + " reason=" + lastErr.getMessage());
                }
            }
        }
        Socket fallback = new Socket();
        List<InetAddress> sysAddrs = Collections.emptyList();
        try {
            sysAddrs = preferIPv4First(InetAddress.getAllByName(host));
        } catch (Exception ignored) { }
        if (!sysAddrs.isEmpty()) {
            IOException lastSysErr = null;
            for (InetAddress addr : sysAddrs) {
                Socket s = new Socket();
                try {
                    s.connect(new InetSocketAddress(addr, port), 10_000);
                    activeRouteLabel = bypassBlockedByVpn
                            ? "System (VPN blocked direct bypass)"
                            : (vpnActive ? "System (via VPN)" : "System network");
                    return s;
                } catch (IOException err) {
                    lastSysErr = err;
                    try { s.close(); } catch (IOException ignored) { }
                }
            }
            if (lastSysErr != null) throw lastSysErr;
        }
        fallback.connect(new InetSocketAddress(host, port), 10_000);
        activeRouteLabel = bypassBlockedByVpn
                ? "System (VPN blocked direct bypass)"
                : (vpnActive ? "System (via VPN)" : "System network");
        return fallback;
    }

    private void connectionLoop(long myGen) {
        long backoffMs = 2_000L;
        while (running.get() && loopGeneration.get() == myGen) {
            try {
                statusText = "Connecting…";
                notifyStatusChanged();
                runSingleConnection();
                backoffMs = 2_000L;
            } catch (InterruptedException interrupted) {
                break;
            } catch (Exception error) {
                if (loopGeneration.get() != myGen) break;
                lastError = error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage();
                statusText = "Reconnecting…";
                BridgeLog.info("remote_relay_disconnected err=" + lastError);
                notifyStatusChanged();
            } finally {
                if (loopGeneration.get() == myGen) {
                    connected = false;
                    partnerOnline = false;
                    e2eeVerified = false;
                    lastPingMs = -1;
                    lastPingAtMs = 0L;
                    pendingPingSentAtNanos = 0L;
                    closeActiveSocketSync();
                    notifyStatusChanged();
                }
            }
            if (!running.get() || loopGeneration.get() != myGen) break;
            try {
                Thread.sleep(backoffMs);
            } catch (InterruptedException interrupted) {
                break;
            }
            backoffMs = Math.min(15_000L, backoffMs * 2L);
        }
        if (loopGeneration.get() == myGen) {
            statusText = "Disconnected";
            notifyStatusChanged();
        }
    }

    private void runSingleConnection() throws Exception {
        String rawUrl = serverUrl();
        while (rawUrl.endsWith("/")) rawUrl = rawUrl.substring(0, rawUrl.length() - 1);
        String lowerUrl = rawUrl.toLowerCase(java.util.Locale.US);
        if (lowerUrl.startsWith("https://")) rawUrl = "wss://" + rawUrl.substring(8);
        else if (lowerUrl.startsWith("http://")) rawUrl = "ws://" + rawUrl.substring(7);
        else if (lowerUrl.startsWith("wss://")) rawUrl = "wss://" + rawUrl.substring(6);
        else if (lowerUrl.startsWith("ws://")) rawUrl = "ws://" + rawUrl.substring(5);
        else rawUrl = "wss://" + rawUrl;

        URI uri = URI.create(rawUrl);
        boolean tls = "wss".equalsIgnoreCase(uri.getScheme());
        String host = uri.getHost();
        if (host == null || host.isEmpty()) throw new IOException("Invalid server host");
        int port = uri.getPort() > 0 ? uri.getPort() : (tls ? 443 : 80);
        String path = (uri.getPath() == null || uri.getPath().isEmpty() || "/".equals(uri.getPath()))
                ? "/ws" : uri.getPath();
        String query = "room=" + URLEncoder.encode(roomId(), "UTF-8") + "&role=android";
        String tok = authToken();
        if (!tok.isEmpty()) query += "&token=" + URLEncoder.encode(tok, "UTF-8");
        String fullPath = path + "?" + query;

        Socket socket = openTcpSocket(host, port);
        if (tls) {
            SSLSocketFactory factory = (SSLSocketFactory) SSLSocketFactory.getDefault();
            SSLSocket ssl = (SSLSocket) factory.createSocket(socket, host, port, true);
            ssl.setUseClientMode(true);
            SSLParameters sslParams = ssl.getSSLParameters();
            if (!host.matches("^[0-9.:]+$")) {
                try {
                    sslParams.setServerNames(Collections.singletonList(new SNIHostName(host)));
                } catch (IllegalArgumentException ignored) { }
            }
            sslParams.setEndpointIdentificationAlgorithm("HTTPS");
            if (Build.VERSION.SDK_INT >= 29) {
                sslParams.setApplicationProtocols(new String[]{"http/1.1"});
            }
            ssl.setSSLParameters(sslParams);
            ssl.setSoTimeout(15_000);
            ssl.startHandshake();
            socket = ssl;
        }
        socket.setTcpNoDelay(true);
        socket.setSoTimeout(70_000);

        byte[] nonce = new byte[16];
        random.nextBytes(nonce);
        String wsKey = Base64.getEncoder().encodeToString(nonce);
        String hostHeader = (port == 80 && !tls) || (port == 443 && tls) ? host : (host + ":" + port);

        OutputStream out = socket.getOutputStream();
        InputStream in = new BufferedInputStream(socket.getInputStream());
        String originHeader = (tls ? "https://" : "http://") + hostHeader;
        String handshake = "GET " + fullPath + " HTTP/1.1\r\n"
                + "Host: " + hostHeader + "\r\n"
                + "Origin: " + originHeader + "\r\n"
                + "Upgrade: websocket\r\n"
                + "Connection: Upgrade\r\n"
                + "Sec-WebSocket-Key: " + wsKey + "\r\n"
                + "Sec-WebSocket-Version: 13\r\n"
                + "User-Agent: iTamas-Android/1.1.4\r\n\r\n";
        out.write(handshake.getBytes(StandardCharsets.US_ASCII));
        out.flush();

        String statusLine = readHeaderLine(in);
        if (statusLine == null || !statusLine.contains(" 101 ")) {
            try { socket.close(); } catch (IOException ignored) { }
            throw new IOException("Handshake rejected: " + statusLine);
        }
        while (true) {
            String headerLine = readHeaderLine(in);
            if (headerLine == null || headerLine.isEmpty()) break;
        }

        synchronized (socketLock) {
            activeSocket = socket;
            activeOut = out;
        }
        connectionSessionSeq.incrementAndGet();
        connected = true;
        lastError = "";
        statusText = "Connected (waiting for iPhone)";
        BridgeLog.info("remote_relay_connected host=" + host + " room=" + roomId() + " route=" + activeRouteLabel);
        notifyStatusChanged();

        final Socket boundSocket = socket;
        Thread pinger = new Thread(() -> {
            boolean firstPing = true;
            while (running.get() && connected && activeSocket == boundSocket) {
                try {
                    Thread.sleep(firstPing ? 250L : 10_000L);
                    firstPing = false;
                    if (running.get() && connected && activeSocket == boundSocket) {
                        long unansweredAt = pendingPingSentAtNanos;
                        if (unansweredAt > 0L && (System.nanoTime() - unansweredAt) >= 8_500_000_000L) {
                            BridgeLog.info("remote_relay_ping_timeout_closing_socket");
                            closeActiveSocketSync();
                            return;
                        }
                        // App-level relay_ping works cleanly with both VPS (server.js) AND
                        // Cloudflare Worker WebSocket Hibernation auto-response while keeping
                        // the connection alive past Cloudflare's 100s idle timeout.
                        pendingPingSentAtNanos = System.nanoTime();
                        sendWsFrame(0x1, "{\"relay_ping\":true}".getBytes(StandardCharsets.UTF_8));
                    }
                } catch (InterruptedException ignored) {
                    return;
                } catch (Exception ignored) {
                    closeActiveSocketSync();
                    return;
                }
            }
        }, "itamas-relay-ping");
        pinger.setDaemon(true);
        pinger.start();

        ByteArrayOutputStream fragBuf = new ByteArrayOutputStream();
        int fragOpcode = 0;
        while (running.get() && !socket.isClosed()) {
            int b0 = in.read();
            if (b0 < 0) break;
            int b1 = in.read();
            if (b1 < 0) break;
            boolean fin = (b0 & 0x80) != 0;
            int opcode = b0 & 0x0f;
            boolean masked = (b1 & 0x80) != 0;
            long len = b1 & 0x7f;
            if (len == 126) {
                len = ((readByte(in) & 0xff) << 8) | (readByte(in) & 0xff);
            } else if (len == 127) {
                len = 0;
                for (int i = 0; i < 8; i++) len = (len << 8) | (readByte(in) & 0xff);
            }
            if (len > 2 * 1024 * 1024) throw new IOException("Frame too large");
            byte[] mask = null;
            if (masked) {
                mask = new byte[4];
                readFully(in, mask);
            }
            byte[] payload = new byte[(int) len];
            readFully(in, payload);
            if (mask != null) {
                for (int i = 0; i < payload.length; i++) payload[i] ^= mask[i & 3];
            }
            if (opcode == 0x8) break;
            if (opcode == 0x9) {
                sendWsFrame(0xA, payload);
                continue;
            }
            if (opcode == 0xA) {
                long sentAt = pendingPingSentAtNanos;
                if (sentAt > 0L) {
                    long rtt = Math.max(1L, (System.nanoTime() - sentAt) / 1_000_000L);
                    if (rtt < 15_000L) {
                        lastPingMs = (int) rtt;
                        lastPingAtMs = android.os.SystemClock.elapsedRealtime();
                        notifyStatusChanged();
                    }
                    pendingPingSentAtNanos = 0L;
                }
                continue;
            }
            if (opcode == 0x0) {
                fragBuf.write(payload);
                if (fin) {
                    byte[] full = fragBuf.toByteArray();
                    fragBuf.reset();
                    if (fragOpcode == 0x1) onTextFrame(new String(full, StandardCharsets.UTF_8));
                    else if (fragOpcode == 0x2) onBinaryFrame(full);
                }
            } else if (opcode == 0x1) {
                if (fin) {
                    onTextFrame(new String(payload, StandardCharsets.UTF_8));
                } else {
                    fragOpcode = 0x1;
                    fragBuf.reset();
                    fragBuf.write(payload);
                }
            } else if (opcode == 0x2) {
                if (fin) {
                    onBinaryFrame(payload);
                } else {
                    fragOpcode = 0x2;
                    fragBuf.reset();
                    fragBuf.write(payload);
                }
            }
        }
    }

    private void onTextFrame(String text) {
        try {
            JSONObject wrapper = new JSONObject(text);
            if (wrapper.has("relay_event")) {
                String ev = wrapper.optString("relay_event", "");
                if ("peer_status".equals(ev)) {
                    boolean iosUp = wrapper.optBoolean("ios_online", false);
                    partnerOnline = iosUp;
                    if (!iosUp) {
                        e2eeVerified = false;
                    }
                    statusText = iosUp ? "Connected · iPhone online" : "Connected · waiting for iPhone";
                    notifyStatusChanged();
                    if (iosUp) {
                        connectionSessionSeq.incrementAndGet();
                        ensureDefaultHandler();
                        flushPendingRemoteSmsAsync();
                        CommandHandler h = commandHandler;
                        if (h != null) {
                            commandQueue.execute(() -> {
                                try {
                                    // Replay any currently ringing/active call first so cold-launched iPhone shows the call immediately!
                                    RemoteRelayBridge.replayLiveCallsToRemote(app);
                                    JSONObject info = h.handleRemoteCommand("device_info", "", 0, new JSONObject());
                                    if (info != null && info.optBoolean("ok", false)) {
                                        publishEvent("metrics_update", "", 0, new JSONObject(info.optString("detail", "{}")));
                                    }
                                } catch (Exception ignored) { }
                            });
                        }
                    }
                } else if ("peer_offline".equals(ev)) {
                    partnerOnline = false;
                    e2eeVerified = false;
                    statusText = "Connected · waiting for iPhone";
                    notifyStatusChanged();
                }
                return;
            }
            if (wrapper.has("relay_pong")) {
                long sentAt = pendingPingSentAtNanos;
                if (sentAt > 0L) {
                    long rtt = Math.max(1L, (System.nanoTime() - sentAt) / 1_000_000L);
                    if (rtt < 15_000L) {
                        lastPingMs = (int) rtt;
                        lastPingAtMs = android.os.SystemClock.elapsedRealtime();
                        notifyStatusChanged();
                    }
                    pendingPingSentAtNanos = 0L;
                }
                return;
            }
            if (!"e2ee".equals(wrapper.optString("v", ""))) return;
            final JSONObject envelope;
            try {
                envelope = decryptJson(wrapper.optString("iv", ""), wrapper.optString("ct", ""));
            } catch (Exception decryptErr) {
                e2eeVerified = false;
                lastError = "Shared secret mismatch (E2EE decrypt failed)";
                statusText = "Key mismatch · Re-scan QR";
                BridgeLog.error("remote_relay_e2ee_decrypt_failed", decryptErr);
                notifyStatusChanged();
                return;
            }
            boolean partnerRecovered = !partnerOnline;
            boolean e2eeRecovered = !e2eeVerified;
            if (partnerRecovered || e2eeRecovered) {
                partnerOnline = true;
                e2eeVerified = true;
                if (lastError != null && (lastError.contains("mismatch") || lastError.contains("E2EE"))) {
                    lastError = "";
                }
                if (connected) {
                    statusText = "Connected · iPhone online";
                }
                notifyStatusChanged();
                if (partnerRecovered) {
                    BridgeLog.info("remote_relay_partner_online_self_healed");
                    flushPendingRemoteSmsAsync();
                    ensureDefaultHandler();
                    CommandHandler healHandler = commandHandler;
                    if (healHandler != null) {
                        commandQueue.execute(() -> {
                            try {
                                JSONObject info = healHandler.handleRemoteCommand("device_info", "", 0, new JSONObject());
                                if (info != null && info.optBoolean("ok", false)) {
                                    publishEvent("metrics_update", "", 0, new JSONObject(info.optString("detail", "{}")));
                                }
                            } catch (Exception ignored) { }
                        });
                    }
                }
            }
            if (!"request".equals(envelope.optString("type", ""))) return;
            String reqId = envelope.optString("request_id", "");
            String action = envelope.optString("command", "");
            String callId = envelope.optString("call_id", "");
            long gen = envelope.optLong("generation", 0L);
            JSONObject body = envelope.optJSONObject("body");
            if (body == null) body = new JSONObject();
            ensureDefaultHandler();
            CommandHandler handler = commandHandler;
            if (handler == null) return;
            final JSONObject reqBody = body;
            commandQueue.execute(() -> {
                JSONObject reply;
                try {
                    reply = handler.handleRemoteCommand(action, callId, gen, reqBody);
                    if (reply == null) reply = new JSONObject().put("ok", false).put("code", "empty").put("detail", "");
                } catch (Exception err) {
                    reply = new JSONObject();
                    try {
                        reply.put("ok", false).put("code", "error")
                                .put("detail", err.getMessage() == null ? err.getClass().getSimpleName() : err.getMessage());
                    } catch (Exception ignored) { }
                }
                try {
                    JSONObject resp = new JSONObject()
                            .put("type", "response")
                            .put("request_id", reqId)
                            .put("ok", reply.optBoolean("ok", false))
                            .put("code", reply.optString("code", ""))
                            .put("detail", reply.optString("detail", ""));
                    sendQueue.execute(() -> {
                        try { sendEncryptedJson(resp); } catch (Exception ignored) { }
                    });
                } catch (Exception ignored) { }
            });
        } catch (Exception error) {
            BridgeLog.error("remote_relay_frame_error", error);
        }
    }

    private SecretKeySpec deriveAesKey() throws Exception {
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        byte[] keyBytes = sha.digest((secret() + ":itamas-relay-v1").getBytes(StandardCharsets.UTF_8));
        return new SecretKeySpec(keyBytes, "AES");
    }

    private void sendEncryptedJson(JSONObject plain) throws Exception {
        sendEncryptedJson(plain, null);
    }

    private void sendEncryptedJson(JSONObject plain, String wakeHint) throws Exception {
        byte[] iv = new byte[12];
        random.nextBytes(iv);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, deriveAesKey(), new GCMParameterSpec(128, iv));
        byte[] ct = cipher.doFinal(plain.toString().getBytes(StandardCharsets.UTF_8));
        JSONObject wrapped = new JSONObject()
                .put("v", "e2ee")
                .put("iv", Base64.getEncoder().encodeToString(iv))
                .put("ct", Base64.getEncoder().encodeToString(ct));
        if (wakeHint != null && !wakeHint.isEmpty()) {
            wrapped.put("wake_hint", wakeHint);
        }
        sendWsFrame(0x1, wrapped.toString().getBytes(StandardCharsets.UTF_8));
    }

    private void onBinaryFrame(byte[] packet) {
        if (packet == null || packet.length < 34 || packet[0] != AUDIO_MAGIC) return;
        BinaryAudioListener listener = audioListener;
        if (listener == null) return;
        try {
            byte[] iv = java.util.Arrays.copyOfRange(packet, 6, 18);
            byte[] ct = java.util.Arrays.copyOfRange(packet, 18, packet.length);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, deriveAesKey(), new GCMParameterSpec(128, iv));
            byte[] mulaw = cipher.doFinal(ct);
            if (!e2eeVerified) {
                e2eeVerified = true;
                if (lastError != null && (lastError.contains("mismatch") || lastError.contains("E2EE"))) {
                    lastError = "";
                }
                notifyStatusChanged();
            }
            byte[] pcm16 = com.itamas.voble.VoBLEMediaSession.decodeMuLaw(mulaw);
            listener.onAudioFrame(pcm16);
        } catch (Exception ignored) { }
    }

    private byte[] encryptBinaryAudio(byte direction, int seq, byte[] mulaw) throws Exception {
        byte[] iv = new byte[12];
        random.nextBytes(iv);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, deriveAesKey(), new GCMParameterSpec(128, iv));
        byte[] ct = cipher.doFinal(mulaw);
        byte[] packet = new byte[18 + ct.length];
        packet[0] = AUDIO_MAGIC;
        packet[1] = direction;
        packet[2] = (byte) ((seq >>> 24) & 0xff);
        packet[3] = (byte) ((seq >>> 16) & 0xff);
        packet[4] = (byte) ((seq >>> 8) & 0xff);
        packet[5] = (byte) (seq & 0xff);
        System.arraycopy(iv, 0, packet, 6, 12);
        System.arraycopy(ct, 0, packet, 18, ct.length);
        return packet;
    }

    private JSONObject decryptJson(String ivB64, String ctB64) throws Exception {
        byte[] iv = Base64.getDecoder().decode(ivB64);
        byte[] ct = Base64.getDecoder().decode(ctB64);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, deriveAesKey(), new GCMParameterSpec(128, iv));
        byte[] plain = cipher.doFinal(ct);
        return new JSONObject(new String(plain, StandardCharsets.UTF_8));
    }

    private void sendWsFrame(int opcode, byte[] payload) throws IOException {
        byte[] mask = new byte[4];
        random.nextBytes(mask);
        int len = payload.length;
        ByteArrayOutputStream outBuf = new ByteArrayOutputStream(len + 14);
        outBuf.write(0x80 | (opcode & 0x0f));
        if (len < 126) {
            outBuf.write(0x80 | len);
        } else if (len < 65536) {
            outBuf.write(0x80 | 126);
            outBuf.write((len >> 8) & 0xff);
            outBuf.write(len & 0xff);
        } else {
            outBuf.write(0x80 | 127);
            outBuf.write(0); outBuf.write(0); outBuf.write(0); outBuf.write(0);
            outBuf.write((len >> 24) & 0xff);
            outBuf.write((len >> 16) & 0xff);
            outBuf.write((len >> 8) & 0xff);
            outBuf.write(len & 0xff);
        }
        outBuf.write(mask);
        byte[] masked = new byte[len];
        for (int i = 0; i < len; i++) masked[i] = (byte) (payload[i] ^ mask[i & 3]);
        outBuf.write(masked);
        byte[] frame = outBuf.toByteArray();
        synchronized (socketLock) {
            if (activeOut == null) throw new IOException("Relay socket closed");
            activeOut.write(frame);
            activeOut.flush();
        }
    }

    /** Detaches socket immediately and closes it on a background thread (safe to call from main UI thread). */
    private void closeActiveSocketAsync() {
        final Socket toClose;
        synchronized (socketLock) {
            toClose = activeSocket;
            activeSocket = null;
            activeOut = null;
        }
        if (toClose != null) {
            closeQueue.execute(() -> {
                try { toClose.close(); } catch (Throwable ignored) { }
            });
        }
    }

    private void closeActiveSocketSync() {
        final Socket toClose;
        synchronized (socketLock) {
            toClose = activeSocket;
            activeSocket = null;
            activeOut = null;
        }
        if (toClose != null) {
            try { toClose.close(); } catch (Throwable ignored) { }
        }
    }

    private static String readHeaderLine(InputStream in) throws IOException {
        ByteArrayOutputStream buf = new ByteArrayOutputStream();
        while (true) {
            int b = in.read();
            if (b < 0) return buf.size() == 0 ? null : buf.toString("ISO-8859-1");
            if (b == '\n') {
                byte[] arr = buf.toByteArray();
                int end = (arr.length > 0 && arr[arr.length - 1] == '\r') ? arr.length - 1 : arr.length;
                return new String(arr, 0, end, StandardCharsets.ISO_8859_1);
            }
            buf.write(b);
            if (buf.size() > 8192) throw new IOException("Header line too long");
        }
    }

    private static int readByte(InputStream in) throws IOException {
        int b = in.read();
        if (b < 0) throw new EOFException("Unexpected EOF");
        return b;
    }

    private static void readFully(InputStream in, byte[] dst) throws IOException {
        int off = 0;
        while (off < dst.length) {
            int r = in.read(dst, off, dst.length - off);
            if (r < 0) throw new EOFException("Unexpected EOF");
            off += r;
        }
    }
}
