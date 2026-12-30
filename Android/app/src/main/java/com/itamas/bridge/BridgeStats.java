package com.itamas.bridge;

final class BridgeStats {
    boolean calibration, reinforced;
    int muteMethod;
    volatile int txReply; // Calibration-only packet acknowledgement: high bit means rejected.
    int requestedProfile; // Per socket, never inherited by a later call.
    private final CallSignal rx = new CallSignal(), tx = new CallSignal();
    record Window(Snapshot totals, boolean rxActive, boolean txActive, int rxRms, int txRms) {}
    synchronized Window finishWindow() {
        Window result = new Window(snapshot(), rx.active(), tx.active(), rx.rms(), tx.rms());
        rx.reset(); tx.reset();
        return result;
    }
    synchronized void resetAudio() {
        rx.reset(); tx.reset();
        downlinkBytes = 0; downlinkPeak = 0; uplinkBytes = 0; uplinkPeak = 0;
    }
    // A previous route's peaks cannot qualify its replacement for future calls.
    synchronized void resetRoutePeaks() {
        rx.reset(); tx.reset();
        downlinkPeak = 0;
        uplinkPeak = 0;
    }
    private long downlinkBytes;
    private int downlinkPeak;
    private long uplinkBytes;
    private int uplinkPeak;
    private long rejectedClients;

    synchronized void recordDownlink(byte[] pcm, int length) {
        validatePCM(pcm, length);
        downlinkBytes += length;
        downlinkPeak = Math.max(downlinkPeak, rx.accept(pcm, length));
    }

    synchronized void recordUplink(byte[] pcm, int length) {
        validatePCM(pcm, length);
        uplinkBytes += length;
        uplinkPeak = Math.max(uplinkPeak, tx.accept(pcm, length));
    }

    synchronized void recordRejectedClient() {
        rejectedClients++;
    }

    synchronized Snapshot snapshot() {
        return new Snapshot(
            downlinkBytes,
            downlinkBytes / BridgeProtocol.FRAME_BYTES,
            downlinkPeak,
            uplinkBytes,
            uplinkBytes / BridgeProtocol.FRAME_BYTES,
            uplinkPeak,
            rejectedClients);
    }

    private static void validatePCM(byte[] pcm, int length) {
        if (length < 0 || length > pcm.length || (length & 1) != 0) {
            throw new IllegalArgumentException("Audio Bridge length must be even and within buffer");
        }
    }


    record Snapshot(
        long downlinkBytes,
        long downlinkFrames,
        int downlinkPeak,
        long uplinkBytes,
        long uplinkFrames,
        int uplinkPeak,
        long rejectedClients) {
        String downlinkSignal() {
            return downlinkBytes == 0 ? "not_observed" : downlinkPeak == 0 ? "all_zero" : "observed";
        }
    }
}
