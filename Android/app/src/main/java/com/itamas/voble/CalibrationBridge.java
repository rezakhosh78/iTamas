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
    interface Restore { VoBLEPCMBridgeSession open() throws IOException; }
    private final Restore restore;
    private volatile VoBLEPCMBridgeSession route;
    private volatile boolean closed, restoring;
    private final Thread worker;
    static VoBLEPCMBridgeSession open(InetSocketAddress address, AudioCalibration test, Restore restore) throws IOException {
        return VoBLEPCMBridgeSession.wrap(new CalibrationBridge(test,restore,(profile,trial)->
                VerifiedCallAudio.candidate(address,profile,test.reinforced,test.muteMethod)));
    }

    CalibrationBridge(AudioCalibration test, Restore restore, Opener opener) {
        this.test = test;
        this.restore = restore;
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
                if (test.needsChange()) {
                    replace(null);
                    if(!test.advance())break;
                    Thread.sleep(65);
                    continue;
                }
                if(test.unavailable){
                    if(route!=null)replace(null);
                    Thread.sleep(60);continue;
                }
                if (route == null) {
                    try {
                        VoBLEPCMBridgeSession opened=opener.open(test.profile,true);
                        if (!test.active() || closed) { opened.close(); break; }
                        replace(opened);
                        test.ready();
                        com.itamas.BridgeLog.info("audio_test_open profile="+test.profile+" mute="+test.muteMethod);
                    } catch(IOException unavailable) {
                        com.itamas.BridgeLog.info("audio_test_unavailable profile="+test.profile+" mute="+test.muteMethod+" error="+unavailable.getClass().getSimpleName());
                        test.lostStream();
                    }
                }
                Thread.sleep(45);
            }
            if (closed || test.ended) return;
            replace(null);
            restoring = true;
            Thread.sleep(65);
            if (closed || test.ended) return;
            // With no approved route keep the BLE session idle until the call ends.
            // An EOF would trigger normal call recovery and a misleading setup error.
            replace(restore.open());
        } catch (InterruptedException stopped) {
            Thread.currentThread().interrupt();
        } catch (IOException | RuntimeException error) {
            test.fail();
            try { close(); } catch (IOException ignored) {}
        }
    }

    private void broken(VoBLEPCMBridgeSession source, IOException failure) throws IOException {
        if (source != route) return;
        if (restoring) throw failure;
        if (test.switching) return;
        if (!test.active()) return;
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
                if (source != null && (restoring || (!test.switching && !test.unavailable))) {
                    try {
                        int n=source.input().read(data,off,len);
                        if(n<0)throw new EOFException();
                        if (route == source) {
                            if (test.active()) {
                                boolean wasSilent=test.digitalSilence;
                                test.frame(off==0 && n==data.length?data:Arrays.copyOfRange(data,off,off+n), false);
                                if(wasSilent!=test.digitalSilence)com.itamas.BridgeLog.info("audio_test_rx profile="+test.profile+" mute="+test.muteMethod+" digital_zero="+test.digitalSilence);
                            }
                            return n;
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
                    if (!test.live() || test.switching || test.unavailable)return;

                }
                try {
                    source.output().write(data,off,len);
                    if(source==route && !restoring && test.active())
                        test.frame(off==0 && len==data.length?data:Arrays.copyOfRange(data,off,off+len),true);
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
