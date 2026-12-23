package com.itamas;

final class PrivilegedBridgeCoordinator {
    interface Transport {
        String startBridge() throws Exception;
        String status() throws Exception;
        String setLocalOutputMuted(boolean muted) throws Exception;
        /** Transport tag lets the privileged side choose a stream-safe policy. */
        default String setLocalOutputMuted(boolean muted, String transport) throws Exception {
            return setLocalOutputMuted(muted);
        }
        default String setLocalOutputMuted(boolean muted, String transport, String policy) throws Exception {
            if (!"minimum_nonzero_volume".equals(policy) && !"mute".equals(policy))
                throw new java.io.IOException("privileged service needs audio policy update");
            return setLocalOutputMuted(muted, transport);
        }
        default String audioSnapshot() throws Exception { throw new java.io.IOException("snapshot unsupported"); }
    }

    private volatile Transport transport;
    private volatile long connectionGeneration;

    long connectionGeneration() { return connectionGeneration; }
    private String outputPolicy = "mute";
    private boolean desiredMuted;
    private boolean hasMuteIntent;
    private String desiredTransport = PrivilegedBridgeProtocol.TRANSPORT_VOWLAN;
    private String lastResult = "disconnected";
    private volatile String lastBridgeStatus = "disconnected";

    synchronized void connect(Transport value) throws Exception {
        connectionGeneration++;
        transport = value;
        lastBridgeStatus = value.startBridge();
        lastResult = lastBridgeStatus;
        if (hasMuteIntent) lastResult = value.setLocalOutputMuted(desiredMuted, desiredTransport, effectivePolicy());
    }

    synchronized void disconnect() {
        connectionGeneration++;
        transport = null;
        lastResult = "disconnected";
        lastBridgeStatus = "disconnected";
    }

    private boolean incomingMute;

    private String effectivePolicy() {
        return incomingMute ? "mute" : outputPolicy;
    }

    synchronized void setLocalOutputMuted(boolean muted) throws Exception {
        setLocalOutputMuted(muted, desiredTransport);
    }

    synchronized void setLocalOutputMuted(boolean muted, String transportTag) throws Exception {
        setLocalOutputMuted(muted, transportTag, false);
    }

    synchronized void setLocalOutputMuted(boolean muted, String transportTag, boolean incoming) throws Exception {
        setLocalOutputMuted(muted, transportTag, incoming, false, false);
    }

    synchronized void setLocalOutputMuted(boolean muted, String transportTag, boolean incoming,
                                         boolean reserve, boolean passive) throws Exception {
        incomingMute = muted && incoming;
        desiredMuted = muted;
        hasMuteIntent = hasMuteIntent || muted;
        desiredTransport = PrivilegedBridgeProtocol.TRANSPORT_VOBLE.equals(transportTag)
                ? PrivilegedBridgeProtocol.TRANSPORT_VOBLE
                : PrivilegedBridgeProtocol.TRANSPORT_VOWLAN;
        if (transport != null && hasMuteIntent) {
            // One-shot hint. Never replay a ringing reservation on bridge reconnect.
            lastResult = transport.setLocalOutputMuted(muted, desiredTransport,
                    reserve && incomingMute ? "mute_answer" : passive && "mute".equals(effectivePolicy()) ? "mute_ringing" : effectivePolicy());
            // The vendor may clamp the stream while rejecting the device policy.
            // Signal the asynchronous retrier without rolling back the saved volume.
            if (incomingMute && lastResult != null && lastResult.startsWith("local_output_mute_clamped"))
                throw new java.io.IOException("built-in call output suppression unverified");
        }
    }

    synchronized void setOutputPolicy(String policy) throws Exception {
        if (!"mute".equals(policy) && !"preserve_volume".equals(policy)
                && !"minimum_nonzero_volume".equals(policy) && !"minimum_volume".equals(policy))
            throw new java.io.IOException("unsupported audio volume policy");
        outputPolicy = policy;
        if (transport != null && hasMuteIntent)
            lastResult = transport.setLocalOutputMuted(desiredMuted, desiredTransport, effectivePolicy());
    }

    synchronized boolean desiredMuted() {
        return desiredMuted;
    }

    AudioWatchdogSnapshot audioSnapshot() throws Exception {
        Transport current;
        synchronized (this) { current = transport; }
        if (current == null) throw new java.io.IOException("privileged transport disconnected");
        // A slow OEM AudioManager query must not hold the mute/restore coordinator lock.
        return AudioWatchdogSnapshot.parse(current.audioSnapshot());
    }

    synchronized void reassertLocalOutputMuted() throws Exception {
        if (!desiredMuted || !hasMuteIntent) throw new java.io.IOException("obsolete mute intent");
        if (transport == null) throw new java.io.IOException("privileged transport disconnected");
        lastResult = transport.setLocalOutputMuted(true, desiredTransport, effectivePolicy());
    }

    synchronized String lastResult() {
        return lastResult;
    }

    String refreshStatus() throws Exception {
        Transport current;
        long generation;
        synchronized (this) {
            current = transport;
            generation = connectionGeneration;
            if (current == null) return lastResult;
        }
        String report = current.status();
        synchronized (this) {
            if (current != transport || generation != connectionGeneration) return lastBridgeStatus;
            lastBridgeStatus = report;
            if (!desiredMuted) lastResult = report;
            return report;
        }
    }

    boolean bridgeRunning() {
        return PCMBridgeStatus.isRunning(lastBridgeStatus);
    }

    boolean connected() {
        return transport != null;
    }
}
