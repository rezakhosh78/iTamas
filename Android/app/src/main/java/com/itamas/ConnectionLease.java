package com.itamas;

/** Monotonic authenticated-presence lease; saved credentials never imply connected. */
public final class ConnectionLease {
    private final java.util.Map<String, Long> peers = new java.util.concurrent.ConcurrentHashMap<>();
    public void seen(String peer, long now) { peers.put(peer, now); }
    public void remove(String peer) { peers.remove(peer); }
    public void clear() { peers.clear(); }
    public boolean connected(long now) {
        peers.entrySet().removeIf(entry -> now < entry.getValue() || now - entry.getValue() > 15000);
        return !peers.isEmpty();
    }
}
