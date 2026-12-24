package com.itamas;

/** Treat a single disabled transport from older releases as a mode selection. */
public final class BridgeTransportPolicy {
    private BridgeTransportPolicy() {}

    public static boolean migrateAllowed(boolean selected, boolean other) {
        return selected || other;
    }
}
