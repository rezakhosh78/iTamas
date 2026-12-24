package com.itamas;

import android.content.Context;
import android.content.Intent;

/** User intent is durable; liveness is derived only from authenticated traffic. */
public final class BridgeConnectionState {
    private static final ConnectionLease peers = new ConnectionLease();
    private static volatile String wlanName = "";
    private static volatile String bleName = "";
    private static volatile String currentWlanPeer = "";
    public static void rememberName(Context context, String peer, String name) {
        if (peer == null || !peer.matches("[a-fA-F0-9]{16,128}")) return;
        String clean = cleanName(name);
        if (!clean.isEmpty()) context.getSharedPreferences("bridge_peer_names", Context.MODE_PRIVATE)
                .edit().putString(peer, clean).apply();
    }
    public static void bluetoothName(String name) { bleName = cleanName(name); }
    public static String connectedIPhoneName(boolean wlan, boolean ble) {
        String name = wlan && !wlanName.isEmpty() ? wlanName : ble ? bleName : "";
        return name.isEmpty() ? "iPhone" : name;
    }
    private static String cleanName(String name) {
        if (name == null) return "";
        String value = name.replaceAll("[\\p{Cntrl}\\p{Cf}]", "").trim();
        return value.length() > 48 ? value.substring(0, 48) : value;
    }
    private BridgeConnectionState() {}
    public static boolean allowed(Context context, boolean wlan) {
        var preferences = context.getSharedPreferences("bridge_connection", Context.MODE_PRIVATE);
        boolean wifi = preferences.getBoolean("wlan", true);
        boolean bluetooth = preferences.getBoolean("ble", true);
        // Previous UI stored one false merely because the other mode was
        // selected. Repair that state on upgrade, but preserve explicit
        // Disconnect, which stored both false.
        if (wifi != bluetooth) {
            preferences.edit().putBoolean("wlan", true).putBoolean("ble", true).apply();
        }
        return BridgeTransportPolicy.migrateAllowed(wlan ? wifi : bluetooth,
            wlan ? bluetooth : wifi);
    }
    public static void seen(String peer) { peers.seen(peer, android.os.SystemClock.elapsedRealtime()); }
    public static void seen(Context context, String peer) {
        seen(peer);
        currentWlanPeer = peer;
        wlanName = context.getSharedPreferences("bridge_peer_names", Context.MODE_PRIVATE)
                .getString(peer, "");
    }
    public static void clear() { peers.clear(); wlanName = ""; bleName = ""; currentWlanPeer = ""; }
    public static void disconnected(String peer) {
        peers.remove(peer);
        if (peer != null && peer.equals(currentWlanPeer)) { currentWlanPeer = ""; wlanName = ""; }
    }
    public static boolean wlanConnected() {
        return peers.connected(android.os.SystemClock.elapsedRealtime());
    }
    public static void connect(Context context, boolean wlan) {
        context.getSharedPreferences("bridge_connection", Context.MODE_PRIVATE).edit()
            // Selection is a pairing workflow, not a permanent exclusion of the
            // other transport. Automatic fallback needs both listeners alive.
            .putBoolean("wlan", true).putBoolean("ble", true).commit();
        com.itamas.voble.VoBLEGatewayService.start(context);
    }
    public static void disconnect(Context context) {
        context.getSharedPreferences("bridge_connection", Context.MODE_PRIVATE).edit()
            .putBoolean("wlan", false).putBoolean("ble", false).commit();
        clear();
        context.stopService(new Intent(context, com.itamas.voble.VoBLEGatewayService.class));
    }
}
