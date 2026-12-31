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
    private static final byte[] INJECT_OUT = "ITAMASJO01\n".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] INJECT_IN = "ITAMASJI01\n".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] SCREEN_OUT = "ITAMASSO01\n".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] SCREEN_IN = "ITAMASSI01\n".getBytes(StandardCharsets.US_ASCII);
    private static volatile int screeningMask;
    public static void setAutomaticRoutes(int mask) { screeningMask = mask & 23; }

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
        return openWithMask(endpoint, connector, receiveOnly, incomingCall, screeningMask);
    }

    public static VoBLEPCMBridgeSession testLine(int mode) throws IOException {
        if (mode != 4 && mode != 5 && mode != 6 && mode != 7) throw new IOException("Invalid mode");
        return openWithMask(new InetSocketAddress("127.0.0.1",17580), socketConnector(), false, false, mode == 7 ? 32 : mode == 6 ? 8 : mode == 4 ? 2 : 0);
    }

    private static VoBLEPCMBridgeSession openWithMask(InetSocketAddress endpoint, Connector connector,
            boolean receiveOnly, boolean incomingCall, int screeningMask) throws IOException {
        if (endpoint == null || connector == null) throw new IOException("Audio Bridge endpoint is unavailable");
        Duplex duplex = connector.connect(endpoint);
        try {
            InputStream input = duplex.input();
            OutputStream output = duplex.output();
            boolean alternate = (screeningMask & (incomingCall ? 1 : 2)) != 0 && endpoint.getAddress() != null && endpoint.getAddress().isLoopbackAddress();
            boolean inject = (screeningMask & 4)!=0 && endpoint.getAddress()!=null && endpoint.getAddress().isLoopbackAddress();
            boolean samsung = (screeningMask & 16)!=0 && endpoint.getAddress()!=null && endpoint.getAddress().isLoopbackAddress();
            output.write(receiveOnly ? RX_HELLO :
                    screeningMask==32 ? "ITAMASKT01\n".getBytes(StandardCharsets.US_ASCII) :
                    samsung ? (incomingCall ? "ITAMASKI01\n" : "ITAMASKO01\n").getBytes(StandardCharsets.US_ASCII) :
                    screeningMask==8 ? "ITAMASJT01\n".getBytes(StandardCharsets.US_ASCII) : inject ? (incomingCall ? INJECT_IN : INJECT_OUT) : alternate ? (incomingCall ? SCREEN_IN : SCREEN_OUT)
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

    public static Connector socketConnector() {
        return socketConnector(false);
    }

    public static Connector socketConnector(boolean early) {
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
                @Override public void handshakeComplete() throws IOException { socket.setSoTimeout(0); }
                @Override public void close() throws IOException { socket.close(); }
            };
        };
    }

    static VoBLEPCMBridgeSession wrap(Duplex d)throws IOException{
        return new VoBLEPCMBridgeSession(d,d.input(),d.output());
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
