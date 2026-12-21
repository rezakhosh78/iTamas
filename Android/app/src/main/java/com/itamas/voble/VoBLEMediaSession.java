package com.itamas.voble;

import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.EOFException;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicLong;

import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** One authenticated call-scoped PCM/G.711 BLE media session. */
public final class VoBLEMediaSession implements Closeable {
    public record Identity(String callId, long generation) {
        public Identity {
            if (callId == null || callId.isBlank() || generation <= 0) {
                throw new IllegalArgumentException("valid call identity is required");
            }
        }
    }
    public record Encrypted(byte[] payload, byte[] authenticationTag) {
        public Encrypted {
            payload = payload.clone();
            authenticationTag = authenticationTag.clone();
        }
        @Override public byte[] payload() { return payload.clone(); }
        @Override public byte[] authenticationTag() { return authenticationTag.clone(); }
    }
    public record Stats(long downlinkFrames, long uplinkFrames, long droppedFrames) {}
    public interface BridgeFactory {
        VoBLEPCMBridgeSession open(InetSocketAddress endpoint) throws IOException;
    }
    public interface DownlinkSink { boolean offer(VoBLEProtocol.AudioPacket packet); }

    private final InetSocketAddress endpoint;
    private final BridgeFactory bridgeFactory;
    private final DownlinkSink downlink;
    private final java.util.function.Consumer<VoBLEMediaSession> onFailure;
    private VoBLEProtocol.AudioReassembler uplinkReassembler =
            new VoBLEProtocol.AudioReassembler();
    private final VoBLEAudioQueue uplinkQueue = new VoBLEAudioQueue(2);
    private final Map<Integer, Long> uplinkSequences = new HashMap<>();
    private final AtomicLong downlinkFrames = new AtomicLong();
    private final AtomicLong uplinkFrames = new AtomicLong();
    private final AtomicLong droppedFrames = new AtomicLong();
    private final AtomicLong nextDownlinkSequence = new AtomicLong(0L);
    private final AtomicLong nextDownlinkTimestamp = new AtomicLong(0L);
    private volatile VoBLEPCMBridgeSession bridge;
    private volatile ExecutorService pumps;
    private volatile Identity identity;
    private volatile byte[] mediaKey;
    private volatile boolean running;
    private volatile boolean downlinkDiscontinuity;
    private volatile String failurePhase = "none";
    private volatile String failureClass = "none";
    private java.util.function.BooleanSupplier captureAllowed = () -> true;
    private volatile boolean earlyKeepaliveEnabled;
    private final AtomicLong earlyKeepalives = new AtomicLong();
    public void setEarlyKeepaliveEnabled(boolean enabled) { earlyKeepaliveEnabled = enabled; }
    public long earlyKeepalives() { return earlyKeepalives.get(); }
    public void setCaptureAllowed(java.util.function.BooleanSupplier allowed) { captureAllowed = allowed; }

    public VoBLEMediaSession(
            InetSocketAddress endpoint, BridgeFactory bridgeFactory, DownlinkSink downlink) {
        this(endpoint, bridgeFactory, downlink, ignored -> {});
    }

    public VoBLEMediaSession(InetSocketAddress endpoint, BridgeFactory bridgeFactory,
            DownlinkSink downlink, java.util.function.Consumer<VoBLEMediaSession> onFailure) {
        this.endpoint = endpoint;
        this.bridgeFactory = bridgeFactory;
        this.downlink = downlink;
        this.onFailure = java.util.Objects.requireNonNull(onFailure);
    }

    public long nextDownlinkSequence() { return nextDownlinkSequence.get(); }
    public long nextDownlinkTimestamp() { return nextDownlinkTimestamp.get(); }

    public synchronized void start(Identity call, byte[] key) throws IOException {
        start(call, key, 0L, 0L);
    }

    public synchronized void start(Identity call, byte[] key, long initialSequence, long initialTimestamp) throws IOException {
        if (running && call.equals(identity)) return;
        prepare(call, key, initialSequence, initialTimestamp);
        activate();
    }

    // Open PCM off the lifecycle lock. No frames may flow until the gateway
    // has rechecked this exact call and peer after the socket handshake.
    synchronized void prepare(Identity call, byte[] key, long initialSequence, long initialTimestamp) throws IOException {
        stop();
        if (key == null || key.length != 32) throw new IOException("media key is invalid");
        nextDownlinkSequence.set(initialSequence & 0xffff_ffffL);
        nextDownlinkTimestamp.set(initialTimestamp & 0xffff_ffffL);
        downlinkDiscontinuity = initialSequence > 0L;
        VoBLEPCMBridgeSession opened = bridgeFactory.open(endpoint);
        if (!opened.ready()) {
            opened.close();
            throw new IOException("Audio Bridge is not ready");
        }
        identity = call;
        mediaKey = key.clone();
        uplinkReassembler = new VoBLEProtocol.AudioReassembler();
        uplinkQueue.clear();
        uplinkSequences.clear();
        bridge = opened;
    }

    synchronized boolean prepared() {
        return !running && identity != null && bridge != null && bridge.ready();
    }

    synchronized void activate() throws IOException {
        if (!prepared()) throw new IOException("PCM session no longer prepared");
        VoBLEPCMBridgeSession opened = bridge;
        running = true;
        pumps = Executors.newFixedThreadPool(2, runnable -> {
            Thread thread = new Thread(runnable, "airsim-voble-media");
            thread.setDaemon(true);
            return thread;
        });
        pumps.execute(this::pumpDownlink);
        if (!opened.receiveOnly()) pumps.execute(this::pumpUplink);
        else pumps.execute(() -> {
            try {
                while (running) {
                    if (!captureAllowed.getAsBoolean()) {
                        recordFailure("capture_gate", null);
                        stopFromPump();
                        return;
                    }
                    Thread.sleep(50);
                }
            } catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); }
        });
    }

    public synchronized boolean onUplinkFragment(Identity call, byte[] fragment) {
        if (!running || identity == null || !identity.equals(call) || bridge == null) return false;
        boolean early = bridge.receiveOnly();
        if (early && (!earlyKeepaliveEnabled || !captureAllowed.getAsBoolean())) return false;
        try {
            VoBLEProtocol.AudioPacket packet = uplinkReassembler.append(
                    fragment, System.currentTimeMillis());
            if (packet == null) return true;
            Long previous = uplinkSequences.get(packet.streamId());
            if (previous != null && Long.compareUnsigned(packet.sequence(), previous) <= 0) {
                droppedFrames.incrementAndGet();
                return false;
            }
            Encrypted encrypted = new Encrypted(packet.payload(), packet.authenticationTag());
            byte[] encoded = decrypt(encrypted, mediaKey, true, packet.streamId(),
                    packet.sequence(), packet.sampleTimestamp());
            // Stream 2 is negotiated early-media transport metadata, not PCM.
            // Authenticate and replay-check it under this call's nonce-derived key.
            if (early) {
                if (packet.streamId() != 2 || encoded.length != 0) return false;
                uplinkSequences.put(packet.streamId(), packet.sequence());
                earlyKeepalives.incrementAndGet();
                return true;
            }
            if (encoded.length != 160) return false;
            byte[] pcm = decodeMuLaw(encoded);
            uplinkSequences.put(packet.streamId(), packet.sequence());
            uplinkQueue.offer(packet.sequence(), pcm);
            return true;
        } catch (GeneralSecurityException | IllegalArgumentException error) {
            droppedFrames.incrementAndGet();
            return false;
        }
    }

    public boolean matches(Identity call) { return running && call != null && call.equals(identity); }
    public boolean receiveOnly() {
        VoBLEPCMBridgeSession current = bridge;
        return current != null && current.receiveOnly();
    }

    public boolean ready() {
        VoBLEPCMBridgeSession current = bridge;
        return running && current != null && current.ready();
    }
    public String failurePhase() { return failurePhase; }
    public String failureClass() { return failureClass; }
    public Stats stats() {
        return new Stats(downlinkFrames.get(), uplinkFrames.get(),
                droppedFrames.get() + uplinkQueue.droppedFrames());
    }

    private void pumpDownlink() {
        try { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
        long sequence = nextDownlinkSequence.get();
        long timestamp = nextDownlinkTimestamp.get();
        try {
            while (running) {
                byte[] pcm = readFrame(bridge.input(), 320);
                if (!captureAllowed.getAsBoolean()) {
                    recordFailure("capture_gate", null);
                    if (receiveOnly()) {
                        stopFromPump();
                        return;
                    }
                    throw new IOException("call no longer permits capture");
                }
                byte[] encoded = encodeMuLaw(pcm);
                long current = sequence & 0xffff_ffffL;
                sequence = (sequence + 1L) & 0xffff_ffffL;
                nextDownlinkSequence.set(sequence);
                byte[] key = keySnapshot();
                Encrypted encrypted;
                try {
                    encrypted = encrypt(encoded, key, false, 1, current, timestamp);
                } finally {
                    Arrays.fill(key, (byte) 0);
                }
                int flags = downlinkDiscontinuity ? VoBLEProtocol.FLAG_DISCONTINUITY : 0;
                VoBLEProtocol.AudioPacket packet = new VoBLEProtocol.AudioPacket(
                        flags, VoBLEProtocol.CODEC_G711_MULAW, 1, current, timestamp,
                        encrypted.payload(), encrypted.authenticationTag());
                long deadline = System.nanoTime() + 25_000_000L;
                boolean accepted = false;
                while (running && System.nanoTime() < deadline && !(accepted = downlink.offer(packet))) {
                    Thread.sleep(2);
                }
                if (accepted) {
                    downlinkFrames.incrementAndGet();
                    downlinkDiscontinuity = false;
                } else {
                    droppedFrames.incrementAndGet();
                    downlinkDiscontinuity = true;
                }
                timestamp = (timestamp + 160L) & 0xffff_ffffL;
                nextDownlinkTimestamp.set(timestamp);
            }
        } catch (EOFException ignored) {
            recordFailure("downlink_eof", ignored);
            stopFromPump();
        } catch (Exception error) {
            recordFailure("downlink", error);
            stopFromPump();
        }
    }

    private void pumpUplink() {
        try { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
        try {
            while (running) {
                VoBLEAudioQueue.Frame entry = uplinkQueue.pollWait(50);
                if (entry == null) continue;
                bridge.output().write(entry.payload());
                uplinkFrames.incrementAndGet();
            }
        } catch (Exception error) {
            recordFailure("uplink", error);
            stopFromPump();
        }
    }

    private synchronized void recordFailure(String phase, Throwable error) {
        if (!"none".equals(failurePhase)) return;
        failurePhase = phase;
        failureClass = error == null ? "none" : error.getClass().getSimpleName();
    }

    private void stopFromPump() {
        synchronized (this) {
            if (!running) return;
            running = false;
            VoBLEPCMBridgeSession active = bridge;
            if (active != null) try { active.close(); } catch (IOException ignored) {}
        }
        // Release the exact failed owner once, outside the media lock. A surviving
        // GATT control connection must not keep Android output muted after PCM EOF.
        onFailure.accept(this);
    }

    @Override public synchronized void close() { stop(); }

    public synchronized void stop() {
        running = false;
        VoBLEPCMBridgeSession active = bridge;
        bridge = null;
        if (active != null) try { active.close(); } catch (IOException ignored) {}
        ExecutorService workers = pumps;
        pumps = null;
        if (workers != null) workers.shutdownNow();
        byte[] key = mediaKey;
        mediaKey = null;
        if (key != null) Arrays.fill(key, (byte) 0);
        identity = null;
        uplinkQueue.clear();
        uplinkSequences.clear();
    }

    private synchronized byte[] keySnapshot() throws GeneralSecurityException {
        if (!running || mediaKey == null) throw new GeneralSecurityException("media session stopped");
        return mediaKey.clone();
    }

    public static byte[] earlyMediaKey(byte[] key, String nonce) throws GeneralSecurityException {
        if (nonce == null || !nonce.matches("[a-fA-F0-9-]{36}")) throw new GeneralSecurityException("invalid media nonce");
        javax.crypto.Mac mac = javax.crypto.Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        return mac.doFinal(("airsim-early-media-v1:" + nonce).getBytes(java.nio.charset.StandardCharsets.UTF_8));
    }

    public static Encrypted encrypt(
            byte[] plaintext, byte[] key, boolean uplink, int streamId,
            long sequence, long timestamp) throws GeneralSecurityException {
        Cipher cipher = cipher(Cipher.ENCRYPT_MODE, key, uplink, streamId, sequence, timestamp);
        byte[] joined = cipher.doFinal(plaintext);
        return new Encrypted(
                Arrays.copyOf(joined, joined.length - VoBLEProtocol.AUTH_TAG_LENGTH),
                Arrays.copyOfRange(joined, joined.length - VoBLEProtocol.AUTH_TAG_LENGTH, joined.length));
    }

    public static byte[] decrypt(
            Encrypted encrypted, byte[] key, boolean uplink, int streamId,
            long sequence, long timestamp) throws GeneralSecurityException {
        Cipher cipher = cipher(Cipher.DECRYPT_MODE, key, uplink, streamId, sequence, timestamp);
        byte[] joined = new byte[encrypted.payload.length + encrypted.authenticationTag.length];
        System.arraycopy(encrypted.payload, 0, joined, 0, encrypted.payload.length);
        System.arraycopy(encrypted.authenticationTag, 0, joined, encrypted.payload.length,
                encrypted.authenticationTag.length);
        return cipher.doFinal(joined);
    }

    private static Cipher cipher(
            int mode, byte[] key, boolean uplink, int streamId,
            long sequence, long timestamp) throws GeneralSecurityException {
        if (key == null || key.length != 32 || (streamId & ~0xff) != 0
                || (sequence & ~0xffff_ffffL) != 0 || (timestamp & ~0xffff_ffffL) != 0) {
            throw new GeneralSecurityException("invalid media cryptography inputs");
        }
        ByteBuffer nonce = ByteBuffer.allocate(12).order(ByteOrder.BIG_ENDIAN);
        nonce.put((byte) (uplink ? 1 : 2)).put((byte) streamId).putShort((short) 0)
                .putInt((int) timestamp).putInt((int) sequence);
        ByteBuffer aad = ByteBuffer.allocate(11).order(ByteOrder.BIG_ENDIAN);
        aad.put((byte) (uplink ? 1 : 2)).put((byte) VoBLEProtocol.CODEC_G711_MULAW)
                .put((byte) streamId).putInt((int) sequence).putInt((int) timestamp);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(mode, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce.array()));
        cipher.updateAAD(aad.array());
        return cipher;
    }

    public static byte[] encodeMuLaw(byte[] pcm) {
        if (pcm == null || (pcm.length & 1) != 0) throw new IllegalArgumentException("PCM16 LE is required");
        byte[] output = new byte[pcm.length / 2];
        for (int index = 0; index < output.length; index++) {
            int sample = (short) ((pcm[index * 2] & 0xff) | (pcm[index * 2 + 1] << 8));
            output[index] = linearToMuLaw(sample);
        }
        return output;
    }

    public static byte[] decodeMuLaw(byte[] encoded) {
        if (encoded == null) throw new IllegalArgumentException("G.711 payload is required");
        byte[] output = new byte[encoded.length * 2];
        for (int index = 0; index < encoded.length; index++) {
            short sample = muLawToLinear(encoded[index]);
            output[index * 2] = (byte) sample;
            output[index * 2 + 1] = (byte) (sample >>> 8);
        }
        return output;
    }

    private static byte linearToMuLaw(int sample) {
        final int bias = 0x84;
        int sign = (sample >> 8) & 0x80;
        if (sign != 0) sample = -sample;
        sample = Math.min(32635, sample) + bias;
        int exponent = 7;
        for (int mask = 0x4000; exponent > 0 && (sample & mask) == 0; mask >>= 1) exponent--;
        int mantissa = (sample >> (exponent + 3)) & 0x0f;
        return (byte) ~(sign | (exponent << 4) | mantissa);
    }

    private static short muLawToLinear(byte value) {
        int mu = ~value & 0xff;
        int sign = mu & 0x80;
        int exponent = (mu >> 4) & 0x07;
        int mantissa = mu & 0x0f;
        int sample = ((mantissa << 3) + 0x84) << exponent;
        sample -= 0x84;
        return (short) (sign == 0 ? sample : -sample);
    }

    private static byte[] readFrame(java.io.InputStream input, int length) throws IOException {
        ByteArrayOutputStream output = new ByteArrayOutputStream(length);
        byte[] buffer = new byte[length];
        while (output.size() < length) {
            int count = input.read(buffer, 0, length - output.size());
            if (count < 0) throw new EOFException("Audio Bridge stream ended");
            if (count > 0) output.write(buffer, 0, count);
        }
        return output.toByteArray();
    }
}
