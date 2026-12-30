package com.itamas.voble;

import java.io.Closeable;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

/** Authenticates the local/AVF PCM bridge before exposing either audio direction. */
public final class VoBLEPCMBridgeSession implements Closeable {
    private static final byte[] SCREEN_OUT = "ITAMASSO01\n".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] SCREEN_IN = "ITAMASSI01\n".getBytes(StandardCharsets.US_ASCII);
    private static volatile int screeningMask;
    private static int pendingTrials;

    public static synchronized void scheduleTrial(int bit) {
        pendingTrials |= bit & 3;
    }

    public static synchronized void clearTrials() {
        pendingTrials = 0;
    }

    private static synchronized boolean useScreening(boolean incoming) {
        int bit = incoming ? 1 : 2;
        boolean screening = ((screeningMask ^ pendingTrials) & bit) != 0;
        pendingTrials &= ~bit;
        return screening;
    }
    public static void setAutomaticRoutes(int mask) { screeningMask = mask & 3; }

    private static final byte[] HELLO = "ITAMASPCM1\n".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] INCOMING_HELLO = "ITAMASIN01\n".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] RX_HELLO = "ITAMASRX01\n".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] READY = "ITAMASREADY".getBytes(StandardCharsets.US_ASCII);

    public interface Duplex extends Closeable {
        InputStream input() throws IOException;
        OutputStream output() throws IOException;
        default void handshakeComplete() throws IOException {}
    }

    public interface Connector { Duplex connect(InetSocketAddress endpoint) throws IOException; }

    private final Duplex duplex;
    private final InputStream input;
    private final OutputStream output;
    private volatile boolean ready;
    private boolean receiveOnly;

    private VoBLEPCMBridgeSession(Duplex duplex, InputStream input, OutputStream output) {
        this.duplex = duplex;
        this.input = input;
        this.output = output;
        ready = true;
    }

    public static VoBLEPCMBridgeSession open(InetSocketAddress endpoint, Connector connector)
            throws IOException {
        return open(endpoint, connector, false);
    }

    public static VoBLEPCMBridgeSession open(InetSocketAddress endpoint, Connector connector, boolean receiveOnly)
            throws IOException {
        return open(endpoint, connector, receiveOnly, false);
    }

    public static VoBLEPCMBridgeSession open(
            InetSocketAddress endpoint, Connector connector, boolean receiveOnly, boolean incomingCall)
            throws IOException {
        return open(endpoint, connector, receiveOnly, incomingCall, 0, false);
    }

    public static VoBLEPCMBridgeSession open(InetSocketAddress endpoint, Connector connector,
            boolean receiveOnly, boolean incomingCall, int profile, boolean testing) throws IOException {
        return open(endpoint,connector,receiveOnly,incomingCall,profile,testing,false);
    }

    public static VoBLEPCMBridgeSession open(InetSocketAddress endpoint, Connector connector,
            boolean receiveOnly, boolean incomingCall, int profile, boolean testing, boolean reinforced) throws IOException {
        return open(endpoint,connector,receiveOnly,incomingCall,profile,testing,reinforced,0);
    }

    public static VoBLEPCMBridgeSession open(InetSocketAddress endpoint, Connector connector,
            boolean receiveOnly, boolean incomingCall, int profile, boolean testing, boolean reinforced, int muteMethod) throws IOException {
        if (muteMethod<0 || muteMethod>2 || (profile==0 && muteMethod!=0)) throw new IOException("Invalid mute method");
        int options=2*muteMethod+(reinforced?1:0);
        if (profile != 0 && (profile < 1 || profile > 73 || receiveOnly || (incomingCall && testing)
                || endpoint == null || endpoint.getAddress() == null || !endpoint.getAddress().isLoopbackAddress()))
            throw new IOException("Invalid calibration endpoint");
        if (endpoint == null || connector == null) throw new IOException("Audio Bridge endpoint is unavailable");
        Duplex duplex = connector.connect(endpoint);
        try {
            InputStream input = duplex.input();
            OutputStream output = duplex.output();
            boolean alternate = profile == 0 && !receiveOnly && endpoint.getAddress() != null
                    && endpoint.getAddress().isLoopbackAddress() && useScreening(incomingCall);
            output.write(profile != 0 ? ((testing ? "ITAMASX" : incomingCall ? "ITAMASI" : "ITAMASV") + options + (profile < 10 ? "0" : "") + profile + "\n").getBytes(StandardCharsets.US_ASCII)
                    : receiveOnly ? RX_HELLO : alternate ? (incomingCall ? SCREEN_IN : SCREEN_OUT)
                    : (incomingCall ? INCOMING_HELLO : HELLO));
            output.flush();
            byte[] response = readExactly(input, READY.length);
            if (!Arrays.equals(response, READY)) throw new IOException("Audio Bridge handshake failed");
            duplex.handshakeComplete();
            var session = new VoBLEPCMBridgeSession(duplex, input, output);
            session.receiveOnly = receiveOnly;
            return session;
        } catch (IOException | RuntimeException error) {
            try { duplex.close(); } catch (IOException ignored) {}
            throw error;
        }
    }

    static VoBLEPCMBridgeSession wrap(Duplex duplex) throws IOException {
        return new VoBLEPCMBridgeSession(duplex, duplex.input(), duplex.output());
    }

    public static Connector socketConnector() {
        return socketConnector(false);
    }

    static Connector verifiedConnector() { return socketConnector(false,3500); }

    public static Connector socketConnector(boolean early) { return socketConnector(early,0); }

    private static Connector socketConnector(boolean early,int readTimeout) {
        return endpoint -> {
            Socket socket = new Socket();
            socket.connect(endpoint, early ? 400 : 2_000);
            socket.setTcpNoDelay(true);
            socket.setKeepAlive(true);
            try {
                socket.setSendBufferSize(4096);
                socket.setReceiveBufferSize(4096);
            } catch (IOException ignored) { }
            // Incoming call answer overlaps with Telecom MODE_RINGTONE -> MODE_IN_CALL ->
            // MODE_CALL_REDIRECT and virtual headset attach on Android 13-15 (1.3-2.2s);
            // 1.2s caused premature SocketTimeoutException -> Connection reset cascades.
            socket.setSoTimeout(early ? 400 : 3_500);
            return new Duplex() {
                @Override public InputStream input() throws IOException { return socket.getInputStream(); }
                @Override public OutputStream output() throws IOException { return socket.getOutputStream(); }
                @Override public void handshakeComplete() throws IOException { socket.setSoTimeout(readTimeout); }
                @Override public void close() throws IOException { socket.close(); }
            };
        };
    }

    public boolean ready() { return ready; }
    public InputStream input() throws IOException {
        if (!ready) throw new IOException("Audio Bridge session is closed");
        return input;
    }
    public boolean receiveOnly() { return receiveOnly; }
    public OutputStream output() throws IOException {
        if (receiveOnly) throw new IOException("receive-only session forbids uplink");
        if (!ready) throw new IOException("Audio Bridge session is closed");
        return output;
    }

    @Override public void close() throws IOException {
        ready = false;
        duplex.close();
    }

    private static byte[] readExactly(InputStream input, int length) throws IOException {
        byte[] value = new byte[length];
        int offset = 0;
        while (offset < length) {
            int count = input.read(value, offset, length - offset);
            if (count < 0) throw new EOFException("Audio Bridge handshake incomplete");
            if (count > 0) offset += count;
        }
        return value;
    }
}
