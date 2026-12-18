package com.itamas;

import android.content.Context;
import android.content.SharedPreferences;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Build;

import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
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
    private final ExecutorService callQueue = Executors.newSingleThreadExecutor(r -> new Thread(r, "itamas-relay-call"));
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
    private volatile Thread loopThread;
    private volatile Socket activeSocket;
    private volatile OutputStream activeOut;
    private volatile boolean connected;
    private volatile boolean partnerOnline;
    private volatile String statusText = "Disconnected";
    private volatile String lastError = "";
    private volatile String activeRouteLabel = "";
    private volatile CommandHandler commandHandler;

    private RemoteRelayClient(Context app) {
        this.app = app;
        this.prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        ensureDefaultRoomAndSecret();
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
    public String statusText() { return statusText; }
    public String lastError() { return lastError; }
    public String activeRouteLabel() { return activeRouteLabel; }

    public void setStatusListener(StatusListener listener) {
        this.statusListener = listener;
    }

    private void notifyStatusChanged() {
        StatusListener l = statusListener;
        if (l != null) {
            try { l.onStatusChanged(); } catch (Throwable ignored) { }
        }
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
        if (this.commandHandler == null) {
            this.commandHandler = (action, callId, generation, body) ->
                    RemoteRelayBridge.executeCommand(app, action, callId, generation, body);
        }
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
        lastError = "";
        statusText = "Connecting…";
        notifyStatusChanged();
        Thread t = new Thread(this::connectionLoop, "itamas-relay-loop");
        t.setDaemon(true);
        loopThread = t;
        t.start();
    }

    public synchronized void restart() {
        stop();
        start();
    }

    public synchronized void stop() {
        running.set(false);
        connected = false;
        partnerOnline = false;
        statusText = "Disconnected";
        activeRouteLabel = "";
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

    public void publishEvent(String command, String callId, long generation, JSONObject body) {
        if (!connected || !isEnabled()) return;
        final String wakeHint;
        if ("sms_event".equals(command)) {
            wakeHint = "incoming_sms";
        } else if ("call_state".equals(command) && body != null
                && ("incoming".equals(body.optString("state", "")) || "waiting".equals(body.optString("state", "")))) {
            wakeHint = "incoming_call";
        } else {
            wakeHint = null;
        }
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
            } catch (Exception error) {
                BridgeLog.error("remote_relay_publish_failed cmd=" + command, error);
            }
        });
    }

    private Network findNonVpnNetwork() {
        try {
            ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
            if (cm == null) return null;
            Network wifiCandidate = null;
            Network cellCandidate = null;
            Network otherCandidate = null;
            for (Network net : cm.getAllNetworks()) {
                NetworkCapabilities caps = cm.getNetworkCapabilities(net);
                if (caps == null) continue;
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue;
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue;
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue;
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                    wifiCandidate = net;
                } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                    cellCandidate = net;
                } else if (otherCandidate == null) {
                    otherCandidate = net;
                }
            }
            if (wifiCandidate != null) return wifiCandidate;
            if (cellCandidate != null) return cellCandidate;
            return otherCandidate;
        } catch (Throwable ignored) {
            return null;
        }
    }

    private boolean isVpnInterfaceActive() {
        try {
            ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
            if (cm == null) return false;
            Network active = cm.getActiveNetwork();
            if (active == null) return false;
            NetworkCapabilities caps = cm.getNetworkCapabilities(active);
            return caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN);
        } catch (Throwable ignored) {
            return false;
        }
    }

    private Socket openTcpSocket(String host, int port) throws IOException {
        if (isBypassVpn()) {
            Network directNet = findNonVpnNetwork();
            if (directNet != null) {
                try {
                    InetAddress[] addrs = directNet.getAllByName(host);
                    if (addrs != null && addrs.length > 0) {
                        IOException lastErr = null;
                        for (InetAddress addr : addrs) {
                            Socket s = new Socket();
                            try {
                                directNet.bindSocket(s);
                                s.connect(new InetSocketAddress(addr, port), 10_000);
                                activeRouteLabel = "Direct (Bypass VPN)";
                                return s;
                            } catch (IOException err) {
                                lastErr = err;
                                try { s.close(); } catch (IOException ignored) { }
                            }
                        }
                        if (lastErr != null) {
                            BridgeLog.info("remote_relay_bypass_vpn_fallback reason=" + lastErr.getMessage());
                            // Android strict VPN mode / SELinux EPERM: if VPN is active and bindSocket fails with EPERM,
                            // avoid hanging/failing immediately if a direct default route still exists, or let system socket run.
                            if (lastErr.getMessage() != null && lastErr.getMessage().contains("EPERM")) {
                                activeRouteLabel = "System (VPN active)";
                            }
                        }
                    }
                } catch (Exception err) {
                    BridgeLog.info("remote_relay_bypass_vpn_dns_fallback reason=" + err.getMessage());
                }
            }
        }
        Socket fallback = new Socket();
        fallback.connect(new InetSocketAddress(host, port), 10_000);
        activeRouteLabel = "System network";
        return fallback;
    }

    private void connectionLoop() {
        long backoffMs = 2_000L;
        while (running.get()) {
            try {
                statusText = "Connecting…";
                notifyStatusChanged();
                runSingleConnection();
                backoffMs = 2_000L;
            } catch (InterruptedException interrupted) {
                break;
            } catch (Exception error) {
                lastError = error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage();
                statusText = "Reconnecting…";
                BridgeLog.info("remote_relay_disconnected err=" + lastError);
                notifyStatusChanged();
            } finally {
                connected = false;
                partnerOnline = false;
                closeActiveSocketSync();
                notifyStatusChanged();
            }
            if (!running.get()) break;
            try {
                Thread.sleep(backoffMs);
            } catch (InterruptedException interrupted) {
                break;
            }
            backoffMs = Math.min(15_000L, backoffMs * 2L);
        }
        statusText = "Disconnected";
        notifyStatusChanged();
    }

    private void runSingleConnection() throws Exception {
        String rawUrl = serverUrl();
        if (rawUrl.startsWith("https://")) rawUrl = "wss://" + rawUrl.substring(8);
        else if (rawUrl.startsWith("http://")) rawUrl = "ws://" + rawUrl.substring(7);
        else if (!rawUrl.startsWith("ws://") && !rawUrl.startsWith("wss://")) rawUrl = "wss://" + rawUrl;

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
        String handshake = "GET " + fullPath + " HTTP/1.1\r\n"
                + "Host: " + hostHeader + "\r\n"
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
        connected = true;
        lastError = "";
        statusText = "Connected (waiting for iPhone)";
        BridgeLog.info("remote_relay_connected host=" + host + " room=" + roomId() + " route=" + activeRouteLabel);
        notifyStatusChanged();

        final Socket boundSocket = socket;
        Thread pinger = new Thread(() -> {
            while (running.get() && connected && activeSocket == boundSocket) {
                try {
                    Thread.sleep(20_000L);
                    if (running.get() && connected && activeSocket == boundSocket) {
                        sendWsFrame(0x9, "hb".getBytes(StandardCharsets.UTF_8));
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
            if (opcode == 0xA) continue;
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
                    statusText = iosUp ? "Connected · iPhone online" : "Connected · waiting for iPhone";
                    notifyStatusChanged();
                    if (iosUp) {
                        ensureDefaultHandler();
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
                    statusText = "Connected · waiting for iPhone";
                    notifyStatusChanged();
                }
                return;
            }
            if (wrapper.has("relay_pong")) return;
            if (!"e2ee".equals(wrapper.optString("v", ""))) return;
            JSONObject envelope = decryptJson(wrapper.optString("iv", ""), wrapper.optString("ct", ""));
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
            boolean ordered = switch (action) {
                case "answer", "reject", "end", "hangup", "dial", "dtmf" -> true;
                default -> false;
            };
            long queuedAt = android.os.SystemClock.elapsedRealtime();
            (ordered ? callQueue : commandQueue).execute(() -> {
                JSONObject reply;
                try {
                    if (ordered && android.os.SystemClock.elapsedRealtime() - queuedAt > 1800) {
                        reply = new JSONObject().put("ok", false).put("code", "expired").put("detail", "Call command expired");
                    } else if ("call_snapshot".equals(action) && !callId.isEmpty()) {
                        String state = switch (CallRepository.state(callId)) {
                            case android.telecom.Call.STATE_ACTIVE -> "active";
                            case android.telecom.Call.STATE_RINGING -> "incoming";
                            case android.telecom.Call.STATE_DIALING -> "dialing";
                            case -1, android.telecom.Call.STATE_DISCONNECTED -> "ended";
                            default -> "transition";
                        };
                        reply = new JSONObject().put("ok", true).put("code", "ok").put("detail", state);
                    } else reply = handler.handleRemoteCommand(action, callId, gen, reqBody);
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
