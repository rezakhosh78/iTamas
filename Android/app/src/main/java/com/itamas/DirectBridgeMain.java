package com.itamas;

import android.os.Looper;
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/** ADB shell entry point. The private token is supplied over encrypted ADB stdin, never argv. */
public final class DirectBridgeMain {
    public static void main(String[] args) {
        final int selfPid = android.os.Process.myPid();
        Thread.setDefaultUncaughtExceptionHandler((t, e) ->
                System.err.println("direct_uncaught pid=" + selfPid + " thread=" + t.getName()
                        + " err=" + BridgeFailure.describe(e)));
        Runtime.getRuntime().addShutdownHook(new Thread(() ->
                System.err.println("direct_shutdown_hook pid=" + selfPid), "itamas-direct-shutdown"));
        ItamasBridgeUserService service = null;
        try {
            if (android.os.Build.VERSION.SDK_INT < 29) {
                Hanofer.requireRoot();
                if (args.length != 3 || !"com.itamas".equals(args[0])) throw new SecurityException();
            } else if (android.os.Process.myUid() != 2000) throw new SecurityException("Shell identity required");
            if (args.length != 3) throw new IllegalArgumentException("package port owner required");
            int ownerPid = Integer.parseInt(args[2]);
            if (ownerPid < 0) throw new SecurityException("Invalid owner");
            File ownerProc = ownerPid > 0 ? new File("/proc/" + ownerPid) : null;
            String ownerStart = ownerPid > 0 ? readProcessStart(ownerPid) : "";
            if (Looper.myLooper() == null) Looper.prepareMainLooper();
            BufferedReader input = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
            String token = input.readLine();
            try { input.close(); } catch (Throwable ignored) { }
            try {
                String tf = System.getenv("ITAMAS_TOKEN_FILE");
                if (tf != null && !tf.isEmpty()) new File(tf).delete();
            } catch (Throwable ignored) { }
            if (token == null || !token.matches("[0-9a-f]{48}")) throw new SecurityException("Invalid token");
            retirePreviousDirectOwner(args[0]);
            writePidFile(args[0]);
            System.setProperty("itamas.direct.audio", "true");
            Thread hardeningThread = new Thread(() -> {
                runShellQuiet("cmd", "appops", "set", args[0], "ACCESS_RESTRICTED_SETTINGS", "allow");
                runShellQuiet("settings", "put", "global", "adb_allowed_connection_time", "0");
                runShellQuiet("settings", "put", "global", "settings_enable_monitor_phantom_procs", "false");
                runShellQuiet("device_config", "set_sync_disabled_for_tests", "persistent");
                runShellQuiet("device_config", "put", "activity_manager", "max_phantom_processes", "2147483647");
                runShellQuiet("dumpsys", "deviceidle", "whitelist", "+" + args[0]);
            }, "itamas-direct-hardening");
            hardeningThread.setDaemon(true);
            if (!"1".equals(System.getenv("ITAMAS_SU_LAUNCH"))) hardeningThread.start();
            service = new ItamasBridgeUserService(appContext(args[0]));
            ItamasBridgeUserService active = service;
            Thread serverThread = new Thread(() -> {
            try (ServerSocket server = new ServerSocket(Integer.parseInt(args[1]), 8, InetAddress.getByAddress(new byte[]{127, 0, 0, 1}))) {
                System.err.println("direct_started pid=" + selfPid + " port=" + args[1]);
                if (ownerProc != null) {
                    Thread lifetime = new Thread(() -> {
                        // ADB closes when Wi-Fi is disabled; the authenticated localhost
                        // bridge must continue serving the same app process offline.
                        while (!server.isClosed()) {
                            if (!ownerProc.exists()) break;
                            if (!ownerStart.isEmpty()) {
                                String current = readProcessStart(ownerPid);
                                if (!current.isEmpty() && !ownerStart.equals(current)) break;
                            }
                            try { Thread.sleep(1000); }
                            catch (InterruptedException interrupted) {
                                Thread.currentThread().interrupt(); break;
                            }
                        }
                        try { server.close(); } catch (Exception ignored) {}
                        active.shutdown();
                        System.exit(0);
                    }, "itamas-direct-owner");
                    lifetime.setDaemon(true);
                    lifetime.start();
                }
                java.util.concurrent.ExecutorService pool = java.util.concurrent.Executors.newCachedThreadPool();
                try {
                    while (!server.isClosed()) {
                        final Socket client;
                        try {
                            client = server.accept();
                        } catch (Exception acceptErr) {
                            if (server.isClosed()) break;
                            continue;
                        }
                        pool.execute(() -> {
                            try (Socket s = client) {
                                s.setSoTimeout(45_000);
                                if (!handle(s, active, token)) {
                                    try { server.close(); } catch (Exception ignored) {}
                                }
                            } catch (Exception ignored) { /* isolated, authenticated request */ }
                        });
                    }
                } finally {
                    pool.shutdownNow();
                }
            }
            catch (Throwable error) { System.err.println("direct_server_failed " + BridgeFailure.describe(error)); }
            finally { active.shutdown(); System.exit(0); }
            }, "itamas-direct-server");
            serverThread.start();
            while (!Thread.currentThread().isInterrupted()) {
                try {
                    Looper.loop();
                } catch (Throwable loopError) {
                    System.err.println("direct_looper_recovered " + BridgeFailure.describe(loopError));
                }
            }
        } catch (Throwable error) {
            System.err.println("Direct service failed: " + BridgeFailure.describe(error));
        } finally {
            if (service != null) service.shutdown();
        }
        System.exit(0);
    }

    private static boolean handle(Socket client, ItamasBridgeUserService service, String token) throws Exception {
        BufferedReader reader = new BufferedReader(new InputStreamReader(
                client.getInputStream(), StandardCharsets.UTF_8));
        java.io.BufferedWriter writer = new java.io.BufferedWriter(new java.io.OutputStreamWriter(
                client.getOutputStream(), StandardCharsets.UTF_8));
        String line = reader.readLine();
        if (line == null) return true;
        org.json.JSONObject request = new org.json.JSONObject(line);
        if (!RootBridgeTransport.sameToken(token, request.optString("token", ""))) {
            writer.write(new org.json.JSONObject().put("error", "unauthorized").toString());
            writer.newLine();
            writer.flush();
            return true;
        }
        if (android.os.Build.VERSION.SDK_INT >= 33 && "standby_output".equals(request.optString("op"))) {
            client.setSoTimeout(0);
            try {
                service.standbyOwner(client, request.optBoolean("local", false));
                for (int c; (c = reader.read()) != -1;) {
                    if (c != 'L' && c != 'S') break;
                    service.standbyUpdate(client, c == 'L');
                }
            } finally { service.standbyClosed(client); }
            return true;
        }
        org.json.JSONObject response = new org.json.JSONObject();
        boolean shutdown = "shutdown".equals(request.optString("op", ""));
        try {
            if ("allow_own_background".equals(request.optString("op"))) {
                // Authenticated, user-initiated, fixed package. No shell text from the request.
                runShellQuiet("cmd", "appops", "set", "--user", "current",
                        "com.itamas", "RUN_ANY_IN_BACKGROUND", "allow");
                runShellQuiet("cmd", "appops", "set", "--user", "current", "--uid",
                        "com.itamas", "RUN_ANY_IN_BACKGROUND", "allow");
                runShellQuiet("cmd", "appops", "set", "--user", "current",
                        "com.itamas", "RUN_IN_BACKGROUND", "allow");
                runShellQuiet("dumpsys", "deviceidle", "whitelist", "+com.itamas");
                response.put("result", BackgroundAccessPolicy.apply(
                        BackgroundAccessPolicy.family(android.os.Build.MANUFACTURER, android.os.Build.BRAND),
                        DirectBridgeMain::readCommand));
            } else if (shutdown) {
                service.shutdown();
                response.put("result", "stopped");
            } else {
                response.put("result", service.dispatchLocal(request));
            }
        } catch (Throwable error) {
            response.put("error", BridgeFailure.describe(error));
        }
        writer.write(response.toString());
        writer.newLine();
        writer.flush();
        return !shutdown;
    }

    private static android.content.Context appContext(String packageName) throws Exception {
        Class<?> activityThread = Class.forName("android.app.ActivityThread");
        Object thread = activityThread.getMethod("currentActivityThread").invoke(null);
        if (thread == null) thread = activityThread.getMethod("systemMain").invoke(null);
        android.content.Context system = (android.content.Context) activityThread.getMethod("getSystemContext").invoke(thread);
        return system.createPackageContext(packageName, 0);
    }

    private static String readCommand(String... args) {
        Process process = null;
        try {
            process = new ProcessBuilder(args).redirectErrorStream(true).start();
            if (!process.waitFor(1500, java.util.concurrent.TimeUnit.MILLISECONDS)
                    || process.exitValue() != 0) return null;
            try (java.io.InputStream input = process.getInputStream()) {
                byte[] data = new byte[4096];
                int offset = 0;
                while (offset < data.length) {
                    int n = input.read(data, offset, data.length - offset);
                    if (n < 0) return new String(data, 0, offset, StandardCharsets.UTF_8);
                    offset += n;
                }
            }
        } catch (Exception ignored) {
            return null;
        } finally {
            if (process != null && process.isAlive()) process.destroyForcibly();
        }
        return null;
    }

    private static void runShellQuiet(String... command) {
        try {
            Process p = new ProcessBuilder(command).redirectErrorStream(true).start();
            if (!p.waitFor(2, java.util.concurrent.TimeUnit.SECONDS)) {
                p.destroyForcibly();
            }
        } catch (Throwable ignored) { }
    }

    /** Shell may be unable to read an app's /proc stat on some Android builds. */
    private static String readProcessStart(int pid) {
        try {
            String procStat = new String(
                    Files.readAllBytes(new File("/proc/" + pid + "/stat").toPath()),
                    StandardCharsets.UTF_8);
            int end = procStat.lastIndexOf(')');
            if (end < 0 || end + 2 >= procStat.length()) return "";
            String[] fields = procStat.substring(end + 2).trim().split("\\s+");
            return fields.length > 19 && fields[19].matches("[0-9]+") ? fields[19] : "";
        } catch (Exception ignored) { return ""; }
    }

    private static File pidFile(String packageName) {
        return new File("/data/local/tmp/itamas-direct-" + packageName.replaceAll("[^a-zA-Z0-9._-]", "_") + ".pid");
    }

    private static void writePidFile(String packageName) {
        try {
            Files.write(pidFile(packageName).toPath(),
                    String.valueOf(android.os.Process.myPid()).getBytes(StandardCharsets.UTF_8));
        } catch (Throwable ignored) { }
    }

    /** Recover ALL orphaned iTamas shell bridge processes (even if app_process rewrote /proc/pid/cmdline). */
    private static void retirePreviousDirectOwner(String packageName) throws Exception {
        int self = android.os.Process.myPid();
        java.util.LinkedHashSet<Integer> stale = new java.util.LinkedHashSet<>();
        try {
            File pf = pidFile(packageName);
            if (pf.exists()) {
                int prevPid = Integer.parseInt(new String(Files.readAllBytes(pf.toPath()), StandardCharsets.UTF_8).trim());
                if (prevPid > 0 && prevPid != self && new File("/proc/" + prevPid).exists()) {
                    stale.add(prevPid);
                }
            }
        } catch (Throwable ignored) { }

        File[] entries = new File("/proc").listFiles();
        if (entries != null) {
            String ownerEnv = "ITAMAS_DIRECT_OWNER=" + packageName;
            for (File entry : entries) {
                int pid;
                try { pid = Integer.parseInt(entry.getName()); }
                catch (NumberFormatException ignored) { continue; }
                if (pid == self) continue;
                try {
                    String status = new String(Files.readAllBytes(new File(entry, "status").toPath()),
                            StandardCharsets.UTF_8);
                    if (!status.matches("(?s).*\\nUid:\\s+2000\\s+.*")) continue;
                    boolean matched = false;
                    try {
                        String command = new String(Files.readAllBytes(new File(entry, "cmdline").toPath()),
                                StandardCharsets.UTF_8);
                        if (command.contains("com.itamas.DirectBridgeMain")
                                || command.contains("com.itamas.bridge.PhoneAudioBridge")) {
                            matched = true;
                        }
                    } catch (Exception ignored) { }
                    if (!matched) {
                        try {
                            String env = new String(Files.readAllBytes(new File(entry, "environ").toPath()),
                                    StandardCharsets.UTF_8);
                            for (String kv : env.split("\0", -1)) {
                                if (ownerEnv.equals(kv)) { matched = true; break; }
                                if (kv.startsWith("CLASSPATH=") && kv.contains("/" + packageName + "-")) {
                                    matched = true; break;
                                }
                            }
                        } catch (Exception ignored) { }
                    }
                    if (matched) stale.add(pid);
                } catch (Exception ignored) { /* /proc hides processes outside shell visibility */ }
            }
        }
        for (int pid : stale) {
            System.err.println("direct_stale_owner_retired pid=" + pid);
            try { android.os.Process.killProcess(pid); } catch (Throwable ignored) { }
        }
        long deadline = System.nanoTime() + 2_500_000_000L;
        while (!stale.isEmpty() && System.nanoTime() < deadline) {
            stale.removeIf(pid -> !new File("/proc/" + pid).exists());
            if (!stale.isEmpty()) Thread.sleep(40);
        }
    }
}
