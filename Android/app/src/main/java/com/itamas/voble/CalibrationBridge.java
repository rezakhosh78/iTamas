package com.itamas.voble;

import com.itamas.AudioCalibration;
import java.io.*;
import java.net.InetSocketAddress;
import java.util.Arrays;

/** The BLE pumps keep their sequence numbers and keys while the local PCM socket changes. */
final class CalibrationBridge implements VoBLEPCMBridgeSession.Duplex {
    interface Opener { VoBLEPCMBridgeSession open(int profile, boolean trial) throws IOException; }
    private final Opener opener;
    private final AudioCalibration test;
    private final int previous;
    private volatile VoBLEPCMBridgeSession route;
    private volatile boolean closed, restoring;
    private final Thread worker;
    private volatile VoBLEPCMBridgeSession framed;
    private int remaining;
    private VoBLEPCMBridgeSession lastRead;

    private void readPcm(VoBLEPCMBridgeSession source, byte[] data, int off, int len) throws IOException {
        DataInputStream input = new DataInputStream(source.input());
        if (source != framed) { input.readFully(data, off, len); return; }
        if (lastRead != source) { remaining = 0; lastRead = source; }
        while (len > 0) {
            if (remaining == 0) {
                int reply = input.readUnsignedByte();
                remaining = input.readUnsignedShort();
                if (remaining == 0 || remaining > 320 || (remaining & 1) != 0)
                    throw new IOException("Invalid test PCM length");
                if (source == route) test.acknowledge(reply);
            }
            int n = Math.min(remaining, len);
            input.readFully(data, off, n);
            remaining -= n;
            off += n;
            len -= n;
        }
    }

    static VoBLEPCMBridgeSession open(InetSocketAddress address, AudioCalibration test, int previous) throws IOException {
        return VoBLEPCMBridgeSession.wrap(new CalibrationBridge(test, previous, (profile, trial) ->
                VoBLEPCMBridgeSession.open(address, VoBLEPCMBridgeSession.socketConnector(),
                        false, false, profile, trial)));
    }

    CalibrationBridge(AudioCalibration test, int previous, Opener opener) {
        this.test = test;
        this.previous = previous;
        this.opener = opener;
        test.opening();
        worker = new Thread(this::run, "call-audio-calibration");
        worker.setDaemon(true);
        worker.start();
    }

    private synchronized void replace(VoBLEPCMBridgeSession next) throws IOException {
        if (closed && next != null) { next.close(); return; }
        VoBLEPCMBridgeSession old = route;
        route = next;
        if (old != null) old.close();
    }

    private void run() {
        try {
            while (!closed && test.active()) {
                if (!test.live()) { Thread.sleep(100); continue; }
                if (route == null) {
                    try {
                        VoBLEPCMBridgeSession opened = opener.open(test.profile, true);
                        if (!test.active() || closed) { opened.close(); break; }
                        if (test.profile != 7) framed = opened;
                        replace(opened);
                        test.ready();
                    } catch (IOException unavailable) {
                        if (!test.advance()) break;
                        Thread.sleep(100);
                        continue;
                    }
                }
                if (test.needsChange()) {
                    if (test.changeTx()) continue;
                    if (!test.advance()) break;
                    replace(null);
                    Thread.sleep(120);
                } else Thread.sleep(100);
            }
            if (closed || test.accepted || test.ended) return;
            replace(null);
            restoring = true;
            Thread.sleep(120);
            if (closed || test.ended) return;
            try { replace(opener.open(previous, false)); }
            catch (IOException error) {
                if (previous == 0 || closed) throw error;
                replace(opener.open(0, false));
            }
        } catch (InterruptedException stopped) {
            Thread.currentThread().interrupt();
        } catch (IOException | RuntimeException error) {
            test.fail();
            try { close(); } catch (IOException ignored) {}
        }
    }

    private void broken(VoBLEPCMBridgeSession source, IOException failure) throws IOException {
        if (source != route) return;
        if (restoring || !test.active()) throw failure;
        test.lostStream();
    }

    public InputStream input() {
        return new InputStream() {
            public int read() throws IOException {
                byte[] one = new byte[1];
                return read(one, 0, 1) < 0 ? -1 : one[0] & 255;
            }
            public int read(byte[] data, int off, int len) throws IOException {
                if (closed) return -1;
                if (len == 0) return 0;
                VoBLEPCMBridgeSession source = route;
                if (source != null && (restoring || !test.switching || test.heard)) {
                    try {
                        readPcm(source, data, off, len);
                        if (route == source) {
                            if (test.active() && off == 0 && data.length == len) test.frame(data, false);
                            return len;
                        }
                    } catch (IOException error) { broken(source, error); }
                }
                Arrays.fill(data, off, off + len, (byte)0);
                try { Thread.sleep(Math.max(1, len / 16)); }
                catch (InterruptedException e) { Thread.currentThread().interrupt(); throw new InterruptedIOException(); }
                return len;
            }
        };
    }

    public OutputStream output() {
        return new OutputStream() {
            public void write(int b) throws IOException { write(new byte[]{(byte)b},0,1); }
            public void write(byte[] data, int off, int len) throws IOException {
                VoBLEPCMBridgeSession source = route;
                if (closed) throw new IOException("Session closed");
                if (source == null) return;
                if (!test.accepted && !restoring) {
                    if (!test.live() || (test.switching && !test.heard)) return;
                    if (!test.heard || test.switching || test.exhaustedTx) data = new byte[data.length];
                    else if (off == 0 && len == data.length) test.frame(data, true);
                }
                try {
                    if (source != framed) source.output().write(data, off, len);
                    else {
                        if (len % 320 != 0) throw new IOException("Invalid microphone frame");
                        byte[] packet = new byte[321];
                        for (int pos = 0; pos < len; pos += 320) {
                            packet[0] = (byte)test.txRequest;
                            System.arraycopy(data, off + pos, packet, 1, 320);
                            source.output().write(packet);
                        }
                    }
                }
                catch (IOException error) { broken(source, error); }
            }
        };
    }

    public void close() throws IOException {
        closed = true;
        worker.interrupt();
        replace(null);
    }
}
