package com.itamas.bridge;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

final class BridgeProtocol {
    static final int FRAME_BYTES = 320;
    private static final byte[] SCREEN_OUT = "ITAMASSO01\n".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] SCREEN_IN = "ITAMASSI01\n".getBytes(StandardCharsets.US_ASCII);
    static final byte[] CLIENT_HELLO = "ITAMASPCM1\n".getBytes(StandardCharsets.US_ASCII);
    static final byte[] INCOMING_HELLO = "ITAMASIN01\n".getBytes(StandardCharsets.US_ASCII);
    static final byte[] RECEIVE_ONLY_HELLO = "ITAMASRX01\n".getBytes(StandardCharsets.US_ASCII);
    static final byte[] PREWARM_HELLO = "ITAMASPW01\n".getBytes(StandardCharsets.US_ASCII);
    static final byte[] PREWARM_LIGHT_HELLO = "ITAMASPL01\n".getBytes(StandardCharsets.US_ASCII);
    static final byte[] PREWARM_STOP_HELLO = "ITAMASPS01\n".getBytes(StandardCharsets.US_ASCII);
    static final byte[] SERVER_READY = "ITAMASREADY".getBytes(StandardCharsets.US_ASCII);

    enum MediaMode { SCREEN_OUT, SCREEN_IN, FULL_DUPLEX, RECEIVE_ONLY, INCOMING_FULL_DUPLEX, PREWARM, PREWARM_LIGHT, PREWARM_STOP }

    private BridgeProtocol() {}

    /** A liveness probe connected and closed without speaking PCM. Not a failure. */
    static final class ProbeClosed extends IOException {
        ProbeClosed() { super("client closed before Audio Bridge handshake"); }
    }

    static void acceptHandshake(InputStream input, OutputStream output) throws IOException {
        acceptHandshake(input, output, () -> {});
    }

    interface AudioStartup { void start() throws IOException; }

    static void acceptHandshake(InputStream input, OutputStream output, AudioStartup startup) throws IOException {
        readHello(input);
        startup.start();
        writeReady(output);
    }

    /** Validate the client hello before creating AudioRecord/AudioTrack. */
    static void readHello(InputStream input) throws IOException {
        byte[] hello = new byte[CLIENT_HELLO.length];
        int offset = 0;
        while (offset < hello.length) {
            int count = input.read(hello, offset, hello.length - offset);
            if (count < 0) throw new ProbeClosed();
            if (count == 0) continue;
            offset += count;
        }
        if (!Arrays.equals(hello, CLIENT_HELLO)) {
            throw new IllegalArgumentException("invalid Audio Bridge handshake");
        }
    }

    /** Separate local-only receive path. Legacy handshake validation remains strict. */
    static boolean readMediaHello(InputStream input) throws IOException {
        return readMediaMode(input) == MediaMode.RECEIVE_ONLY;
    }

    static MediaMode readMediaMode(InputStream input) throws IOException {
        return readMediaMode(input, null);
    }

    static final class ProfileRequest {
        int profile;
        boolean test, reinforced;
        int muteMethod;
    }

    static MediaMode readMediaMode(InputStream input, ProfileRequest request) throws IOException {
        byte[] hello = new byte[CLIENT_HELLO.length];
        int offset = 0;
        while (offset < hello.length) {
            int count = input.read(hello, offset, hello.length - offset);
            if (count < 0) throw new ProbeClosed();
            if (count == 0) continue;
            offset += count;
        }
        String header = new String(hello, StandardCharsets.US_ASCII);
        if (request != null && header.matches("ITAMAS[XVI][0-5][0-9]{2}\n")) {
            int value = Integer.parseInt(header.substring(8, 10));
            if (value < 1 || value > 73) throw new IOException("Unknown audio profile");
            int options=header.charAt(7)-'0';
            request.reinforced = (options&1)!=0;
            request.muteMethod = options>>1;
            request.profile = value;
            request.test = header.charAt(6) == 'X';
            return header.charAt(6) == 'I' ? MediaMode.INCOMING_FULL_DUPLEX : MediaMode.FULL_DUPLEX;
        }
        if (Arrays.equals(hello, SCREEN_IN)) return MediaMode.SCREEN_IN;
        if (Arrays.equals(hello, SCREEN_OUT)) return MediaMode.SCREEN_OUT;
        if (Arrays.equals(hello, CLIENT_HELLO)) return MediaMode.FULL_DUPLEX;
        if (Arrays.equals(hello, INCOMING_HELLO)) return MediaMode.INCOMING_FULL_DUPLEX;
        if (Arrays.equals(hello, RECEIVE_ONLY_HELLO)) return MediaMode.RECEIVE_ONLY;
        if (Arrays.equals(hello, PREWARM_HELLO)) return MediaMode.PREWARM;
        if (Arrays.equals(hello, PREWARM_LIGHT_HELLO)) return MediaMode.PREWARM_LIGHT;
        if (Arrays.equals(hello, PREWARM_STOP_HELLO)) return MediaMode.PREWARM_STOP;
        throw new IllegalArgumentException("invalid Audio Bridge handshake");
    }

    static void writeReady(OutputStream output) throws IOException {
        output.write(SERVER_READY);
        output.flush();
    }
}
