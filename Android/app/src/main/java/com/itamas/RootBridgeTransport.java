package com.itamas;

import android.content.Context;
import android.os.SystemClock;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.BufferedWriter;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.UUID;

/**
 * Root transport for the same privileged protocol used by the iTamas user
 * service. A localhost port plus an app-private one-time token isolate the
 * root helper from other apps. No shell text contains SMS bodies.
 */
final class RootBridgeTransport implements PrivilegedBridgeCoordinator.Transport {
    static final class RemoteCommandException extends Exception {
        RemoteCommandException(String message) { super(message); }
    }
    private static final int STARTUP_TIMEOUT_MS = 20_000;

    private final Process process;
    private final int port;
    private final String token;
    private final File ownerFile;
    private volatile boolean closed;
    private Socket standbySocket;
    private Boolean standbyLocal;

    // The shell process survives the app. EOF releases its volume snapshot even
    // when Android kills the app without an Activity/Service destruction callback.
    synchronized void updateStandby(boolean local, boolean heartbeat) throws Exception {
        if (closed || android.os.Build.VERSION.SDK_INT < 33) return;
        if (!heartbeat && standbySocket != null && Boolean.valueOf(local).equals(standbyLocal)) return;
        try {
            if (standbySocket == null) {
                standbySocket = new Socket();
                standbySocket.connect(new InetSocketAddress(InetAddress.getByAddress(
                        new byte[]{127, 0, 0, 1}), port), 500);
                standbySocket.setTcpNoDelay(true);
                String request = new JSONObject().put("op", "standby_output")
                        .put("token", token).put("local", local).toString() + "\n";
                standbySocket.getOutputStream().write(request.getBytes(StandardCharsets.UTF_8));
            } else {
                standbySocket.getOutputStream().write(local ? 'L' : 'S');
            }
            standbyLocal = local;
        } catch (Exception failure) {
            closeStandby();
            throw failure;
        }
    }

    private void closeStandby() {
        if (standbySocket != null) try { standbySocket.close(); } catch (IOException ignored) { }
        standbySocket = null;
        standbyLocal = null;
    }
    private java.io.Closeable adbStream;

    private RootBridgeTransport(Process process, int port, String token, File ownerFile) {
        this.process = process;
        this.port = port;
        this.token = token;
        this.ownerFile = ownerFile;
    }

    static RootBridgeTransport reconnectExisting(Context context) {
        android.content.SharedPreferences prefs = context.getSharedPreferences("direct_adb", 0);
        int port = prefs.getInt("bridge_port", -1);
        String token = prefs.getString("bridge_token", "");
        if (port <= 0 || token == null || !token.matches("[0-9a-f]{48}")) return null;
        String currentApk = context.getApplicationInfo().sourceDir;
        long currentMtime = currentApk != null ? new File(currentApk).lastModified() : -1L;
        String savedApk = prefs.getString("bridge_apk_path", "");
        long savedMtime = prefs.getLong("bridge_apk_mtime", -1L);
        boolean apkMatches = currentApk != null && currentApk.equals(savedApk) && currentMtime == savedMtime;
        String expectedRev = "service_revision=" + ItamasBridgeUserService.SERVICE_REVISION;
        for (int attempt = 0; attempt < 2; attempt++) {
            RootBridgeTransport transport = new RootBridgeTransport(null, port, token, null);
            try {
                String statusLine = transport.status();
                if (prefs.getBoolean("bridge_su", false) != prefs.getBoolean("prefer_su", false)
                        || !apkMatches || statusLine == null || !statusLine.contains(expectedRev)) {
                    BridgeLog.info("direct_adb_stale_daemon_restarting port=" + port
                            + " apk_match=" + apkMatches + " expected=" + expectedRev);
                    try { transport.close(); } catch (Exception ignored) { }
                    prefs.edit().remove("bridge_port").remove("bridge_token")
                            .remove("bridge_apk_path").remove("bridge_apk_mtime").apply();
                    return null;
                }
                BridgeLog.info("direct_adb_reattached_localhost port=" + port + " " + expectedRev);
                return transport;
            } catch (Exception ignored) {
                try { Thread.sleep(150); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
            }
        }
        return null;
    }

    // The verified 5300 needs the root modem path. Other supported devices keep UID 2000.
    static RootBridgeTransport startSu(Context context) throws Exception {
        int port = 20000 + new SecureRandom().nextInt(30000);
        String token = randomToken();
        String apk = context.getApplicationInfo().sourceDir;
        String owner = shellEscape(context.getPackageName());
        String command = "export ITAMAS_SU_LAUNCH=1 ITAMAS_DIRECT_OWNER='" + owner
                + "' CLASSPATH='" + shellEscape(apk) + "'; exec /system/bin/app_process /system/bin "
                + "com.itamas.DirectBridgeMain '" + owner + "' " + port + " 0";
        // Keep shell UID/GID. Some Android kernels require AID_INET even for loopback.
        // Probe before authorization so a denial never triggers a second launch.
        String launcher = "case \"$(su -h 2>&1)\" in *--supp-group*) exec su -g 2000 -G 3003 2000 -c \"$1\" ;; *) exec su 2000 -c \"$1\" ;; esac";
        if (Hanofer.supported()) {
            launcher = "if [ -x /sbin/su ]; then exec /sbin/su -c \"$1\"; else exec su -c \"$1\"; fi";
            command = command.replace("exec /system/bin/app_process ", "exec /system/bin/app_process64 ");
        }
        else if (android.os.Build.VERSION.SDK_INT < 29)
            throw new IOException("Unsupported legacy firmware for root audio");
        Process process = new ProcessBuilder("/system/bin/sh", "-c", launcher, "itamas", command)
                .redirectErrorStream(true).redirectOutput(new File("/dev/null")).start();
        RootBridgeTransport transport = new RootBridgeTransport(process, port, token, null);
        try {
            try (java.io.OutputStream stdin = process.getOutputStream()) {
                stdin.write((token + "\n").getBytes(StandardCharsets.UTF_8));
            }
            long deadline = SystemClock.elapsedRealtime() + 30000;
            while (process.isAlive() && SystemClock.elapsedRealtime() < deadline) {
                try {
                    String result = transport.status();
                    if (result.contains("service_revision=" + ItamasBridgeUserService.SERVICE_REVISION)) {
                        context.getSharedPreferences("direct_adb", 0).edit()
                                .putInt("bridge_port", port).putString("bridge_token", token)
                                .putString("bridge_apk_path", apk).putLong("bridge_apk_mtime", new File(apk).lastModified())
                                .putBoolean("bridge_su", true).apply();
                        return transport;
                    }
                } catch (IOException unavailable) { /* Start-up is asynchronous. */ }
                Thread.sleep(150);
            }
            throw new IOException("Superuser authorization or shell launch failed");
        } catch (Exception failure) {
            transport.close();
            throw failure;
        }
    }

    static RootBridgeTransport startAdb(Context context, DirectAdbConnection adb) throws Exception {
        try {
            String prevLog = context.getSharedPreferences("direct_adb", 0).getString("bridge_log", "");
            if (prevLog != null && !prevLog.isEmpty()) {
                String prevDiag = readAdbFile(adb, prevLog);
                if (!prevDiag.isEmpty()) {
                    BridgeLog.info("direct_adb_prev_helper_log " + prevDiag.substring(0, Math.min(prevDiag.length(), 600)));
                }
            }
        } catch (Exception ignored) { }
        int port = 20000 + new SecureRandom().nextInt(30000);
        String token = randomToken();
        File lease = File.createTempFile("direct-bridge-", ".lease", context.getNoBackupFilesDir());
        String remoteLog = "/data/local/tmp/itamas-direct-" + port + ".log";
        String tokenFile = "/data/local/tmp/itamas-tok-" + port;
        // Read the secret from encrypted ADB stdin into a 0600 file, then launch the
        // helper fully detached (ignoring HUP/PIPE, new session via setsid, and exiting
        // the parent ADB shell immediately) so adbd teardown or Wi-Fi sleep never kills it.
        String command = "shell:umask 077; IFS= read -r _tok || exit 1; printf '%s\n' \"$_tok\" >'" + tokenFile + "'; "
                + "trap '' HUP PIPE; ITAMAS_DIRECT_OWNER='" + shellEscape(context.getPackageName())
                + "' ITAMAS_TOKEN_FILE='" + tokenFile
                + "' CLASSPATH='" + shellEscape(context.getApplicationInfo().sourceDir)
                + "' /system/bin/toybox setsid /system/bin/app_process /system/bin com.itamas.DirectBridgeMain '"
                + shellEscape(context.getPackageName()) + "' " + port + " 0"
                + " <'" + tokenFile + "' >'" + remoteLog + "' 2>&1 & exit 0";
        io.github.muntashirakon.adb.AdbStream stream = adb.openStream(command);
        RootBridgeTransport transport = new RootBridgeTransport(null, port, token, lease);
        transport.adbStream = stream;
        try {
            java.io.OutputStream input = stream.openOutputStream();
            input.write((token + "\n").getBytes(StandardCharsets.UTF_8));
            input.flush();
            // The launch shell may exit as soon as it starts the detached helper.
            Thread output = new Thread(() -> {
                try (java.io.InputStream in = stream.openInputStream()) {
                    BufferedReader reader = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8));
                    String line;
                    while ((line = reader.readLine()) != null) {
                        if (line.startsWith("direct_server_failed ") || line.startsWith("Direct service failed: ")
                                || line.startsWith("direct_stale_owner_retired "))
                            BridgeLog.info("direct_adb_helper " + line.substring(0, Math.min(line.length(), 600)));
                    }
                } catch (IOException ignored) {}
            }, "itamas-direct-output");
            output.setDaemon(true);
            output.start();
            long deadline = SystemClock.elapsedRealtime() + STARTUP_TIMEOUT_MS;
            while (SystemClock.elapsedRealtime() < deadline) {
                try {
                    transport.status();
                    String apkPath = context.getApplicationInfo().sourceDir;
                    long apkMtime = apkPath != null ? new File(apkPath).lastModified() : -1L;
                    context.getSharedPreferences("direct_adb", 0).edit()
                            .putInt("bridge_port", port)
                            .putString("bridge_token", token)
                            .putBoolean("bridge_su", false)
                            .putString("bridge_log", remoteLog)
                            .putString("bridge_apk_path", apkPath == null ? "" : apkPath)
                            .putLong("bridge_apk_mtime", apkMtime)
                            .apply();
                    try { stream.close(); } catch (IOException ignored) { }
                    transport.adbStream = null;
                    return transport;
                }
                catch (Exception unavailable) { Thread.sleep(150); }
            }
            String diagnostic = readAdbFile(adb, remoteLog);
            throw new IOException("Direct audio service did not start"
                    + (diagnostic.isEmpty() ? "" : ": " + diagnostic));
        } catch (Exception error) {
            String diagnostic = readAdbFile(adb, remoteLog);
            if (diagnostic.isEmpty()) diagnostic = error.getMessage() == null
                    ? error.getClass().getSimpleName() : error.getMessage();
            transport.close();
            throw new IOException("Direct bridge launch failed: " + diagnostic, error);
        }
    }

    private static String readAdbFile(DirectAdbConnection adb, String path) {
        try (io.github.muntashirakon.adb.AdbStream stream = adb.openStream(
                "shell:cat '" + shellEscape(path) + "' 2>/dev/null; rm -f '" + shellEscape(path) + "'" );
             java.io.InputStream input = stream.openInputStream()) {
            java.io.ByteArrayOutputStream output = new java.io.ByteArrayOutputStream();
            byte[] buffer = new byte[512];
            int count;
            while (output.size() < 2048 && (count = input.read(buffer, 0,
                    Math.min(buffer.length, 2048 - output.size()))) != -1) output.write(buffer, 0, count);
            return output.toString(StandardCharsets.UTF_8.name()).trim().replaceAll("[\\r\\n]+", " | ");
        } catch (Exception ignored) { return ""; }
    }

    @Override public String startBridge() throws Exception {
        // A removed iTamas daemon may still be releasing the ownership socket.
        // Fail fast on ConnectException (the localhost daemon itself is dead) so
        // callers immediately launch a fresh DirectBridgeMain without a 2.5s stall!
        for (int attempt = 0; ; attempt++) {
            try { return request("start_bridge", new JSONObject()); }
            catch (java.net.ConnectException deadDaemon) {
                throw deadDaemon;
            }
            catch (IOException error) {
                if (attempt >= 5 || closed || (ownerFile != null && !ownerFile.exists())) throw error;
                Thread.sleep(200);
            }
        }
    }

    String allowOwnBackgroundUsage() throws Exception {
        return request("allow_own_background", new JSONObject());
    }

    @Override public String status() throws Exception {
        return request("status", new JSONObject());
    }

    @Override public String setLocalOutputMuted(boolean muted) throws Exception {
        return request("muted", new JSONObject().put("muted", muted));
    }

    @Override public String setLocalOutputMuted(boolean muted, String transport, String policy) throws Exception {
        return request("output_policy", new JSONObject().put("muted", muted)
                .put("transport", transport).put("policy", policy));
    }

    @Override public String audioSnapshot() throws Exception {
        return request("audio_snapshot", new JSONObject());
    }

    String setMobileData(boolean enabled) throws Exception {
        return request("mobile_data_set", new JSONObject().put("enabled", enabled));
    }

    String setAirplaneMode(boolean enabled) throws Exception {
        return request("airplane_set", new JSONObject().put("enabled", enabled));
    }

    String setHotspot(boolean enabled) throws Exception {
        return request("hotspot_set", new JSONObject().put("enabled", enabled));
    }

    String getHotspotConfig() throws Exception {
        return request("hotspot_config_get", new JSONObject());
    }

    String setHotspotConfig(String configJson) throws Exception {
        return request("hotspot_config_set", new JSONObject().put("config", configJson));
    }

    String setWifiEnabled(boolean enabled) throws Exception {
        return request("wifi_set", new JSONObject().put("enabled", enabled));
    }

    String wifiStatus() throws Exception {
        return request("wifi_status", new JSONObject());
    }

    String wifiScan() throws Exception {
        return request("wifi_scan", new JSONObject());
    }

    String wifiConnect(String configJson) throws Exception {
        return request("wifi_connect", new JSONObject().put("config", configJson));
    }

    String wifiForget(int networkId) throws Exception {
        return request("wifi_forget", new JSONObject().put("network_id", networkId));
    }

    String sendUssd(int subscription, String code) throws Exception {
        return request("ussd", new JSONObject().put("subscription", subscription).put("code", code));
    }

    String ussdReply(String input) throws Exception {
        return request("ussd_reply", new JSONObject().put("input", input));
    }

    String ussdCancel() throws Exception {
        return request("ussd_cancel", new JSONObject());
    }

    String waitUssdDialog(boolean forceDismiss) throws Exception {
        return request("ussd_wait_dialog", new JSONObject().put("force_dismiss", forceDismiss));
    }

    String radioSnapshot() throws Exception {
        return request("radio_snapshot", new JSONObject());
    }

    String preferredNetworks() throws Exception {
        return request("preferred_networks", new JSONObject());
    }

    String hotspotStatus() throws Exception {
        return request("hotspot_status", new JSONObject());
    }

    String setNetworkMode(int subscription, String mode) throws Exception {
        return request("network_set", new JSONObject().put("subscription", subscription).put("mode", mode));
    }

    String apn(int subscription, String value) throws Exception {
        return request("apn", new JSONObject().put("subscription", subscription).put("value", value));
    }

    String setDataSIM(int subscription) throws Exception {
        return request("data_sim", new JSONObject().put("subscription", subscription));
    }

    String ensureDialerRole() throws Exception {
        return request("ensure_dialer_role", new JSONObject());
    }

    String setLocalMicMuted(boolean muted) throws Exception {
        return request("mic_muted", new JSONObject().put("muted", muted));
    }

    String sleepScreen() throws Exception {
        return request("sleep_screen", new JSONObject());
    }

    String sendSms(String destination, String body, int subscriptionId) throws Exception {
        return request("send_sms", new JSONObject()
                .put("destination", destination)
                .put("body", body)
                .put("subscription_id", subscriptionId));
    }

    String recentSms(long sinceMs, int limit) throws Exception {
        return request("recent_sms", new JSONObject()
                .put("since_ms", sinceMs)
                .put("limit", limit));
    }

    private String request(String op, JSONObject args) throws Exception {
        if (closed) throw new IOException("root transport closed");
        JSONObject request = new JSONObject(args.toString()).put("op", op).put("token", token);
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress(InetAddress.getByAddress(new byte[]{127, 0, 0, 1}), port), 1_500);
            int soTimeout = "allow_own_background".equals(op) ? 18_000
                    : "hotspot_set".equals(op) ? 22_000
                    : "apn".equals(op) ? 22_000
                    : ("ussd".equals(op) || "ussd_reply".equals(op) || "ussd_wait_dialog".equals(op)) ? 38_000
                    : "wifi_connect".equals(op) ? 36_000
                    : "wifi_scan".equals(op) ? 20_000
                    : ("status".equals(op) || "radio_snapshot".equals(op) || "preferred_networks".equals(op) || "recent_sms".equals(op)) ? 4_000
                    : 10_000;
            socket.setSoTimeout(soTimeout);
            BufferedWriter writer = new BufferedWriter(new OutputStreamWriter(
                    socket.getOutputStream(), StandardCharsets.UTF_8));
            writer.write(request.toString());
            writer.newLine();
            writer.flush();
            BufferedReader reader = new BufferedReader(new InputStreamReader(
                    socket.getInputStream(), StandardCharsets.UTF_8));
            String line = reader.readLine();
            if (line == null) throw new IOException("root bridge closed the connection");
            JSONObject response = new JSONObject(line);
            if (response.has("error")) throw new RemoteCommandException(response.optString("error"));
            String result = response.optString("result", "");
            return result;
        }
    }

    /** Disconnect local handle without killing the persistent DirectBridgeMain daemon. */
    boolean sameDaemon(RootBridgeTransport other) {
        return other != null && port==other.port && token.equals(other.token);
    }

    synchronized void detach() {
        if (closed) return;
        closeStandby();
        closed = true;
        if (ownerFile != null) ownerFile.delete();
        if (adbStream != null) try { adbStream.close(); } catch (IOException ignored) {}
    }

    synchronized void close() {
        if (closed) return;
        closeStandby();
        try {
            // Killing su alone can leave app_process and its PCM supervisor alive.
            // The authenticated shutdown waits for the owned PCM child to stop.
            request("shutdown", new JSONObject());
        } catch (Exception ignored) {
            // The helper also watches the removed lease file and app process identity.
        } finally {
            if (ownerFile != null) ownerFile.delete();
            closed = true;
            if (process != null) process.destroy();
            if (adbStream != null) try { adbStream.close(); } catch (IOException ignored) {}
        }
    }

    private static String randomToken() {
        byte[] bytes = new byte[24];
        new SecureRandom().nextBytes(bytes);
        StringBuilder value = new StringBuilder(bytes.length * 2);
        for (byte item : bytes) value.append(String.format("%02x", item));
        return value.toString();
    }

    private static String shellEscape(String value) {
        return value.replace("'", "'\\''");
    }

    static boolean sameToken(String expected, String actual) {
        if (expected == null || actual == null) return false;
        return MessageDigest.isEqual(expected.getBytes(StandardCharsets.UTF_8),
                actual.getBytes(StandardCharsets.UTF_8));
    }
}
