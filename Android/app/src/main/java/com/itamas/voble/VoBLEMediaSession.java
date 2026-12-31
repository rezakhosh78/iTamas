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
    private final VoBLEAudioQueue uplinkQueue = new VoBLEAudioQueue(8);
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
    private volatile com.itamas.LineTrial trial;
    void attachTrial(com.itamas.LineTrial value){ trial=value; }
    boolean carries(com.itamas.LineTrial t){return trial==t && ready() && !receiveOnly();}
    boolean probing(){return trial!=null&&!trial.closed;}
    void confirmPlayback(long age,int ms){
        com.itamas.LineTrial t=trial==null?null:trial.current;
        if(t!=null)t.timing(System.nanoTime()-(age+2)*1000000L,ms);
    }
    private final FrameTimes frameTimes = new FrameTimes();
    long frameAgeMs(long seq) {
        return frameTimes.age(seq, System.nanoTime());
    }
    private volatile String failurePhase = "none";
    private volatile String failureClass = "none";
    private java.util.function.BooleanSupplier captureAllowed = () -> true;
    private volatile boolean earlyKeepaliveEnabled;
    private volatile boolean hfpCoexistenceMode;
    private final AtomicLong earlyKeepalives = new AtomicLong();
    public void setEarlyKeepaliveEnabled(boolean enabled) { earlyKeepaliveEnabled = enabled; }
    public void setHfpCoexistenceMode(boolean enabled) { hfpCoexistenceMode = enabled; }
    public boolean isHfpCoexistenceMode() { return hfpCoexistenceMode; }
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
        frameTimes.clear();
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
            Thread thread = new Thread(runnable, "itamas-voble-media");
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
            byte[] encoded = decrypt(encrypted, mediaKey, true, packet.codec(), packet.streamId(),
                    packet.sequence(), packet.sampleTimestamp());
            // Stream 2 is negotiated early-media transport metadata, not PCM.
            // Authenticate and replay-check it under this call's nonce-derived key.
            if (early) {
                if (packet.streamId() != 2 || encoded.length != 0) return false;
                uplinkSequences.put(packet.streamId(), packet.sequence());
                earlyKeepalives.incrementAndGet();
                return true;
            }
            final byte[] pcm;
            if (packet.codec() == VoBLEProtocol.CODEC_IMA_ADPCM) {
                if (encoded.length != 164) return false;
                pcm = decodeImaAdpcm(encoded);
            } else {
                if (encoded.length != 160) return false;
                pcm = decodeMuLaw(encoded);
            }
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
        ImaAdpcmEncoder downlinkAdpcm = new ImaAdpcmEncoder();
        boolean lastHfp = false;
        long pumpStart = System.nanoTime();
        boolean signalLogged = false;
        try {
            while (running) {
                boolean useHfp = !receiveOnly() && hfpCoexistenceMode;
                if (useHfp != lastHfp) {
                    downlinkAdpcm.reset();
                    lastHfp = useHfp;
                }
                int pcmBytes = useHfp ? 640 : 320;
                long sampleStep = useHfp ? 320L : 160L;
                int codec = useHfp ? VoBLEProtocol.CODEC_IMA_ADPCM : VoBLEProtocol.CODEC_G711_MULAW;
                byte[] pcm = readFrame(bridge.input(), pcmBytes);
                long readAt = System.nanoTime();
                if (!captureAllowed.getAsBoolean()) {
                    recordFailure("capture_gate", null);
                    if (receiveOnly()) {
                        stopFromPump();
                        return;
                    }
                    throw new IOException("call no longer permits capture");
                }
                byte[] encoded = useHfp ? downlinkAdpcm.encode(pcm) : encodeMuLaw(pcm);
                long current = sequence & 0xffff_ffffL;
                if (!receiveOnly()) frameTimes.record(current, readAt);
                sequence = (sequence + 1L) & 0xffff_ffffL;
                nextDownlinkSequence.set(sequence);
                byte[] key = keySnapshot();
                Encrypted encrypted;
                try {
                    encrypted = encrypt(encoded, key, false, codec, 1, current, timestamp);
                } finally {
                    Arrays.fill(key, (byte) 0);
                }
                int flags = downlinkDiscontinuity ? VoBLEProtocol.FLAG_DISCONTINUITY : 0;
                VoBLEProtocol.AudioPacket packet = new VoBLEProtocol.AudioPacket(
                        flags, codec, 1, current, timestamp,
                        encrypted.payload(), encrypted.authenticationTag());
                long deadline = System.nanoTime() + (useHfp ? 80_000_000L : 60_000_000L);
                boolean accepted = false;
                while (running && System.nanoTime() < deadline && !(accepted = downlink.offer(packet))) {
                    Thread.sleep(2);
                }
                if (accepted) {

                    downlinkFrames.incrementAndGet();
                    if (!signalLogged) {
                        for (int i = 0; i + 1 < pcm.length; i += 2) {
                            int sample = (pcm[i] & 255) | (pcm[i + 1] << 8);
                            if (Math.abs(sample) <= 3) continue;
                            signalLogged = true;
                            com.itamas.BridgeLog.info("voble_first_nonzero_queued elapsed_ms="
                                    + (System.nanoTime() - pumpStart) / 1_000_000L);
                            break;
                        }
                    }
                    downlinkDiscontinuity = false;
                } else {
                    droppedFrames.incrementAndGet();
                    downlinkDiscontinuity = true;
                }
                timestamp = (timestamp + sampleStep) & 0xffff_ffffL;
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
                // Keep uplink real-time: if a transient stall queued > 5 frames (>100ms),
                // fast-forward to the 2 freshest frames so iPhone->caller voice stays live.
                int stale = uplinkQueue.size();
                if (stale > 5) for (int n = 0; n < stale - 1; n++) {
                    VoBLEAudioQueue.Frame newer = uplinkQueue.poll();
                    if (newer == null) break;
                    entry = newer;
                    droppedFrames.incrementAndGet();
                }
                byte[] outgoing = entry.payload();
                bridge.output().write(outgoing);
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
        return mac.doFinal(("itamas-early-media-v1:" + nonce).getBytes(java.nio.charset.StandardCharsets.UTF_8));
    }

    public static Encrypted encrypt(
            byte[] plaintext, byte[] key, boolean uplink, int streamId,
            long sequence, long timestamp) throws GeneralSecurityException {
        return encrypt(plaintext, key, uplink, VoBLEProtocol.CODEC_G711_MULAW, streamId, sequence, timestamp);
    }

    public static Encrypted encrypt(
            byte[] plaintext, byte[] key, boolean uplink, int codec, int streamId,
            long sequence, long timestamp) throws GeneralSecurityException {
        Cipher cipher = cipher(Cipher.ENCRYPT_MODE, key, uplink, codec, streamId, sequence, timestamp);
        byte[] joined = cipher.doFinal(plaintext);
        return new Encrypted(
                Arrays.copyOf(joined, joined.length - VoBLEProtocol.AUTH_TAG_LENGTH),
                Arrays.copyOfRange(joined, joined.length - VoBLEProtocol.AUTH_TAG_LENGTH, joined.length));
    }

    public static byte[] decrypt(
            Encrypted encrypted, byte[] key, boolean uplink, int streamId,
            long sequence, long timestamp) throws GeneralSecurityException {
        return decrypt(encrypted, key, uplink, VoBLEProtocol.CODEC_G711_MULAW, streamId, sequence, timestamp);
    }

    public static byte[] decrypt(
            Encrypted encrypted, byte[] key, boolean uplink, int codec, int streamId,
            long sequence, long timestamp) throws GeneralSecurityException {
        Cipher cipher = cipher(Cipher.DECRYPT_MODE, key, uplink, codec, streamId, sequence, timestamp);
        byte[] joined = new byte[encrypted.payload.length + encrypted.authenticationTag.length];
        System.arraycopy(encrypted.payload, 0, joined, 0, encrypted.payload.length);
        System.arraycopy(encrypted.authenticationTag, 0, joined, encrypted.payload.length,
                encrypted.authenticationTag.length);
        return cipher.doFinal(joined);
    }

    private static Cipher cipher(
            int mode, byte[] key, boolean uplink, int codec, int streamId,
            long sequence, long timestamp) throws GeneralSecurityException {
        if (key == null || key.length != 32 || (codec & ~0xff) != 0 || (streamId & ~0xff) != 0
                || (sequence & ~0xffff_ffffL) != 0 || (timestamp & ~0xffff_ffffL) != 0) {
            throw new GeneralSecurityException("invalid media cryptography inputs");
        }
        ByteBuffer nonce = ByteBuffer.allocate(12).order(ByteOrder.BIG_ENDIAN);
        nonce.put((byte) (uplink ? 1 : 2)).put((byte) streamId).putShort((short) 0)
                .putInt((int) timestamp).putInt((int) sequence);
        ByteBuffer aad = ByteBuffer.allocate(11).order(ByteOrder.BIG_ENDIAN);
        aad.put((byte) (uplink ? 1 : 2)).put((byte) codec)
                .put((byte) streamId).putInt((int) sequence).putInt((int) timestamp);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(mode, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce.array()));
        cipher.updateAAD(aad.array());
        return cipher;
    }

    private static final int[] IMA_INDEX_TABLE = {
            -1, -1, -1, -1, 2, 4, 6, 8,
            -1, -1, -1, -1, 2, 4, 6, 8
    };
    private static final int[] IMA_STEP_TABLE = {
            7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
            19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
            50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
            130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
            337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
            876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
            2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
            5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
            15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    };

    /** Stateful 4-bit IMA-ADPCM encoder emitting self-contained packets (4-byte header + nibbles). */
    public static final class ImaAdpcmEncoder {
        private int predictor;
        private int stepIndex;

        public void reset() {
            predictor = 0;
            stepIndex = 0;
        }

        public byte[] encode(byte[] pcm) {
            if (pcm == null || (pcm.length & 3) != 0) {
                throw new IllegalArgumentException("PCM16 LE with even sample count is required");
            }
            int sampleCount = pcm.length / 2;
            byte[] out = new byte[4 + sampleCount / 2];
            out[0] = (byte) (predictor & 0xff);
            out[1] = (byte) ((predictor >>> 8) & 0xff);
            out[2] = (byte) stepIndex;
            out[3] = 0;
            for (int i = 0; i < sampleCount; i += 2) {
                int s0 = (short) ((pcm[i * 2] & 0xff) | (pcm[i * 2 + 1] << 8));
                int s1 = (short) ((pcm[(i + 1) * 2] & 0xff) | (pcm[(i + 1) * 2 + 1] << 8));
                int n0 = encodeSample(s0);
                int n1 = encodeSample(s1);
                out[4 + (i / 2)] = (byte) ((n0 & 0x0f) | ((n1 & 0x0f) << 4));
            }
            return out;
        }

        private int encodeSample(int sample) {
            int step = IMA_STEP_TABLE[stepIndex];
            int diff = sample - predictor;
            int code = 0;
            if (diff < 0) {
                code = 8;
                diff = -diff;
            }
            int vpdiff = step >> 3;
            if (diff >= step) {
                code |= 4;
                diff -= step;
                vpdiff += step;
            }
            step >>= 1;
            if (diff >= step) {
                code |= 2;
                diff -= step;
                vpdiff += step;
            }
            step >>= 1;
            if (diff >= step) {
                code |= 1;
                vpdiff += step;
            }
            predictor = (code & 8) != 0 ? (predictor - vpdiff) : (predictor + vpdiff);
            if (predictor > 32767) predictor = 32767;
            else if (predictor < -32768) predictor = -32768;
            stepIndex += IMA_INDEX_TABLE[code];
            if (stepIndex < 0) stepIndex = 0;
            else if (stepIndex > 88) stepIndex = 88;
            return code;
        }
    }

    public static byte[] decodeImaAdpcm(byte[] encoded) {
        if (encoded == null || encoded.length < 4) {
            throw new IllegalArgumentException("IMA-ADPCM block is required");
        }
        int predictor = (short) ((encoded[0] & 0xff) | (encoded[1] << 8));
        int stepIndex = encoded[2] & 0xff;
        if (stepIndex > 88) stepIndex = 88;
        int nibbleBytes = encoded.length - 4;
        byte[] pcm = new byte[nibbleBytes * 4];
        int outOffset = 0;
        for (int i = 0; i < nibbleBytes; i++) {
            int packed = encoded[4 + i] & 0xff;
            for (int shift = 0; shift <= 4; shift += 4) {
                int code = (packed >>> shift) & 0x0f;
                int step = IMA_STEP_TABLE[stepIndex];
                int vpdiff = step >> 3;
                if ((code & 4) != 0) vpdiff += step;
                if ((code & 2) != 0) vpdiff += (step >> 1);
                if ((code & 1) != 0) vpdiff += (step >> 2);
                predictor = (code & 8) != 0 ? (predictor - vpdiff) : (predictor + vpdiff);
                if (predictor > 32767) predictor = 32767;
                else if (predictor < -32768) predictor = -32768;
                stepIndex += IMA_INDEX_TABLE[code];
                if (stepIndex < 0) stepIndex = 0;
                else if (stepIndex > 88) stepIndex = 88;
                pcm[outOffset++] = (byte) (predictor & 0xff);
                pcm[outOffset++] = (byte) ((predictor >>> 8) & 0xff);
            }
        }
        return pcm;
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
