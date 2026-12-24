package com.itamas;

import android.content.Context;
import android.content.SharedPreferences;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

import java.io.BufferedReader;
import java.io.FileReader;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.Socket;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Enumeration;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executor;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Bounded mDNS discovery (Android 10-17) plus zero-mDNS automatic local port detection
 * (saved port, SystemProperties, /proc/net/tcp*, and fast parallel loopback port scanner)
 * so Wireless Debugging connects reliably even when VPN or OEM ROMs block mDNS.
 */
final class LocalAdbDiscovery {
    record Endpoint(String host, int port) {}

    private static List<byte[]> snapshotLocalAddresses() {
        List<byte[]> local = new ArrayList<>();
        try {
            Enumeration<NetworkInterface> ifaces = NetworkInterface.getNetworkInterfaces();
            while (ifaces != null && ifaces.hasMoreElements()) {
                NetworkInterface iface = ifaces.nextElement();
                Enumeration<InetAddress> addrs = iface.getInetAddresses();
                while (addrs != null && addrs.hasMoreElements()) {
                    local.add(addrs.nextElement().getAddress());
                }
            }
        } catch (Exception ignored) { }
        return local;
    }

    static String findBestLocalWifiIpv4() {
        String fallback = null;
        try {
            Enumeration<NetworkInterface> ifaces = NetworkInterface.getNetworkInterfaces();
            while (ifaces != null && ifaces.hasMoreElements()) {
                NetworkInterface iface = ifaces.nextElement();
                if (!iface.isUp() || iface.isLoopback()) continue;
                String name = iface.getName() == null ? "" : iface.getName().toLowerCase(java.util.Locale.ROOT);
                if (name.startsWith("tun") || name.startsWith("ppp") || name.startsWith("wg")) continue;
                Enumeration<InetAddress> addrs = iface.getInetAddresses();
                while (addrs != null && addrs.hasMoreElements()) {
                    InetAddress addr = addrs.nextElement();
                    if (!(addr instanceof Inet4Address) || addr.isLoopbackAddress()) continue;
                    String host = normalizeHostAddress(addr);
                    if (host == null || host.isEmpty()) continue;
                    if (name.startsWith("wlan") || name.startsWith("eth")) return host;
                    if (fallback == null) fallback = host;
                }
            }
        } catch (Exception ignored) { }
        return fallback;
    }

    private static boolean isLocalAddress(InetAddress candidate, List<byte[]> localAddresses) {
        if (candidate == null) return false;
        if (candidate.isLoopbackAddress()) return true;
        byte[] target = candidate.getAddress();
        for (byte[] local : localAddresses) {
            if (Arrays.equals(target, local)) return true;
        }
        try {
            return NetworkInterface.getByInetAddress(candidate) != null;
        } catch (Exception ignored) {
            return false;
        }
    }

    static boolean isLoopbackPortOpen(int port, int timeoutMs) {
        if (port < 1024 || port > 65535) return false;
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress("127.0.0.1", port), timeoutMs);
            return true;
        } catch (Exception ignored) {
            return false;
        }
    }

    private static InetAddress selectBestLocalAddress(NsdServiceInfo info, List<byte[]> localAddresses) {
        InetAddress fallbackIPv6 = null;
        if (Build.VERSION.SDK_INT >= 34) {
            List<InetAddress> addrs = info.getHostAddresses();
            if (addrs != null) {
                for (InetAddress candidate : addrs) {
                    if (!isLocalAddress(candidate, localAddresses)) continue;
                    if (candidate instanceof Inet4Address) return candidate;
                    if (fallbackIPv6 == null) fallbackIPv6 = candidate;
                }
            }
        }
        @SuppressWarnings("deprecation")
        InetAddress legacyHost = info.getHost();
        if (legacyHost != null && isLocalAddress(legacyHost, localAddresses)) {
            if (legacyHost instanceof Inet4Address) return legacyHost;
            if (fallbackIPv6 == null) fallbackIPv6 = legacyHost;
        }
        return fallbackIPv6;
    }

    private static String normalizeHostAddress(InetAddress address) {
        String raw = address.getHostAddress();
        if (raw == null) return null;
        int scopeIdx = raw.indexOf('%');
        return scopeIdx > 0 ? raw.substring(0, scopeIdx) : raw;
    }

    /**
     * Zero-mDNS automatic local port detection for Wireless Debugging connect port.
     * Combines: saved/manual port -> SystemProperties -> /proc/net/tcp* -> fast parallel 127.0.0.1 scan.
     */
    static List<Endpoint> discoverLocalConnectCandidates(Context context, Set<String> excludeEndpoints) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            throw new IllegalStateException("Local port discovery requires worker");
        }
        Set<Integer> excludedPorts = new HashSet<>();
        excludedPorts.add(5555);
        excludedPorts.add(17580);
        SharedPreferences prefs = context.getSharedPreferences("direct_adb", Context.MODE_PRIVATE);
        int bridgePort = prefs.getInt("bridge_port", -1);
        if (bridgePort > 0) excludedPorts.add(bridgePort);
        if (excludeEndpoints != null) {
            for (String ep : excludeEndpoints) {
                int p = PairingCode.normalizePort(ep);
                if (p > 0) excludedPorts.add(p);
            }
        }

        LinkedHashSet<Integer> orderedPorts = new LinkedHashSet<>();

        // Layer 1: Saved manual or last-known Wireless Debugging port
        int manualPort = prefs.getInt("manual_connect_port", -1);
        if (manualPort >= 1024 && manualPort <= 65535 && !excludedPorts.contains(manualPort)
                && isLoopbackPortOpen(manualPort, 80)) {
            orderedPorts.add(manualPort);
        }
        int lastPort = prefs.getInt("last_connect_port", -1);
        if (lastPort >= 1024 && lastPort <= 65535 && !excludedPorts.contains(lastPort)
                && isLoopbackPortOpen(lastPort, 80)) {
            orderedPorts.add(lastPort);
        }

        // Layer 2: Android SystemProperties (harmless if restricted by SELinux)
        for (String prop : new String[]{"service.adb.tls.port", "persist.adb.tls.port"}) {
            int p = readSystemPropertyPort(prop);
            if (p >= 1024 && p <= 65535 && !excludedPorts.contains(p) && isLoopbackPortOpen(p, 80)) {
                orderedPorts.add(p);
            }
        }

        // Layer 3: /proc/net/tcp and /proc/net/tcp6 LISTEN sockets (instant when readable)
        for (String procFile : new String[]{"/proc/net/tcp6", "/proc/net/tcp"}) {
            for (int p : readProcListeningPorts(procFile)) {
                if (p >= 30000 && p <= 65535 && !excludedPorts.contains(p)) {
                    orderedPorts.add(p);
                }
            }
        }

        // Layer 4: Fast parallel loopback scan of Linux/Android kernel ephemeral port range (32768..61000).
        // On 127.0.0.1 closed ports immediately return ECONNREFUSED (~0.05ms), so 28k ports complete in <1s.
        if (orderedPorts.isEmpty()) {
            int[] range = readEphemeralPortRange();
            List<Integer> scanned = scanLoopbackRange(range[0], range[1], excludedPorts, 2500L);
            orderedPorts.addAll(scanned);
        }

        List<Endpoint> endpoints = new ArrayList<>(orderedPorts.size());
        for (int p : orderedPorts) {
            endpoints.add(new Endpoint("127.0.0.1", p));
        }
        if (!endpoints.isEmpty()) {
            BridgeLog.info("direct_adb_local_port_candidates count=" + endpoints.size()
                    + " first=" + endpoints.get(0).port());
        }
        return endpoints;
    }

    private static int readSystemPropertyPort(String key) {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            String val = (String) sp.getMethod("get", String.class, String.class).invoke(null, key, "");
            return PairingCode.normalizePort(val);
        } catch (Throwable ignored) {
            return -1;
        }
    }

    private static List<Integer> readProcListeningPorts(String path) {
        List<Integer> ports = new ArrayList<>();
        try (BufferedReader br = new BufferedReader(new FileReader(path))) {
            String line = br.readLine(); // skip header
            while ((line = br.readLine()) != null) {
                String trimmed = line.trim();
                if (trimmed.isEmpty()) continue;
                String[] parts = trimmed.split("\\s+");
                if (parts.length < 4) continue;
                if (!"0A".equalsIgnoreCase(parts[3])) continue; // 0A = TCP_LISTEN
                int colon = parts[1].lastIndexOf(':');
                if (colon <= 0 || colon + 1 >= parts[1].length()) continue;
                int port = Integer.parseInt(parts[1].substring(colon + 1), 16);
                if (port >= 1024 && port <= 65535) ports.add(port);
            }
        } catch (Throwable ignored) { }
        return ports;
    }

    private static int[] readEphemeralPortRange() {
        try (BufferedReader br = new BufferedReader(new FileReader("/proc/sys/net/ipv4/ip_local_port_range"))) {
            String line = br.readLine();
            if (line != null) {
                String[] parts = line.trim().split("\\s+");
                if (parts.length >= 2) {
                    int lo = Integer.parseInt(parts[0]);
                    int hi = Integer.parseInt(parts[1]);
                    if (lo >= 1024 && hi <= 65535 && hi > lo) return new int[]{lo, hi};
                }
            }
        } catch (Throwable ignored) { }
        return new int[]{32768, 60999};
    }

    private static List<Integer> scanLoopbackRange(int startPort, int endPort, Set<Integer> excluded, long maxMillis) {
        final List<Integer> found = Collections.synchronizedList(new ArrayList<>());
        final int threads = 24;
        final AtomicInteger cursor = new AtomicInteger(startPort);
        final long deadline = android.os.SystemClock.elapsedRealtime() + maxMillis;
        ExecutorService pool = Executors.newFixedThreadPool(threads, r -> {
            Thread t = new Thread(r, "itamas-adb-scan");
            t.setDaemon(true);
            return t;
        });
        CountDownLatch done = new CountDownLatch(threads);
        for (int i = 0; i < threads; i++) {
            pool.execute(() -> {
                try {
                    while (!Thread.currentThread().isInterrupted()
                            && android.os.SystemClock.elapsedRealtime() < deadline) {
                        int port = cursor.getAndIncrement();
                        if (port > endPort) break;
                        if (excluded.contains(port)) continue;
                        try (Socket s = new Socket()) {
                            s.connect(new InetSocketAddress("127.0.0.1", port), 45);
                            found.add(port);
                        } catch (Exception ignored) { }
                    }
                } finally {
                    done.countDown();
                }
            });
        }
        try {
            done.await(maxMillis + 300L, TimeUnit.MILLISECONDS);
        } catch (InterruptedException ie) {
            Thread.currentThread().interrupt();
        } finally {
            pool.shutdownNow();
        }
        List<Integer> snapshot = new ArrayList<>(found);
        Collections.sort(snapshot);
        return snapshot;
    }

    static Endpoint find(Context context, boolean pairing, long timeoutMillis) throws Exception {
        return find(context, pairing, timeoutMillis, Collections.emptySet());
    }

    static Endpoint find(Context context, boolean pairing, long timeoutMillis, Set<String> excludeEndpoints) throws Exception {
        if (Looper.myLooper() == Looper.getMainLooper()) throw new IllegalStateException("Discovery requires worker");
        NsdManager nsd = context.getSystemService(NsdManager.class);
        if (nsd == null) throw new java.io.IOException("NSD unavailable");
        List<byte[]> localAddresses = snapshotLocalAddresses();
        Handler main = new Handler(Looper.getMainLooper());
        Executor mainExecutor = main::post;
        CountDownLatch found = new CountDownLatch(1);
        AtomicReference<Endpoint> result = new AtomicReference<>();
        AtomicReference<String> failure = new AtomicReference<>();

        class Scan implements NsdManager.DiscoveryListener {
            boolean closed, started, resolving;
            final ArrayDeque<NsdServiceInfo> queue = new ArrayDeque<>();
            final HashSet<String> names = new HashSet<>();
            final List<Object> activeInfoCallbacks = new ArrayList<>();

            void acceptResolved(NsdServiceInfo info) {
                if (closed || info == null) return;
                int port = info.getPort();
                if (port <= 0 || port > 65535) return;
                InetAddress selected = selectBestLocalAddress(info, localAddresses);
                String host = selected != null ? normalizeHostAddress(selected) : null;
                if (host == null || host.isEmpty()) {
                    // When VPN is active, interface IP matching can miss; verify if port is listening locally.
                    if (isLoopbackPortOpen(port, 60)) {
                        host = "127.0.0.1";
                    } else {
                        return;
                    }
                }
                String key = host + ":" + port;
                String loopKey = "127.0.0.1:" + port;
                if (excludeEndpoints != null && (excludeEndpoints.contains(key) || excludeEndpoints.contains(loopKey))) {
                    return;
                }
                if (result.compareAndSet(null, new Endpoint(host, port))) {
                    found.countDown();
                }
            }

            void registerInfoCallbackApi34(NsdServiceInfo item) {
                if (Build.VERSION.SDK_INT < 34 || closed) return;
                try {
                    NsdManager.ServiceInfoCallback cb = new NsdManager.ServiceInfoCallback() {
                        @Override public void onServiceInfoCallbackRegistrationFailed(int errorCode) {
                            names.remove(item.getServiceName());
                        }
                        @Override public void onServiceUpdated(NsdServiceInfo info) {
                            acceptResolved(info);
                        }
                        @Override public void onServiceLost() {
                            names.remove(item.getServiceName());
                        }
                        @Override public void onServiceInfoCallbackUnregistered() { }
                    };
                    activeInfoCallbacks.add(cb);
                    nsd.registerServiceInfoCallback(item, mainExecutor, cb);
                } catch (RuntimeException ignored) {
                    names.remove(item.getServiceName());
                }
            }

            void next() {
                if (closed || queue.isEmpty()) return;
                if (Build.VERSION.SDK_INT >= 34) {
                    // Modern API 34+ path avoids deprecated resolveService stalls on Android 14-16.
                    while (!queue.isEmpty() && !closed) {
                        NsdServiceInfo item = queue.remove();
                        registerInfoCallbackApi34(item);
                    }
                    return;
                }
                if (resolving) return;
                NsdServiceInfo item = queue.remove();
                resolving = true;
                try {
                    @SuppressWarnings("deprecation")
                    NsdManager.ResolveListener listener = new NsdManager.ResolveListener() {
                        @Override public void onResolveFailed(NsdServiceInfo info, int error) {
                            main.post(() -> {
                                resolving = false;
                                names.remove(item.getServiceName());
                                next();
                            });
                        }
                        @Override public void onServiceResolved(NsdServiceInfo info) {
                            main.post(() -> {
                                resolving = false;
                                acceptResolved(info);
                                next();
                            });
                        }
                    };
                    nsd.resolveService(item, listener);
                } catch (RuntimeException error) {
                    resolving = false;
                    next();
                }
            }

            @Override public void onDiscoveryStarted(String type) {
                main.post(() -> { started = true; if (closed) stop(); });
            }
            @Override public void onServiceFound(NsdServiceInfo info) {
                main.post(() -> {
                    if (!closed && names.add(info.getServiceName())) {
                        queue.add(info);
                        next();
                    }
                });
            }
            @Override public void onServiceLost(NsdServiceInfo info) {
                main.post(() -> {
                    names.remove(info.getServiceName());
                    queue.removeIf(i -> i.getServiceName().equals(info.getServiceName()));
                });
            }
            @Override public void onDiscoveryStopped(String type) {
                main.post(() -> started = false);
            }
            @Override public void onStartDiscoveryFailed(String type, int error) {
                failure.set("discovery_error_" + error);
                found.countDown();
                main.post(this::stop);
            }
            @Override public void onStopDiscoveryFailed(String type, int error) { }

            void stop() {
                closed = true;
                queue.clear();
                if (Build.VERSION.SDK_INT >= 34 && !activeInfoCallbacks.isEmpty()) {
                    for (Object cb : activeInfoCallbacks) {
                        try {
                            nsd.unregisterServiceInfoCallback((NsdManager.ServiceInfoCallback) cb);
                        } catch (RuntimeException ignored) { }
                    }
                    activeInfoCallbacks.clear();
                }
                if (started) {
                    started = false;
                    try { nsd.stopServiceDiscovery(this); } catch (RuntimeException ignored) { }
                }
            }
        }

        Scan scan = new Scan();
        main.post(() -> {
            try {
                nsd.discoverServices(pairing ? "_adb-tls-pairing._tcp" : "_adb-tls-connect._tcp",
                        NsdManager.PROTOCOL_DNS_SD, scan);
            } catch (RuntimeException error) {
                failure.set("discovery_unavailable");
                found.countDown();
            }
        });
        try {
            found.await(timeoutMillis, TimeUnit.MILLISECONDS);
            if (result.get() == null) {
                throw new java.io.IOException(failure.get() != null ? failure.get()
                        : pairing ? "pairing_service_not_found" : "connection_service_not_found");
            }
            return result.get();
        } finally {
            main.post(scan::stop);
        }
    }
}
