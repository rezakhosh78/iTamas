package com.itamas;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Enumeration;
import java.util.HashSet;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Bounded mDNS discovery compatible with Android 13 (API 33) through Android 17 (API 37),
 * restricted to addresses owned by this Android device.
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

    static Endpoint find(Context context, boolean pairing, long timeoutMillis) throws Exception {
        return find(context, pairing, timeoutMillis, java.util.Collections.emptySet());
    }

    static Endpoint find(Context context, boolean pairing, long timeoutMillis, java.util.Set<String> excludeEndpoints) throws Exception {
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
                if (selected == null) return;
                String host = normalizeHostAddress(selected);
                if (host != null && !host.isEmpty()) {
                    String key = host + ":" + port;
                    if (excludeEndpoints != null && excludeEndpoints.contains(key)) return;
                    if (result.compareAndSet(null, new Endpoint(host, port))) {
                        found.countDown();
                    }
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
                if (closed || resolving || queue.isEmpty()) return;
                NsdServiceInfo item = queue.remove();
                resolving = true;
                try {
                    @SuppressWarnings("deprecation")
                    NsdManager.ResolveListener listener = new NsdManager.ResolveListener() {
                        @Override public void onResolveFailed(NsdServiceInfo info, int error) {
                            main.post(() -> {
                                resolving = false;
                                if (Build.VERSION.SDK_INT >= 34 && !closed) {
                                    registerInfoCallbackApi34(item);
                                } else {
                                    names.remove(item.getServiceName());
                                }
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
                    if (Build.VERSION.SDK_INT >= 34 && !closed) {
                        registerInfoCallbackApi34(item);
                    }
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
                nsd.discoverServices(pairing ? "_adb-tls-pairing._tcp." : "_adb-tls-connect._tcp.",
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
