package com.itamas.bridge;

import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.os.Build;
import android.os.Process;
import android.os.SystemClock;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.util.Arrays;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.atomic.AtomicBoolean;

public final class PhoneAudioBridge {
    enum PlaybackRoute {
        SAMSUNG_TAG,
        PSTN_REDIRECTION,
        TELEPHONY_DEVICE,
        UNSUPPORTED
    }

    private static final CallChipset CHIP = CallChipset.detect(Build.MANUFACTURER, Build.HARDWARE,
            Build.BOARD, Build.VERSION.SDK_INT >= 31 ? Build.SOC_MODEL : "");
    // Automatically enabled on Android 13+ devices where CALL_REDIRECT_PSTN produces sustained
    // digital-zero RX across all format/mode recovery stages, routing straight to Direct Telephony.
    private static volatile boolean pstnRedirectSilentFallback;
    private static final int SAMPLE_RATE = 8000;
    private static final int CHANNEL_IN = AudioFormat.CHANNEL_IN_MONO;
    private static final int CHANNEL_OUT = AudioFormat.CHANNEL_OUT_MONO;
    private static final int ENCODING = AudioFormat.ENCODING_PCM_16BIT;
    private static final int ROUTE_VERIFY_TIMEOUT_MS = 2000;
    private static final int ENDPOINT_START_TIMEOUT_MS = 500;

    private PhoneAudioBridge() {}

    public static void main(String[] argv) {
        if (directAudioEnabled()) {
            // AudioManager's redirection clients need a live main looper for mode changes.
            // app_process may already have prepared it on some Android builds.
            // Preparing it twice throws before the listener can start.
            if (android.os.Looper.myLooper() == null) {
                if (android.os.Looper.getMainLooper() == null) android.os.Looper.prepareMainLooper();
                else android.os.Looper.prepare();
            }
            try { PstnAudioEndpoints.prepareShellManager(); }
            catch (Exception | LinkageError error) {
                emit(0, "direct_audio_context_unavailable", Map.of("error_class", error.getClass().getName(),
                        "error_message", safeMessage(error)));
            }
            prepareLegacyShellContext();
            PersistentBridgeRoute.Profile savedRoute = PersistentBridgeRoute.load();
            if (savedRoute.directTelephony()) {
                pstnRedirectSilentFallback = true;
                cachedLegacySpec = new int[] {
                        3, savedRoute.legacyRxRate(), savedRoute.legacyRxChannels(),
                        savedRoute.legacyRxBind() ? 1 : 0};
            }
            if (!savedRoute.isDefault()) {
                emit(0, "persistent_route_loaded", Map.of("result", savedRoute.summary()));
            }
            new Thread(() -> runBridge(argv), "itamas-direct-pcm").start();
            android.os.Looper.loop();
        } else runBridge(argv);
    }

    private static boolean directAudioEnabled() {
        return "1".equals(System.getenv("ITAMAS_DIRECT_AUDIO"));
    }

    private static void runBridge(String[] argv) {
        long started = SystemClock.elapsedRealtime();
        BridgeStats stats = new BridgeStats();
        try {
            BridgeArguments arguments = BridgeArguments.parse(argv);
            serve(arguments, started, stats);
        } catch (Throwable error) {
            emit(started, "bridge_error", Map.of(
                "error_class", error.getClass().getName(),
                "error_message", safeMessage(error),
                "result", "error"));
            java.io.StringWriter trace = new java.io.StringWriter();
            error.printStackTrace(new java.io.PrintWriter(trace));
            System.err.println(trace.toString().replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
            System.exit(2);
        }
    }

    static int captureSource() {
        return 3;
    }

    static int playbackUsage() {
        return AudioAttributes.USAGE_VOICE_COMMUNICATION;
    }

    static String[] playbackTags() {
        return new String[] {"VOICE_TX"};
    }

    static PlaybackRoute playbackRoute(
            boolean samsungTagAvailable, boolean telephonyDeviceAvailable) {
        if (samsungTagAvailable) return PlaybackRoute.SAMSUNG_TAG;
        if (telephonyDeviceAvailable) return PlaybackRoute.TELEPHONY_DEVICE;
        return PlaybackRoute.UNSUPPORTED;
    }

    static long listenerRetryDelayMillis(int consecutiveFailures) {
        int boundedFailures = Math.max(1, Math.min(consecutiveFailures, 20));
        return Math.min(5000L, boundedFailures * 250L);
    }

    static boolean voiceTxRouteTimedOut(
            boolean routeVerified, long firstPlaybackAt, long now) {
        return !routeVerified
            && firstPlaybackAt != 0
            && now - firstPlaybackAt >= ROUTE_VERIFY_TIMEOUT_MS;
    }

    private static boolean awaitRecording(AudioRecord recorder, long timeoutMillis)
            throws InterruptedException {
        long deadline = SystemClock.elapsedRealtime() + timeoutMillis;
        do {
            if (recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) return true;
            Thread.sleep(3);
        } while (SystemClock.elapsedRealtime() < deadline);
        return recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING;
    }

    private static boolean awaitPlaying(AudioTrack track, long timeoutMillis)
            throws InterruptedException {
        long deadline = SystemClock.elapsedRealtime() + timeoutMillis;
        do {
            if (track.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) return true;
            Thread.sleep(3);
        } while (SystemClock.elapsedRealtime() < deadline);
        return track.getPlayState() == AudioTrack.PLAYSTATE_PLAYING;
    }

    // Narrow workaround for the reported HONOR Android 16 framework audit NPE.
    // Always try the ordinary API first. Do not change native capture construction.
    private static final int AUDIT_BYPASS_SOURCE_ID = 5;
    private static volatile Field recordSourceField;
    private static volatile boolean recordSourceFieldResolved;
    private static final java.util.concurrent.atomic.AtomicBoolean auditBypassReported =
            new java.util.concurrent.atomic.AtomicBoolean();

    private static Field resolveRecordSourceField() {
        if (recordSourceFieldResolved) return recordSourceField;
        synchronized (PhoneAudioBridge.class) {
            if (!recordSourceFieldResolved) {
                try {
                    Field field = AudioRecord.class.getDeclaredField("mRecordSource");
                    field.setAccessible(true);
                    recordSourceField = field;
                } catch (ReflectiveOperationException | RuntimeException ignored) {
                    recordSourceField = null;
                }
                recordSourceFieldResolved = true;
            }
        }
        return recordSourceField;
    }

    static boolean matchesCaptureAuditFailure(NullPointerException error) {
        if (!"HONOR".equalsIgnoreCase(Build.MANUFACTURER) || Build.VERSION.SDK_INT != 36) return false;
        StackTraceElement[] frames = error.getStackTrace();
        // requireNonNull must throw directly into AudioRecord.startRecording.
        return frames.length >= 2
                && frames[0].getClassName().equals("java.util.Objects")
                && frames[0].getMethodName().equals("requireNonNull")
                && frames[1].getClassName().equals("android.media.AudioRecord")
                && frames[1].getMethodName().equals("startRecording");
    }

    static void startRecordingCompat(AudioRecord recorder, long started) {
        NullPointerException originalFailure;
        try {
            recorder.startRecording();
            return;
        } catch (NullPointerException error) {
            if (!matchesCaptureAuditFailure(error)
                    || recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) throw error;
            originalFailure = error;
        }
        Field field = resolveRecordSourceField();
        if (field == null) throw originalFailure;
        int original;
        try {
            original = field.getInt(recorder);
            field.setInt(recorder, AUDIT_BYPASS_SOURCE_ID);
        } catch (ReflectiveOperationException | RuntimeException error) {
            originalFailure.addSuppressed(error);
            throw originalFailure;
        }
        Throwable startupFailure = null;
        try {
            recorder.startRecording();
        } catch (RuntimeException | Error error) {
            startupFailure = error;
            throw error;
        } finally {
            try {
                field.setInt(recorder, original);
            } catch (ReflectiveOperationException | RuntimeException error) {
                // Never report READY with a mutated source. The caller's endpoint lease
                // stops/releases capture on failure, preserving the initial exception.
                if (startupFailure != null) startupFailure.addSuppressed(error);
                else throw new IllegalStateException("capture source restore failed", error);
            }
        }
        if (recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING
                && auditBypassReported.compareAndSet(false, true)) {
            Map<String, Object> fields = new LinkedHashMap<>();
            fields.put("builder", Build.MANUFACTURER + "/" + Build.DEVICE);
            fields.put("capture_source_id", original);
            fields.put("bypass_source_id", AUDIT_BYPASS_SOURCE_ID);
            fields.put("result", "ok");
            emit(started, "capture_audit_bypass", fields);
        }
    }

    private static void serve(BridgeArguments arguments, long started, BridgeStats stats) {
        BridgeSessionGate gate = new BridgeSessionGate();
        int consecutiveFailures = 0;
        while (true) {
            try {
                InetAddress address = resolveListenAddress(arguments);
                try (ServerSocket server = new ServerSocket()) {
                    server.setReuseAddress(true);
                    server.bind(new InetSocketAddress(address, arguments.listenPort()), 4);
                    consecutiveFailures = 0;
                    emit(started, "bridge_listening", Map.of(
                        "listen_host", address.getHostAddress(),
                        "listen_interface", arguments.listenInterface() == null ? "explicit" : arguments.listenInterface(),
                        "listen_port", arguments.listenPort(),
                        "model", Build.MODEL,
                        "sample_rate", SAMPLE_RATE,
                        "frame_bytes", BridgeProtocol.FRAME_BYTES,
                        "result", "ok"));
                    emit(started, "audio_capabilities", AudioCapabilityProbe.inspect());
                    while (!server.isClosed()) {
                        Socket client = server.accept();
                        try { client.setTcpNoDelay(true); } catch (IOException ignored) { }
                        final ServerSocket activeServer = server;
                        Thread session = new Thread(() -> {
                            handleClient(client, started, stats, gate, activeServer);
                        }, "itamas-phone-audio-session");
                        session.start();
                    }
                }
            } catch (IOException error) {
                consecutiveFailures++;
                long retryDelay = listenerRetryDelayMillis(consecutiveFailures);
                emit(started, "listener_restarting", Map.of(
                    "attempt", consecutiveFailures,
                    "error_class", error.getClass().getName(),
                    "error_message", safeMessage(error),
                    "retry_delay_ms", retryDelay,
                    "result", "retrying"));
                SystemClock.sleep(retryDelay);
            }
        }
    }

    private static InetAddress resolveListenAddress(BridgeArguments arguments) throws IOException {
        if (arguments.listenHost() != null) return InetAddress.getByName(arguments.listenHost());
        NetworkInterface network = NetworkInterface.getByName(arguments.listenInterface());
        if (network == null || !network.isUp() || network.isLoopback()) {
            throw new IOException("AVF interface unavailable: " + arguments.listenInterface());
        }
        Enumeration<InetAddress> addresses = network.getInetAddresses();
        while (addresses.hasMoreElements()) {
            InetAddress address = addresses.nextElement();
            if (address.getAddress().length == 4 && address.isSiteLocalAddress()) return address;
        }
        throw new IOException("AVF private IPv4 unavailable: " + arguments.listenInterface());
    }

    // The remote call owner keeps its original volume snapshot until call teardown.
    // These are additive: never undo the baseline hardware isolation between attempts.
    private static boolean applyMuteMethod(int method, boolean starting) {
        if(method==0)return true;
        try {
            android.content.Context ctx=PstnAudioEndpoints.shellContextBestEffort();
            if(ctx==null)ctx=legacyShellContext;
            AudioManager audio=ctx==null?null:ctx.getSystemService(AudioManager.class);
            if(audio==null)return false;
            int stream=AudioManager.STREAM_VOICE_CALL;
            if(method==2 && starting) {
                try { audio.setStreamVolume(stream,0,0); }
                finally { audio.adjustStreamVolume(stream,AudioManager.ADJUST_MUTE,0); }
            } else if(starting || !audio.isStreamMute(stream)) {
                audio.adjustStreamVolume(stream,AudioManager.ADJUST_MUTE,0);
            }
            return audio.isStreamMute(stream) || (method==2 && audio.getStreamVolume(stream)==0);
        } catch(RuntimeException | LinkageError unavailable){return false;}
    }

    private static boolean voiceOutputQuiet() {
        try {
            android.content.Context ctx = PstnAudioEndpoints.shellContextBestEffort();
            if (ctx == null) ctx = legacyShellContext;
            AudioManager audio = ctx == null ? null : ctx.getSystemService(AudioManager.class);
            return audio != null && (audio.isStreamMute(AudioManager.STREAM_VOICE_CALL)
                    || audio.getStreamVolume(AudioManager.STREAM_VOICE_CALL) == 0);
        } catch (RuntimeException | LinkageError unavailable) { return false; }
    }

    private static void requireIsolatedHandset() throws IOException {
        HandsetPatchProbe probe = HandsetPatchProbe.create();
        int mask = probe == null ? HandsetPatchProbe.UNKNOWN : probe.read();
        if (!HandsetPatchProbe.permitsForwarding(mask) || !voiceOutputQuiet())
            throw new IOException("Handset isolation unavailable: " + HandsetPatchProbe.label(mask));
    }

    private static void handleClient(Socket client, long started, BridgeStats stats,
            BridgeSessionGate gate, ServerSocket server) {
        boolean probe = false;
        boolean gateAcquired = false;
        try (client) {
            client.setKeepAlive(true);
            client.setTcpNoDelay(true);
            client.setSoTimeout(1_000);
            // Validate the hello BEFORE touching BridgeSessionGate or audio endpoints.
            // Bare TCP liveness probes & PREWARM commands must NEVER evict an active call!
            BridgeProtocol.ProfileRequest request = new BridgeProtocol.ProfileRequest();
            BridgeProtocol.MediaMode mediaMode = BridgeProtocol.readMediaMode(client.getInputStream(), request);
            if (request.profile != 0) {
                if (!client.getInetAddress().isLoopbackAddress()) throw new IOException("Local profiles only");
                stats = new BridgeStats();
                stats.calibration = request.test;
                stats.reinforced = request.reinforced;
                stats.muteMethod=request.muteMethod;
                stats.requestedProfile = request.profile;
                if (Build.VERSION.SDK_INT < 33 || !directAudioEnabled())
                    throw new IOException("Calibration unavailable");
            }
            if (mediaMode == BridgeProtocol.MediaMode.PREWARM) {
                probe = true;
                BridgeProtocol.writeReady(client.getOutputStream());
                prewarmAndroid11ForegroundAsync();
                return;
            }
            if (mediaMode == BridgeProtocol.MediaMode.PREWARM_LIGHT) {
                probe = true;
                BridgeProtocol.writeReady(client.getOutputStream());
                prewarmAndroid11LightAsync();
                return;
            }
            if (mediaMode == BridgeProtocol.MediaMode.PREWARM_STOP) {
                probe = true;
                BridgeProtocol.writeReady(client.getOutputStream());
                scheduleStopAndroid11ForegroundAsync(0L);
                return;
            }
            if (!gate.tryAcquire(client)) {
                // Real audio session requested while an earlier session still holds the gate:
                // immediately evict any lingering/zombie previous session!
                emit(started, "evicting_previous_session", statsFields(stats.snapshot()));
                gate.evictCurrent();
                if (!gate.awaitAcquire(client, 1_200L)) {
                    stats.recordRejectedClient();
                    emit(started, "client_rejected_hal_wedged", statsFields(stats.snapshot()));
                    try { if (server != null) server.close(); } catch (IOException ignored) { }
                    // Old session is deadlocked inside vendor native HAL; exit so supervisor
                    // immediately respawns a clean, unwedged PhoneAudioBridge.
                    System.exit(2);
                    return;
                }
            }
            gateAcquired = true;
            if (mediaMode == BridgeProtocol.MediaMode.RECEIVE_ONLY) streamEarlyAudio(client, started, stats, gate);
            else streamCallAudio(client, started, stats, mediaMode == BridgeProtocol.MediaMode.INCOMING_FULL_DUPLEX
                    || mediaMode == BridgeProtocol.MediaMode.SCREEN_IN, gate,
                    mediaMode == BridgeProtocol.MediaMode.SCREEN_IN || mediaMode == BridgeProtocol.MediaMode.SCREEN_OUT);
        } catch (BridgeProtocol.ProbeClosed closed) {
            probe = true;
        } catch (Throwable error) {
            emit(started, "session_error", error instanceof AudioStartupFailure failure
                ? failure.diagnosticFields() : Map.of(
                "error_class", error.getClass().getName(),
                "error_message", safeMessage(error),
                "result", "error"));
        } finally {
            if (gateAcquired) gate.release(client);
            if (!probe) emit(started, "client_closed", statsFields(stats.snapshot()));
        }
    }

    private static void streamEarlyAudio(Socket client, long started, BridgeStats stats, BridgeSessionGate gate) throws Exception {
        // NEVER enter MODE_CALL_REDIRECT during outgoing STATE_DIALING early media!
        // On Android 13-15 MediaTek/VoLTE HALs, switching AudioManager into MODE_CALL_REDIRECT
        // before Telecom reaches STATE_ACTIVE wedges the modem downlink capture tap (rx_peak=0
        // after answer even though uplink works). Use passive TYPE_TELEPHONY capture during
        // dialing so Telecom stays in clean MODE_IN_CALL until answer — identical to incoming calls.
        String phase="select_capture_route";
        try {
            if (Build.VERSION.SDK_INT < 33 && !Redmi9PCMProfile.matches(Build.MANUFACTURER, Build.DEVICE, Build.HARDWARE)) {
                throw new IllegalStateException("Early media skipped on Android < 13");
            }
            AudioDeviceInfo rx=findTelephonyDevice(true);
            if(rx==null || !TelephonyDownlinkProfile.supports(rx.getSampleRates(),rx.getChannelCounts(),rx.getEncodings()))
                throw new IllegalStateException("Telephony Rx unavailable");
            phase="create_capture";
            int buffer=AudioRecord.getMinBufferSize(SAMPLE_RATE,CHANNEL_IN,ENCODING);
            if(buffer<=0) throw new IllegalStateException("invalid capture buffer");
            AudioRecord recorder=new AudioRecord(captureSource(),SAMPLE_RATE,CHANNEL_IN,ENCODING,Math.max(buffer,BridgeProtocol.FRAME_BYTES*10));
            Object lifecycle=new Object();
            AtomicBoolean running=new AtomicBoolean(true);
            Runnable stop=() -> {
                if(!running.compareAndSet(true,false)) return;
                try { client.close(); } catch(IOException ignored) {}
                synchronized(lifecycle) {
                    try { if(recorder.getRecordingState()==AudioRecord.RECORDSTATE_RECORDING) recorder.stop(); }
                    catch(RuntimeException ignored) {}
                }
            };
            try (AudioEndpointLease capture = new AudioEndpointLease(() -> {
                    synchronized(lifecycle) { if(recorder.getRecordingState()==AudioRecord.RECORDSTATE_RECORDING) recorder.stop(); }
                }, () -> { synchronized(lifecycle) { recorder.release(); } })) {
                try {
                phase="bind_capture_route";
                if(!recorder.setPreferredDevice(rx)) throw new IllegalStateException("Telephony Rx rejected");
                phase="validate_capture";
                if(recorder.getState()!=AudioRecord.STATE_INITIALIZED) throw new IllegalStateException("capture unavailable");
                phase="start_capture";
                startRecordingCompat(recorder,started);
                phase="verify_capture";
                if(!awaitRecording(recorder,ENDPOINT_START_TIMEOUT_MS)) throw new IOException("capture not recording");
                phase="send_ready";
                requireIsolatedHandset();
                BridgeProtocol.writeReady(client.getOutputStream());
                stats.resetAudio();
                emit(started,"audio_profile",Map.of("profile","telephony_downlink","direction","recvonly","capture_rate",8000,"capture_source","voice_downlink"));
                emit(started,"client_ready",Map.of("result","receive_only_capture","route_verified",false));
                client.setSoTimeout(0);
                Thread disconnect=new Thread(() -> {
                    try { client.getInputStream().read(); } catch(IOException ignored) {}
                    finally { stop.run(); }
                },"itamas-early-disconnect");
                disconnect.setDaemon(true); disconnect.start();
                if (gate != null) gate.registerEvictAction(client, stop);
                Thread reporter=new Thread(() -> reportStats(started,stats,running,stop),"itamas-early-stats");
                reporter.setDaemon(true); reporter.start();
                try { captureDownlink(recorder,true,client,stats,running,stop,true); }
                finally { stop.run(); reporter.interrupt(); }
                } finally { stop.run(); }
            }
        } catch (Exception | LinkageError error) { throw new AudioStartupFailure(phase,error); }
    }

    // IDs 1–7 retain the original stored preferences. 8–19 are mixed
    // RX/TX rates, 20–37 repeat the matrix with explicit Telephony RX.
    private static int monoProfile(int id) {
        return id<=37 ? id : id<=43 ? id-37 : id-36;
    }
    private static int baseProfile(int profile) {
        profile=monoProfile(profile);
        if (profile < 20) return profile;
        return profile <= 25 ? profile - 19 : profile - 18;
    }

    private static boolean screeningProfile(int profile) {
        int base = baseProfile(profile);
        return (base >= 4 && base <= 6) || base >= 14;
    }

    private static void streamCallAudio(Socket client, long started, BridgeStats stats, boolean incomingCall, BridgeSessionGate gate, boolean screening)
            throws Exception {
        // Prefer Android 13+ PSTN call audio redirection (iTell method) first so
        // AudioPolicyManager decouples the local speaker/earpiece in MODE_CALL_REDIRECT
        // while delivering full-volume downlink. Fall back to VOICE_DOWNLINK if unsupported.
        int requested = stats.requestedProfile;
        if (requested > 0 && requested != 7) {
            PstnAudioEndpoints.probeFields();
            // Only retry pre-READY failures. The previous call or ringback
            // session may still be releasing the vendor audio endpoints.
            for (int attempt=0; attempt < (stats.calibration ? 1 : 3); attempt++) {
                if (client.isClosed() || client.isInputShutdown() || client.isOutputShutdown()) return;
                if (attempt>0) Thread.sleep(100L*attempt);
                emit(started, "verified_route_open", Map.of("profile",requested,"attempt",attempt+1));
                if (streamRedirectedAudio(client, started, stats, false, incomingCall, gate, screeningProfile(requested))) return;
            }
            throw new IOException("Requested call audio profile unavailable");
        }
        if (requested == 7 && !CHIP.samsung && findTelephonyDeviceBestEffort(false) == null)
            throw new IOException("Direct Telephony output unavailable");
        boolean pstnAttempted = requested == 7;
        if (Build.VERSION.SDK_INT >= 33 && directAudioEnabled() && requested == 0 && !pstnRedirectSilentFallback) {
            Map<String, Object> probe = PstnAudioEndpoints.probeFields();
            emit(started, "pstn_probe", probe);
            pstnAttempted = true;
            if (streamRedirectedAudio(client, started, stats, false, incomingCall, gate, screening)) return;
            // Retry PSTN redirection up to 4 times when the device supports it:
            // carrier/VoLTE transitions or early-media teardown can briefly delay mode readiness,
            // and falling back to legacy VOICE_DOWNLINK on Android 13+ produces silent downlink.
            if (!"no".equals(probe.get("pstn_interceptable")) && !"unsupported".equals(probe.get("pstn_interceptable"))) {
                // Spend the first existing retry on the other supported mode, without a timer.
                boolean canSwitch = PstnAudioEndpoints.supportsAlternate();
                long[] retryDelays = {canSwitch ? 0L : 60L, 120L, 200L, 300L};
                for (long delayMs : retryDelays) {
                    if (client.isClosed() || client.isInputShutdown() || client.isOutputShutdown()) {
                        return;
                    }
                    if (canSwitch) screening = !screening;
                    try { if (delayMs > 0) Thread.sleep(delayMs); }
                    catch (InterruptedException interrupted) {
                        Thread.currentThread().interrupt();
                        throw interrupted;
                    }
                    if (client.isClosed() || client.isInputShutdown() || client.isOutputShutdown()) {
                        return;
                    }
                    emit(started, "pstn_retry", PstnAudioEndpoints.probeFields());
                    if (streamRedirectedAudio(client, started, stats, false, incomingCall, gate, screening)) return;
                }
            }
        }
        // Only the synchronous handshake callback mutates this phase holder.
        String[] phase = {"buffer_sizes"};
        try {
            stats.resetAudio();
            emit(started, "audio_initializing", Map.of("result", "starting"));
            boolean redmi9 = Redmi9PCMProfile.matches(Build.MANUFACTURER, Build.DEVICE, Build.HARDWARE);
            boolean directTelephonyFallback = Build.VERSION.SDK_INT >= 33 && (requested == 7 || pstnRedirectSilentFallback);
            boolean legacyAdaptive = (Build.VERSION.SDK_INT < 33 || directTelephonyFallback) && !redmi9;
            if (directTelephonyFallback) {
                PstnAudioEndpoints.releaseRedirectModeNow();
            }

            phase[0] = "create_attributes";
            AudioAttributes.Builder attributeBuilder = new AudioAttributes.Builder()
                .setUsage(playbackUsage())
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH);
            phase[0] = "select_uplink_route";
            boolean samsungTagAvailable = CHIP.samsung && tryAddSamsungVoiceTxTag(attributeBuilder);
            AudioDeviceInfo telephonyTx = samsungTagAvailable ? null : findTelephonyTxDevice();
            PlaybackRoute playbackRoute = playbackRoute(
                samsungTagAvailable, telephonyTx != null);
            if (playbackRoute == PlaybackRoute.UNSUPPORTED) {
                throw new IllegalStateException(
                    "neither Samsung VOICE_TX nor Android Telephony Tx is available");
            }
            AudioDeviceInfo telephonyRx = (redmi9 || legacyAdaptive) ? findTelephonyDeviceBestEffort(true) : null;

            final AudioRecord recorder;
            final int recordBufferSize;
            final int captureRate;
            final int captureChannels;
            final boolean captureBindRx;
            final String captureSourceName;
            final boolean captureAlreadyStarted;

            if (legacyAdaptive) {
                phase[0] = "verify_capture";
                LegacyCaptureHandle cap = openLegacyCapture(telephonyRx, telephonyTx, started);
                recorder = cap.recorder;
                recordBufferSize = cap.bufferBytes;
                captureRate = cap.sampleRate;
                captureChannels = cap.channelCount;
                captureBindRx = cap.boundToTelephonyRx;
                captureSourceName = cap.sourceName();
                captureAlreadyStarted = true;
            } else {
                phase[0] = "buffer_sizes";
                recordBufferSize = AudioRecord.getMinBufferSize(SAMPLE_RATE, CHANNEL_IN, ENCODING);
                if (recordBufferSize <= 0) {
                    throw new IllegalStateException("invalid Android audio buffer sizes");
                }
                phase[0] = "create_capture";
                recorder = new AudioRecord(
                    captureSource(), SAMPLE_RATE, CHANNEL_IN, ENCODING,
                    Math.max(recordBufferSize, BridgeProtocol.FRAME_BYTES * 10));
                captureRate = SAMPLE_RATE;
                captureChannels = 1;
                captureBindRx = false;
                captureSourceName = "voice_downlink";
                captureAlreadyStarted = false;
            }

            try (AudioEndpointLease capture = new AudioEndpointLease(() -> {
                    if (recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) recorder.stop();
                }, recorder::release)) {
                if (redmi9) {
                    phase[0] = "select_capture_route";
                    if (telephonyRx == null || !Redmi9PCMProfile.supports(
                            telephonyRx.getSampleRates(), telephonyRx.getChannelCounts(), telephonyRx.getEncodings(), 8000, 1)) {
                        throw new IllegalStateException("Redmi 9 Telephony Rx 8k mono PCM16 unavailable");
                    }
                    phase[0] = "bind_capture_route";
                    if (!recorder.setPreferredDevice(telephonyRx)) throw new IllegalStateException("Telephony Rx route rejected");
                }

                phase[0] = "select_playback_format";
                LegacyPlaybackFormat playbackFmt;
                if (directTelephonyFallback && telephonyTx != null) {
                    CallChipset.Format nativeTx = CHIP.recoveryTx(
                            telephonyTx.getSampleRates(), telephonyTx.getChannelCounts(), telephonyTx.getEncodings());
                    playbackFmt = nativeTx != null
                            ? new LegacyPlaybackFormat(nativeTx.rate(), nativeTx.channels())
                            : selectLegacyPlaybackFormat(telephonyTx, false);
                } else {
                    playbackFmt = (redmi9 || legacyAdaptive || telephonyTx != null)
                            ? selectLegacyPlaybackFormat(telephonyTx, redmi9)
                            : new LegacyPlaybackFormat(SAMPLE_RATE, 1);
                }
                int playbackRate = playbackFmt.sampleRate;
                int playbackChannels = playbackFmt.channelCount;
                int playbackChannelMask = playbackFmt.channelMask();
                int playbackMult = Math.max(1, playbackRate / SAMPLE_RATE) * playbackChannels;
                int trackBufferSize = AudioTrack.getMinBufferSize(playbackRate, playbackChannelMask, ENCODING);
                if (trackBufferSize <= 0 && legacyAdaptive && (playbackRate != 48000 || playbackChannels != 2)) {
                    playbackFmt = new LegacyPlaybackFormat(48000, 2);
                    playbackRate = 48000;
                    playbackChannels = 2;
                    playbackChannelMask = AudioFormat.CHANNEL_OUT_STEREO;
                    playbackMult = 12;
                    trackBufferSize = AudioTrack.getMinBufferSize(playbackRate, playbackChannelMask, ENCODING);
                }
                if (trackBufferSize <= 0) throw new IllegalStateException("invalid playback format buffer");

                phase[0] = "create_playback";
                AudioAttributes builtAttributes = attributeBuilder.build();
                int desiredTrackBuffer = Math.max(trackBufferSize,
                        BridgeProtocol.FRAME_BYTES * Math.max(10, playbackMult * 4));
                AudioTrack track = legacyAdaptive
                        ? buildLegacyAudioTrack(builtAttributes, playbackFmt, desiredTrackBuffer, telephonyTx, playbackRoute)
                        : new AudioTrack.Builder()
                            .setAudioAttributes(builtAttributes)
                            .setAudioFormat(new AudioFormat.Builder()
                                .setEncoding(ENCODING)
                                .setSampleRate(playbackRate)
                                .setChannelMask(playbackChannelMask)
                                .build())
                            .setBufferSizeInBytes(desiredTrackBuffer)
                            .setTransferMode(AudioTrack.MODE_STREAM)
                            .build();
                try (AudioEndpointLease playback = new AudioEndpointLease(() -> {
                        if (track.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) track.stop();
                    }, track::release)) {
                    phase[0] = "bind_uplink_route";
                    if (!legacyAdaptive && playbackRoute == PlaybackRoute.TELEPHONY_DEVICE
                            && !track.setPreferredDevice(telephonyTx)) {
                        throw new IllegalStateException("Android Telephony Tx route was rejected");
                    }
                    phase[0] = "validate_capture";
                    if (recorder.getState() != AudioRecord.STATE_INITIALIZED) {
                        throw new IllegalStateException("VOICE_DOWNLINK AudioRecord initialization failed");
                    }
                    phase[0] = "validate_playback";
                    if (track.getState() != AudioTrack.STATE_INITIALIZED) {
                        throw new IllegalStateException("VOICE_TX AudioTrack initialization failed");
                    }
                    String profileLabel = redmi9 ? "redmi9_mtk_experimental"
                            : (directTelephonyFallback ? "direct_telephony_adaptive"
                            : (legacyAdaptive ? "legacy_api" + Build.VERSION.SDK_INT + "_" + captureSourceName : "standard"));
                    emit(started, "audio_initialized", Map.of(
                        "audio_session_id", recorder.getAudioSessionId(),
                        "capture_source", captureSourceName,
                        "playback_route", playbackRoute.name().toLowerCase(),
                        "record_buffer_bytes", recordBufferSize,
                        "track_buffer_bytes", trackBufferSize,
                        "result", "ok"));
                    emit(started, "audio_profile", Map.of("profile", profileLabel,
                        "wire_rate", SAMPLE_RATE, "capture_source", captureSourceName, "capture_rate", captureRate,
                        "capture_channels", captureChannels,
                        "playback_rate", playbackRate, "playback_channels", playbackChannels));

                    // The hello was validated before any audio endpoint was created.
                    // Start the real endpoints, then send READY; a successful TCP
                    // handshake alone is not evidence of usable call audio.
                    if (!captureAlreadyStarted) {
                        phase[0] = "start_capture";
                        startRecordingCompat(recorder, started);
                    }
                    phase[0] = "start_playback";
                    track.play();
                    if (!captureAlreadyStarted) {
                        phase[0] = "verify_capture";
                        if (!awaitRecording(recorder, ENDPOINT_START_TIMEOUT_MS)) {
                            throw new IOException("VOICE_DOWNLINK AudioRecord did not start");
                        }
                    }
                    phase[0] = "verify_playback";
                    if (!awaitPlaying(track, ENDPOINT_START_TIMEOUT_MS)) {
                        throw new IOException("VOICE_TX AudioTrack did not start");
                    }
                    phase[0] = "verify_local_routes";
                    CallRouteGuard.checkCapture(recorder);
                    CallRouteGuard.checkPlayback(track);
                    phase[0] = "send_ready";
                    if(!applyMuteMethod(stats.muteMethod,true))throw new IOException("Mute method unavailable");
                    PstnAudioEndpoints.zeroBuiltInVoiceOutputsCached();
                    requireIsolatedHandset();
                    BridgeProtocol.writeReady(client.getOutputStream());
                    emit(started, "client_ready", Map.of("result", "audio_initialized", "route_verified", false));
                    if (legacyAdaptive && Build.VERSION.SDK_INT == 30) {
                        scheduleStopAndroid11ForegroundAsync(180L);
                    }

                    phase[0] = "stream_audio";
                    AtomicBoolean running = new AtomicBoolean(true);
                    Runnable stop = () -> {
                        if (running.compareAndSet(true, false)) {
                            try {
                                client.close();
                            } catch (IOException ignored) {
                            }
                        }
                    };
                    final int finalCaptureRate = captureRate;
                    final int finalCaptureChannels = captureChannels;
                    final boolean finalDirectTelFallback = directTelephonyFallback;
                    final boolean finalCaptureBindRx = captureBindRx;
                    final int finalPlaybackRate = playbackRate;
                    final int finalPlaybackChannels = playbackChannels;
                    Thread downlink = new Thread(
                        () -> captureDownlink(recorder, redmi9, client, stats, running, stop,
                                false, true, null, false, finalCaptureRate, finalCaptureChannels,
                                false, finalDirectTelFallback, finalCaptureBindRx),
                        "itamas-phone-downlink");
                    Thread uplink = new Thread(
                        () -> playUplink(track, playbackRoute, redmi9, finalPlaybackRate, finalPlaybackChannels,
                                client, started, stats, running, stop, null),
                        "itamas-phone-uplink");
                    if (gate != null) gate.registerEvictAction(client, stop);
                    Thread reporter = new Thread(
                        () -> reportStats(started, stats, running, stop, track, null),
                        "itamas-phone-stats");
                    downlink.start();
                    uplink.start();
                    reporter.start();
                    downlink.join();
                    uplink.join();
                    running.set(false);
                    reporter.interrupt();
                    reporter.join();
                }
            }
        } catch (Exception | LinkageError error) {
            if (requested == 0 && Build.VERSION.SDK_INT >= 33 && pstnRedirectSilentFallback && !"send_ready".equals(phase[0])
                    && !"stream_audio".equals(phase[0])) {
                // Direct Telephony fallback failed to initialize on this device; clear latch & persisted route.
                pstnRedirectSilentFallback = false;
                cachedLegacySpec = null;
                PersistentBridgeRoute.clear();
            }
            if (Build.VERSION.SDK_INT >= 33 && directAudioEnabled() && !pstnAttempted && !"send_ready".equals(phase[0])
                    && !"stream_audio".equals(phase[0])) {
                Map<String, Object> evidence = new LinkedHashMap<>();
                evidence.put("attempted", "voice_downlink");
                evidence.put("next", "pstn_redirection");
                evidence.put("phase", phase[0]);
                evidence.put("error_class", error.getClass().getName());
                evidence.put("error_message", safeMessage(error));
                emit(started, "direct_audio_fallback", evidence);
                try {
                    if (streamRedirectedAudio(client, started, stats, false, incomingCall, gate, screening)) return;
                } catch (Exception | LinkageError fallbackError) {
                    error.addSuppressed(fallbackError);
                }
            }
            throw new AudioStartupFailure(phase[0], error);
        }
    }

    private static boolean streamRedirectedAudio(
            Socket client, long started, BridgeStats stats, boolean receiveOnly, boolean incomingCall, BridgeSessionGate gate, boolean screening)
            throws Exception {
        long openStartedMs = SystemClock.elapsedRealtime();
        PstnAudioEndpoints opened = null;
        String phase = "open_pstn_endpoints";
        PersistentBridgeRoute.Profile savedProfile = receiveOnly ? PersistentBridgeRoute.DEFAULT : PersistentBridgeRoute.current();
        boolean openedWithExplicitRx = false;
        try {
            if (stats.requestedProfile != 0) {
                int base = baseProfile(stats.requestedProfile);
                int[] rates = {8000, 16000, 48000};
                int pair = (base - 8) % 6;
                int rxIndex = base <= 6 ? (base - 1) % 3 : pair / 2;
                int txIndex = base <= 6 ? rxIndex : (rxIndex + 1 + pair % 2) % 3;
                AudioDeviceInfo port = monoProfile(stats.requestedProfile) >= 20 ? findTelephonyDeviceBestEffort(true) : null;
                openedWithExplicitRx = port != null;
                if (monoProfile(stats.requestedProfile) >= 20 && port == null) throw new IOException("No Telephony RX");
                opened = PstnAudioEndpoints.open(false, incomingCall, screening,
                        rates[rxIndex], stats.requestedProfile>37 ? 2 : 1, rates[txIndex], 1, port);
                if (opened.targetMode() != (screening ? 4 : 5)
                        || opened.record.getChannelCount() != (stats.requestedProfile>37 ? 2 : 1)
                        || opened.downlinkRate() != rates[rxIndex] || opened.uplinkRate() != rates[txIndex])
                    throw new IOException("Audio profile changed by device");
            } else if (!receiveOnly && savedProfile.isCustomPstn()) {
                AudioDeviceInfo explicitPort = savedProfile.rxExplicit() ? findTelephonyDeviceBestEffort(true) : null;
                openedWithExplicitRx = explicitPort != null;
                try {
                    opened = PstnAudioEndpoints.open(
                            false, incomingCall, screening,
                            savedProfile.rxRate(), savedProfile.rxChannels(),
                            savedProfile.txRate(), savedProfile.txChannels(),
                            explicitPort);
                } catch (Exception | LinkageError customErr) {
                    PersistentBridgeRoute.clear();
                    openedWithExplicitRx = false;
                    opened = PstnAudioEndpoints.open(false, incomingCall, screening);
                }
            } else {
                opened = PstnAudioEndpoints.open(receiveOnly, incomingCall, screening);
            }
            phase = "start_capture";
            startRecordingCompat(opened.record, started);
            // Start playback in parallel with capture so AudioRecord & AudioTrack warm up simultaneously.
            if (!receiveOnly && opened.track != null) {
                phase = "start_playback";
                opened.track.play();
            }
            phase = "verify_capture";
            if (!awaitRecording(opened.record, ENDPOINT_START_TIMEOUT_MS))
                throw new IOException("PSTN capture did not enter recording state");
            if (!receiveOnly && opened.track != null) {
                phase = "verify_playback";
                if (!awaitPlaying(opened.track, ENDPOINT_START_TIMEOUT_MS))
                    throw new IOException("PSTN uplink did not enter playback state");
                phase = "verify_redirect";
                opened.requireRedirect();
                CallRouteGuard.checkCapture(opened.record);
                CallRouteGuard.checkPlayback(opened.track);
            }
        } catch (Exception | LinkageError unavailable) {
            if (opened != null) {
                try { opened.close(); }
                catch (RuntimeException cleanup) {
                    unavailable.addSuppressed(cleanup);
                    throw unavailable; // Do not allocate a fallback over endpoints that failed cleanup.
                }
            }
            if (unavailable instanceof InterruptedException) {
                Thread.currentThread().interrupt();
                throw unavailable;
            }
            Map<String, Object> evidence = new LinkedHashMap<>();
            evidence.put("attempted", "pstn_redirection");
            evidence.put("next", "legacy_telephony");
            evidence.putAll(PstnAudioEndpoints.probeFields());
            evidence.putAll(new AudioStartupFailure(phase, unavailable).diagnosticFields());
            emit(started, "direct_audio_fallback", evidence);
            return false;
        }
        // Fallback is only allowed before READY. Never splice two backends into a live stream.
        try (PstnAudioEndpoints endpoints = opened) {
            stats.resetAudio();
            Map<String, Object> profile = new LinkedHashMap<>();
            profile.put("profile", "direct_pstn_redirection");
            profile.put("call_direction", incomingCall ? "in" : "out");
            profile.put("wire_rate", SAMPLE_RATE);
            profile.put("capture_rate", endpoints.downlinkRate());
            profile.put("capture_channels", endpoints.downlinkChannels());
            profile.put("playback_rate", endpoints.uplinkRate());
            profile.put("playback_channels", endpoints.uplinkChannels());
            profile.put("pstn_interceptable", "yes");
            profile.put("audio_mode", endpoints.effectiveMode);
            profile.put("audio_mode_before", endpoints.initialMode);
            profile.put("mode_redirect", endpoints.modeRedirectApplied ? "yes" : "no");
            profile.put("mode_redirect_error", endpoints.modeRedirectError);
            profile.put("pstn_api", endpoints.apiKind);
            if(!applyMuteMethod(stats.muteMethod,true))throw new IOException("Mute method unavailable");
            endpoints.silenceLocalOutput();
            requireIsolatedHandset();
            BridgeProtocol.writeReady(client.getOutputStream());
            AtomicBoolean running = new AtomicBoolean(true);
            Thread modeGuard = null;
            if (!receiveOnly && endpoints.track != null) {
                modeGuard = new Thread(() -> {
                    try {
                        long first = endpoints.awaitFirstWrite();
                        if (!running.get()) return;
                        android.content.Context shellCtx = PstnAudioEndpoints.shellContextBestEffort();
                        AudioManager shellAm = shellCtx == null ? null : shellCtx.getSystemService(AudioManager.class);
                        if (shellAm == null) return;
                        // Wake the existing guard on route changes. Keep Binder callbacks nonblocking.
                        java.util.concurrent.Semaphore changes = endpoints.changes;
                        AudioManager.OnModeChangedListener listener = mode -> {
                            if (running.get() && mode != endpoints.targetMode() && changes.availablePermits() == 0) changes.release();
                        };
                        AudioManager.OnCommunicationDeviceChangedListener routeListener = device -> {
                            if (running.get() && changes.availablePermits() == 0) changes.release();
                        };
                        boolean registered = false, routeRegistered = false;
                        try {
                            try {
                                shellAm.addOnCommunicationDeviceChangedListener(Runnable::run, routeListener);
                                routeRegistered = true;
                            } catch (RuntimeException ignored) { }
                            try {
                                shellAm.addOnModeChangedListener(Runnable::run, listener);
                                registered = true;
                            } catch (RuntimeException ignored) { }
                            HandsetPatchProbe probe = HandsetPatchProbe.create();
                            int previous = Integer.MIN_VALUE, lastMode = -1;
                            long nextCheck = 750L;
                            while (running.get()) {
                                try {
                                    endpoints.requireRedirect();
                                    int mask = probe == null ? HandsetPatchProbe.UNKNOWN : probe.read();
                                    if (!running.get()) break;
                                    if (!HandsetPatchProbe.permitsForwarding(mask) || !applyMuteMethod(stats.muteMethod,false) || !voiceOutputQuiet()) {
                                        endpoints.silenceLocalOutput();
                                        emit(started,"handset_isolation_blocked",Map.of("result",HandsetPatchProbe.label(mask)));
                                        throw new IllegalStateException("Handset isolation lost");
                                    }
                                    nextCheck = stats.reinforced ? 100L : 350L;
                                    endpoints.silenceLocalOutput();
                                    int beforeRepair = endpoints.targetMode();
                                    endpoints.repairHandsetPath(mask);
                                    int mode = endpoints.targetMode();
                                    if (mode != beforeRepair) {
                                        stats.resetRoutePeaks();
                                        nextCheck = 150L;
                                        mask = HandsetPatchProbe.UNKNOWN; // measured before switching
                                    }
                                    if (first == -1) first = endpoints.firstWriteTime();
                                    if (first >= 0) {
                                        emit(started, "first_pcm_write", Map.of(
                                                "open_to_write_ms", first - openStartedMs,
                                                "alternate_supported", PstnAudioEndpoints.supportsAlternate() ? "yes" : "no"));
                                        first = Long.MIN_VALUE;
                                    }
                                    if (mask != previous || mode != lastMode) {
                                        emit(started, "handset_patch", Map.of(
                                                "result", HandsetPatchProbe.label(mask), "audio_mode", mode));
                                        previous = mask;
                                        lastMode = mode;
                                    }
                                } catch (RuntimeException lost) {
                                    if (running.compareAndSet(true, false)) {
                                        emit(started, "pstn_redirect_lost", Map.of("reason", "mode_changed"));
                                        try { client.close(); } catch (IOException ignored) { }
                                        try { endpoints.close(); } catch (RuntimeException ignored) { }
                                    }
                                    break;
                                }
                                try { changes.tryAcquire(nextCheck, java.util.concurrent.TimeUnit.MILLISECONDS); }
                                catch (InterruptedException stopped) {
                                    Thread.currentThread().interrupt();
                                    break;
                                }
                            }
                        } finally {
                            if (routeRegistered) {
                                try { shellAm.removeOnCommunicationDeviceChangedListener(routeListener); }
                                catch (RuntimeException ignored) { }
                            }
                            if (registered) shellAm.removeOnModeChangedListener(listener);
                        }
                    } catch (Throwable ignored) { }
                }, "itamas-pstn-mode-guard");
                modeGuard.setDaemon(true);
            }
            Runnable stop = () -> {
                if (!running.compareAndSet(true, false)) return;
                try { client.close(); } catch (IOException ignored) {}
                try { endpoints.close(); }
                catch (RuntimeException error) {
                    emit(started, "direct_audio_close_error", Map.of("error_class", error.getClass().getName()));
                }
            };
            final boolean initialRxExplicit = openedWithExplicitRx;
            final int initialRxRate = endpoints.downlinkRate();
            final int initialRxCh = endpoints.downlinkChannels();
            final int initialTxRate = endpoints.uplinkRate();
            final int initialTxCh = endpoints.uplinkChannels();
            Thread downlink = new Thread(() -> {
                try { Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
                captureDownlink(endpoints.record, false, client, stats, running, stop, receiveOnly, true,
                        endpoints, incomingCall, initialRxRate, initialRxCh, initialRxExplicit, false, false);
            }, "itamas-pstn-downlink");
            Thread uplink = receiveOnly
                    ? new Thread(() -> {
                        try {
                            client.setSoTimeout(0);
                            while (running.get() && client.getInputStream().read() >= 0) { }
                        } catch (IOException ignored) { }
                        finally { stop.run(); }
                    }, "itamas-pstn-early-disconnect")
                    : new Thread(() -> {
                        try { Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
                        playUplink(endpoints.track, PlaybackRoute.PSTN_REDIRECTION,
                                false, initialTxRate, initialTxCh, client, started, stats, running, stop, endpoints);
                    }, "itamas-pstn-uplink");
            if (gate != null) gate.registerEvictAction(client, stop);
            Thread reporter = new Thread(() -> reportStats(started, stats, running, stop, endpoints.track, endpoints), "itamas-pstn-stats");
            try {
                downlink.start();
                uplink.start();
                emit(started, "audio_profile", profile);
                emit(started, "client_ready", Map.of("result", "audio_initialized", "route_verified", false));
                if (modeGuard != null) modeGuard.start();
                reporter.start();
                downlink.join(); uplink.join();
            } finally {
                stop.run(); reporter.interrupt();
                if (modeGuard != null) modeGuard.interrupt();
                downlink.join(1_500L);
                uplink.join(1_500L);
                reporter.join(500L);
                if (downlink.isAlive() || uplink.isAlive()) {
                    emit(started, "pstn_teardown_hal_wedged", Map.of(
                            "downlink_alive", downlink.isAlive(),
                            "uplink_alive", uplink.isAlive()));
                    System.exit(3);
                }
            }
        }
        return true;
    }

    private static void captureDownlink(
            AudioRecord recorder,
            boolean strictTelephony,
            Socket client,
            BridgeStats stats,
            AtomicBoolean running,
            Runnable stop) {
        captureDownlink(recorder, strictTelephony, client, stats, running, stop,
                false, true);
    }

    private static void captureDownlink(AudioRecord recorder, boolean strictTelephony, Socket client,
            BridgeStats stats, AtomicBoolean running, Runnable stop, boolean awaitAudibleFrame) {
        captureDownlink(recorder, strictTelephony, client, stats, running, stop,
                awaitAudibleFrame, true);
    }

    private static void captureDownlink(AudioRecord recorder, boolean strictTelephony, Socket client,
            BridgeStats stats, AtomicBoolean running, Runnable stop, boolean awaitAudibleFrame,
            boolean observeRoute) {
        captureDownlink(recorder, strictTelephony, client, stats, running, stop,
                awaitAudibleFrame, observeRoute, null, false);
    }

    private static void captureDownlink(AudioRecord recorder, boolean strictTelephony, Socket client,
            BridgeStats stats, AtomicBoolean running, Runnable stop, boolean awaitAudibleFrame,
            boolean observeRoute, PstnAudioEndpoints pstnEndpoints, boolean incomingCall) {
        captureDownlink(recorder, strictTelephony, client, stats, running, stop,
                awaitAudibleFrame, observeRoute, pstnEndpoints, incomingCall, SAMPLE_RATE, 1);
    }

    private static void captureDownlink(AudioRecord recorder, boolean strictTelephony, Socket client,
            BridgeStats stats, AtomicBoolean running, Runnable stop, boolean awaitAudibleFrame,
            boolean observeRoute, PstnAudioEndpoints pstnEndpoints, boolean incomingCall,
            int captureRate, int captureChannels) {
        captureDownlink(recorder, strictTelephony, client, stats, running, stop, awaitAudibleFrame,
                observeRoute, pstnEndpoints, incomingCall, captureRate, captureChannels, false, false, false);
    }

    private static void captureDownlink(AudioRecord recorder, boolean strictTelephony, Socket client,
            BridgeStats stats, AtomicBoolean running, Runnable stop, boolean awaitAudibleFrame,
            boolean observeRoute, PstnAudioEndpoints pstnEndpoints, boolean incomingCall,
            int captureRate, int captureChannels, boolean initialRxExplicit,
            boolean directTelephonyMode, boolean directTelephonyBindRx) {
        final boolean universalPstnRecovery = pstnEndpoints != null && !awaitAudibleFrame;
        final boolean pocoSession = universalPstnRecovery
                && CHIP.affectedPoco(Build.MODEL, Build.VERSION.SDK_INT);
        boolean downsampleCapture = captureRate > SAMPLE_RATE || captureChannels > 1;
        final int nativeScale = Math.max(1, captureRate / SAMPLE_RATE) * Math.max(1, captureChannels);
        byte[] rawFrame = downsampleCapture ? new byte[BridgeProtocol.FRAME_BYTES * nativeScale] : null;
        byte[] frame = new byte[BridgeProtocol.FRAME_BYTES];
        // The startup safety check already ran before READY. Defer duplicate
        // metadata on both call directions until the first frame has left.
        boolean firstWrite = true;
        long nextRouteProbe = pstnEndpoints != null && !strictTelephony
                && !awaitAudibleFrame ? Long.MAX_VALUE : 0L;
        boolean everHeardDownlink = false;
        int nonZeroConfirmedFrames = 0;
        boolean routePersistedThisSession = stats.requestedProfile != 0;
        boolean currentRxExplicit = initialRxExplicit;
        int inPlaceReopenAttempts = 0;
        int silentFramesAtStart = 0;
        int modeCheckAt = 100;
        int explicitAt = 120;
        int directAt = 140;
        boolean modeChecked = false;
        boolean directChecked = false;
        int clientSilencedProbes = 0;
        final boolean fullDuplexCall = !awaitAudibleFrame;
        try {
            OutputStream output = client.getOutputStream();
            while (running.get()) {
                int evenCount;
                if (downsampleCapture) {
                    int count = recorder.read(rawFrame, 0, rawFrame.length, AudioRecord.READ_BLOCKING);
                    if (count < 0) {
                        throw new IOException("AudioRecord read failed: " + count);
                    }
                    evenCount = downsampleTo8kMono(rawFrame, count, captureRate, captureChannels, frame);
                } else {
                    int count = recorder.read(frame, 0, frame.length, AudioRecord.READ_BLOCKING);
                    if (count < 0) {
                        throw new IOException("AudioRecord read failed: " + count);
                    }
                    evenCount = count & ~1;
                }
                if (evenCount == 0) {
                    continue;
                }
                if (observeRoute && SystemClock.elapsedRealtime() >= nextRouteProbe) {
                    nextRouteProbe = SystemClock.elapsedRealtime() + 1000;
                    CallRouteGuard.checkCapture(recorder);
                    String route = "unknown", silenced = "unknown";
                    try {
                        AudioDeviceInfo device = recorder.getRoutedDevice();
                        route = device == null ? "unknown" : device.isSource() && device.getType() == AudioDeviceInfo.TYPE_TELEPHONY
                                ? "telephony" : "other";
                        android.media.AudioRecordingConfiguration config = recorder.getActiveRecordingConfiguration();
                        if (config != null) silenced = config.isClientSilenced() ? "yes" : "no";
                    } catch (RuntimeException | LinkageError ignored) { /* Missing metadata is not verified routing. */ }
                    emit(0, "capture_route_observed", Map.of("capture_route", route, "capture_silenced", silenced));
                    if (strictTelephony && (route.equals("other") || silenced.equals("yes"))) throw new IOException("capture is not routed to Telephony Rx");
                    if (fullDuplexCall && "yes".equals(silenced)) {
                        clientSilencedProbes++;
                        if (clientSilencedProbes >= 2 && pstnEndpoints != null && pstnEndpoints.requestCaptureRepair()) {
                            // Let the independent mode guard change routing without stopping PCM.
                            clientSilencedProbes = 0;
                        } else if (clientSilencedProbes >= 2) {
                            emit(0, "downlink_client_silenced_reopen", Map.of("probes", clientSilencedProbes));
                            throw new IOException("Downlink capture clientSilenced — reopening PSTN endpoints");
                        }
                    } else {
                        clientSilencedProbes = 0;
                    }
                }
                if (awaitAudibleFrame) {
                    if (!hasSignal(frame, evenCount)) continue;
                    awaitAudibleFrame = false;
                    everHeardDownlink = true;
                    emit(0, "early_media_signal_observed", Map.of("direction", "recvonly"));
                } else if (!everHeardDownlink) {
                    // On a live full-duplex call, carrier line noise (e.g. peak=17) proves the
                    // downlink AudioRecord IS live; only pure digital zeros (abs <= 3) indicate
                    // an unpatched/dead capture stream. Never mode-bounce on a quiet caller!
                    if (hasNonZeroPcm(frame, evenCount)) {
                        everHeardDownlink = true;
                        nonZeroConfirmedFrames = 1;
                        silentFramesAtStart = 0;
                    } else if (!stats.calibration && stats.requestedProfile != 0) {
                        // Never let generic recovery replace a verified 16/48 kHz
                        // route with the default 8 kHz mono or a different mode.
                        silentFramesAtStart++;
                        if (silentFramesAtStart >= 100 && CallChipset.silentReturnSince(stats.snapshot(),80,35)) {
                            emit(0, "verified_route_silent_restart", Map.of("profile",stats.requestedProfile));
                            throw new IOException("Silent verified profile; reopen same duplex route");
                        }
                    } else if (!stats.calibration) {
                        silentFramesAtStart++;
                        // Auto-heal guard: if a previously saved Direct Telephony fallback ever stays
                        // pure digital zero for at least 2.8s while iPhone TX is active, clear it and retry PSTN!
                        if (directTelephonyMode && pstnEndpoints == null && silentFramesAtStart >= directAt && !directChecked
                                && CallChipset.silentReturnSince(stats.snapshot(), 120, 45)) {
                            pstnRedirectSilentFallback = false;
                            cachedLegacySpec = null;
                            PersistentBridgeRoute.clear();
                            emit(0, "direct_telephony_silent_reset", Map.of("result", "cleared"));
                            throw new IOException("Direct Telephony digital-zero — resetting to PSTN redirection");
                        }
                        // Stage 3 (~2.0s): Universal mode switch (MODE_CALL_REDIRECT <-> MODE_CALL_SCREENING)
                        // on ANY Android 13+ device whose RX stays pure digital zero while iPhone TX is active.
                        if (universalPstnRecovery && !modeChecked && silentFramesAtStart >= modeCheckAt && inPlaceReopenAttempts == 2
                                && CallChipset.silentReturnSince(stats.snapshot(), 80, 35)) {
                            modeChecked = true;
                            explicitAt = Math.max(explicitAt, silentFramesAtStart + 20);
                            boolean requested = pstnEndpoints.requestCaptureRepair();
                            emit(0, "poco_mode_retry", Map.of("result", requested ? "requested" : "unavailable"));
                        }
                        // Stage 5 (~2.8s): If CALL_REDIRECT_PSTN still delivers 100% digital zero after
                        // RX reopen, 16/48 kHz RX+TX upgrade, mode=4 switch, and explicit telephonyRx bind,
                        // switch cleanly to Direct Telephony Adaptive.
                        if (universalPstnRecovery && inPlaceReopenAttempts >= 3 && silentFramesAtStart >= directAt && !directChecked
                                && CallChipset.silentReturnSince(stats.snapshot(), 120, 45)) {
                            directChecked = true;
                            AudioDeviceInfo directTx = findTelephonyDeviceBestEffort(false);
                            if (directTx != null || CHIP.samsung) {
                                pstnRedirectSilentFallback = true;
                                PstnAudioEndpoints.releaseRedirectModeNow();
                                emit(0, "direct_audio_fallback", Map.of(
                                        "attempted", "pstn_redirection",
                                        "next", "direct_telephony_adaptive",
                                        "error_phase", "sustained_digital_zero",
                                        "error_code", "rx_all_zero_after_recovery",
                                        "error_class", "IOException"));
                                throw new IOException("PSTN redirection digital-zero — switching to Direct Telephony");
                            }
                        }
                        // Compressed Call #1 recovery timeline (0.8s -> 1.4s -> 2.4s) when RX is 100% digital zero.
                        // Never overrides local mute/volume policy and never runs on working devices!
                        if (pstnEndpoints != null
                                && ((inPlaceReopenAttempts == 0 && silentFramesAtStart == 40)
                                    || (inPlaceReopenAttempts == 1 && silentFramesAtStart >= 70
                                        && (!universalPstnRecovery || CallChipset.silentReturnSince(stats.snapshot(), 55, 25)))
                                    || (inPlaceReopenAttempts == 2 && silentFramesAtStart >= explicitAt
                                        && (!universalPstnRecovery || (modeChecked && CallChipset.silentReturnSince(stats.snapshot(), 95, 40)))))) {
                            inPlaceReopenAttempts++;
                            if (inPlaceReopenAttempts == 2) modeCheckAt = Math.max(100, silentFramesAtStart + 30);
                            if (inPlaceReopenAttempts == 3) directAt = Math.max(140, silentFramesAtStart + 20);
                            String strategy = "redirect_rx";
                            try {
                                AudioDeviceInfo port = (inPlaceReopenAttempts >= 2 || CHIP.tryExplicitRx(inPlaceReopenAttempts))
                                        ? findTelephonyDeviceBestEffort(true) : null;
                                boolean nativeFormatRetry = universalPstnRecovery && inPlaceReopenAttempts == 2
                                        && CallChipset.silentReturnSince(stats.snapshot(), 55, 25);
                                boolean explicitTelephonyRetry = universalPstnRecovery && inPlaceReopenAttempts == 3
                                        && CallChipset.silentReturnSince(stats.snapshot(), 95, 40);
                                if (nativeFormatRetry) {
                                    currentRxExplicit = false;
                                    // Stage 2 (~1.4s): Universal RX + TX upgrade to native 16 kHz / 48 kHz
                                    // across ALL brands and chipsets (MTK, Qualcomm, Exynos, Kirin, Generic).
                                    CallChipset.Format nativeRx = port != null
                                            ? CHIP.recoveryRx(port.getSampleRates(), port.getChannelCounts(), port.getEncodings())
                                            : null;
                                    int rxRate = nativeRx == null ? 16000 : nativeRx.rate();
                                    int rxChannels = nativeRx == null ? 1 : nativeRx.channels();
                                    try {
                                        recorder = openPocoReceiver(pstnEndpoints, rxRate, rxChannels);
                                    } catch (Exception | LinkageError rejected) {
                                        emit(0, "poco_rx_retry", Map.of("result", "rejected_" + rxRate + "_" + rxChannels));
                                        try {
                                            recorder = openPocoReceiver(pstnEndpoints, rxRate == 16000 ? 48000 : 16000, 1);
                                        } catch (Exception | LinkageError rejected2) {
                                            // The previous AudioRecord was retired. Never read a released recorder.
                                            recorder = openPocoReceiver(pstnEndpoints, SAMPLE_RATE, 1);
                                        }
                                    }
                                    captureRate = recorder.getSampleRate();
                                    captureChannels = recorder.getChannelCount();
                                    downsampleCapture = captureRate != SAMPLE_RATE || captureChannels != 1;
                                    rawFrame = downsampleCapture ? new byte[BridgeProtocol.FRAME_BYTES
                                            * (captureRate / SAMPLE_RATE) * captureChannels] : null;
                                    emit(0, "poco_rx_retry", Map.of("result", "rx_" + captureRate + "_" + captureChannels));

                                    // Also upgrade TX AudioTrack to native 16 kHz / 48 kHz in-place!
                                    try {
                                        AudioDeviceInfo txPort = findTelephonyDeviceBestEffort(false);
                                        CallChipset.Format nativeTx = txPort != null
                                                ? CHIP.recoveryTx(txPort.getSampleRates(), txPort.getChannelCounts(), txPort.getEncodings())
                                                : new CallChipset.Format(16000, 1);
                                        int txRate = nativeTx == null ? 16000 : nativeTx.rate();
                                        int txChannels = nativeTx == null ? 1 : nativeTx.channels();
                                        try {
                                            pstnEndpoints.reopenUplinkTrack(txRate, txChannels);
                                            emit(0, "universal_tx_retry", Map.of("result", "tx_" + txRate + "_" + txChannels));
                                        } catch (Exception | LinkageError txRejected) {
                                            int altRate = txRate == 16000 ? 48000 : 16000;
                                            pstnEndpoints.reopenUplinkTrack(altRate, 1);
                                            emit(0, "universal_tx_retry", Map.of("result", "tx_" + altRate + "_1"));
                                        }
                                    } catch (Throwable txErr) {
                                        emit(0, "universal_tx_retry", Map.of("result", "rejected"));
                                    }
                                } else if (explicitTelephonyRetry && port != null) {
                                    // Stage 4 (~2.4s): Try explicit TYPE_TELEPHONY RX bind (omits CALL_REDIRECT_PSTN
                                    // flag on AudioRecord) at native rate, falling back cleanly to 8 kHz if rejected.
                                    strategy = "telephony_rx_native";
                                    CallChipset.Format nativeRx = CHIP.recoveryRx(
                                            port.getSampleRates(), port.getChannelCounts(), port.getEncodings());
                                    int rxRate = nativeRx == null ? SAMPLE_RATE : nativeRx.rate();
                                    int rxChannels = nativeRx == null ? 1 : nativeRx.channels();
                                    try {
                                        recorder = openPocoReceiver(pstnEndpoints, 2, port, rxRate, rxChannels);
                                        currentRxExplicit = true;
                                    } catch (Exception | LinkageError rejected) {
                                        recorder = openPocoReceiver(pstnEndpoints, 1, null, SAMPLE_RATE, 1);
                                        currentRxExplicit = false;
                                    }
                                    captureRate = recorder.getSampleRate();
                                    captureChannels = recorder.getChannelCount();
                                    downsampleCapture = captureRate != SAMPLE_RATE || captureChannels != 1;
                                    rawFrame = downsampleCapture ? new byte[BridgeProtocol.FRAME_BYTES
                                            * (captureRate / SAMPLE_RATE) * captureChannels] : null;
                                    emit(0, "downlink_inplace_reopened", Map.of(
                                            "silent_frames", silentFramesAtStart,
                                            "attempt", inPlaceReopenAttempts,
                                            "strategy", strategy + "_" + captureRate + "_" + captureChannels));
                                } else {
                                    if (port != null && !TelephonyDownlinkProfile.supports(
                                            port.getSampleRates(), port.getChannelCounts(), port.getEncodings())) port = null;
                                    if (port != null) strategy = "telephony_rx";
                                    AudioRecord fresh = pstnEndpoints.reopenDownlinkRecord(
                                            port == null ? 1 : 2, port);
                                    startRecordingCompat(fresh, SystemClock.elapsedRealtime());
                                    if (awaitRecording(fresh, ENDPOINT_START_TIMEOUT_MS)) {
                                        CallRouteGuard.checkCapture(fresh);
                                        recorder = fresh;
                                        currentRxExplicit = port != null;
                                        captureRate = fresh.getSampleRate();
                                        captureChannels = fresh.getChannelCount();
                                        downsampleCapture = captureRate != SAMPLE_RATE || captureChannels != 1;
                                        rawFrame = downsampleCapture ? new byte[BridgeProtocol.FRAME_BYTES
                                                * (captureRate / SAMPLE_RATE) * captureChannels] : null;
                                        emit(0, "downlink_inplace_reopened", Map.of(
                                                "silent_frames", silentFramesAtStart,
                                                "attempt", inPlaceReopenAttempts,
                                                "strategy", strategy));
                                    } else {
                                        emit(0, "downlink_inplace_reopen_failed", Map.of(
                                                "error_class", "NotRecording",
                                                "strategy", strategy));
                                    }
                                }
                            } catch (Throwable reopenErr) {
                                emit(0, "downlink_inplace_reopen_failed", Map.of(
                                        "error_class", reopenErr.getClass().getSimpleName(),
                                        "strategy", strategy));
                                if (pocoSession || universalPstnRecovery) {
                                    throw new IOException("PSTN RX recovery failed", reopenErr);
                                }
                            }
                        }
                    }
                } else if (!routePersistedThisSession && Build.VERSION.SDK_INT >= 33 && hasNonZeroPcm(frame, evenCount)) {
                    // Wait for 10 confirmed non-zero downlink frames (~200ms) before permanently saving
                    // a non-default winning route for subsequent calls.
                    if (++nonZeroConfirmedFrames >= 10) {
                        routePersistedThisSession = true;
                        if (directTelephonyMode && pstnEndpoints == null) {
                            PersistentBridgeRoute.Profile saved = PersistentBridgeRoute.saveDirectTelephony(
                                    captureRate, captureChannels, directTelephonyBindRx);
                            emit(0, "route_persisted", Map.of("result", saved.summary()));
                        } else if (pstnEndpoints != null) {
                            int liveTxRate = pstnEndpoints.uplinkRate();
                            int liveTxCh = pstnEndpoints.uplinkChannels();
                            boolean custom = captureRate != SAMPLE_RATE || captureChannels != 1
                                    || liveTxRate != SAMPLE_RATE || liveTxCh != 1 || currentRxExplicit;
                            if (!custom && PersistentBridgeRoute.current().isCustomPstn()) {
                                PersistentBridgeRoute.clear();
                            } else if (custom) {
                                PersistentBridgeRoute.Profile saved = PersistentBridgeRoute.savePstnFormat(
                                        captureRate, captureChannels, liveTxRate, liveTxCh, currentRxExplicit);
                                emit(0, "route_persisted", Map.of("result", saved.summary()));
                            }
                        }
                    }
                }
                if (!running.get()) break;
                if (stats.calibration && pstnEndpoints != null) {
                    // Acknowledge TX changes on the existing stream without reopening RX.
                    output.write(stats.txReply);
                    output.write(evenCount >>> 8);
                    output.write(evenCount & 255);
                }
                output.write(frame, 0, evenCount);
                if (firstWrite && pstnEndpoints != null) {
                    firstWrite = false;
                    pstnEndpoints.noteFirstWrite();
                    if (nextRouteProbe == Long.MAX_VALUE)
                        nextRouteProbe = SystemClock.elapsedRealtime() + (incomingCall ? 400L : 100L);
                }
                stats.recordDownlink(frame, evenCount);
            }
        } catch (Throwable error) {
            if (running.get()) {
                emit(0, "downlink_error", Map.of(
                    "error_class", error.getClass().getName(),
                    "error_message", safeMessage(error)));
            }
        } finally {
            Arrays.fill(frame, (byte) 0);
            stop.run();
        }
    }

    static boolean hasSignal(byte[] frame, int count) {
        int audible = 0;
        for (int i = 0; i + 1 < count; i += 2) {
            int sample = (short) ((frame[i] & 255) | (frame[i + 1] << 8));
            if (sample >= 32 || sample <= -32) {
                if (++audible >= 6) return true;
            }
        }
        return false;
    }

    private static AudioRecord openPocoReceiver(PstnAudioEndpoints endpoints, int rate, int channels)
            throws Exception {
        return openPocoReceiver(endpoints, 1, null, rate, channels);
    }

    private static AudioRecord openPocoReceiver(
            PstnAudioEndpoints endpoints, int attempt, AudioDeviceInfo port, int rate, int channels)
            throws Exception {
        AudioRecord record = endpoints.reopenDownlinkRecord(attempt, port, rate, channels);
        startRecordingCompat(record, SystemClock.elapsedRealtime());
        if (!awaitRecording(record, ENDPOINT_START_TIMEOUT_MS)
                || record.getSampleRate() != rate || record.getChannelCount() != channels)
            throw new IOException("Unexpected PSTN RX format or state");
        CallRouteGuard.checkCapture(record);
        return record;
    }

    static boolean hasNonZeroPcm(byte[] frame, int count) {
        int nonZero = 0;
        for (int i = 0; i + 1 < count; i += 2) {
            int sample = (short) ((frame[i] & 255) | (frame[i + 1] << 8));
            if (sample >= 4 || sample <= -4) {
                if (++nonZero >= 4) return true;
            }
        }
        return false;
    }

    private static void playUplink(
            AudioTrack track,
            PlaybackRoute playbackRoute,
            boolean strictTelephony,
            boolean convertUplink,
            Socket client,
            long started,
            BridgeStats stats,
            AtomicBoolean running,
            Runnable stop) {
        playUplink(track, playbackRoute, strictTelephony, convertUplink,
                client, started, stats, running, stop, null);
    }

    private static void playUplink(
            AudioTrack initialTrack,
            PlaybackRoute playbackRoute,
            boolean strictTelephony,
            boolean convertUplink,
            Socket client,
            long started,
            BridgeStats stats,
            AtomicBoolean running,
            Runnable stop,
            PstnAudioEndpoints pstnEndpoints) {
        playUplink(initialTrack, playbackRoute, strictTelephony,
                convertUplink ? 48000 : SAMPLE_RATE, convertUplink ? 2 : 1,
                client, started, stats, running, stop, pstnEndpoints);
    }

    private static void playUplink(
            AudioTrack initialTrack,
            PlaybackRoute playbackRoute,
            boolean strictTelephony,
            int playbackRate,
            int playbackChannels,
            Socket client,
            long started,
            BridgeStats stats,
            AtomicBoolean running,
            Runnable stop,
            PstnAudioEndpoints pstnEndpoints) {
        boolean needsUpsample = playbackRate > SAMPLE_RATE || playbackChannels > 1;
        boolean use48kStereo = playbackRate == 48000 && playbackChannels == 2;
        byte[] frame = new byte[BridgeProtocol.FRAME_BYTES];
        PCM8kTo48kStereo stereo48Converter = use48kStereo ? new PCM8kTo48kStereo() : null;
        PCM8kUpsampler genericUpsampler = (needsUpsample && !use48kStereo)
                ? new PCM8kUpsampler(playbackRate, playbackChannels) : null;
        byte[] nativeFrame = use48kStereo
                ? new byte[BridgeProtocol.FRAME_BYTES * 12]
                : (genericUpsampler != null
                    ? new byte[BridgeProtocol.FRAME_BYTES * genericUpsampler.outputMultiplier()]
                    : frame);
        long firstPlaybackAt = 0;
        // A vendor tag is a routing request, not proof of the route actually used.
        // Hidden Samsung routes may remain unverified: report that honestly,
        // without destroying a working downlink or falling back to the loudspeaker.
        boolean routeVerified = false;
        boolean routeWarningEmitted = false;
        int observedRouteID = -1;
        int observedRouteType = -1;
        int uplinkFrameCounter = 0;
        int sustainedBacklogFrames = 0;
        CallSignal.TxHealth writes=new CallSignal.TxHealth();
        boolean testTx = stats.calibration && pstnEndpoints != null;
        byte[] packet = testTx ? new byte[frame.length + 1] : frame;
        try {
            client.setSoTimeout(testTx ? 0 : 250);
            InputStream input = client.getInputStream();
            while (running.get()) {
                // Real-time low-latency uplink backlog guard:
                // 1) Hard cap at 7 frames (140ms) -> trim immediately to 2 freshest frames (40ms).
                // 2) Gentle drift bleeder: if >=4 frames (80ms) remain queued for 6 consecutive
                //    reads (~120ms), drop 1 single 20ms frame so initial bursts or clock drift
                //    drain smoothly down to <60ms without cutting spoken words!
                int available = testTx ? 0 : input.available();
                if (available >= BridgeProtocol.FRAME_BYTES * 7) {
                    int excessFrames = (available / BridgeProtocol.FRAME_BYTES) - 2;
                    for (int s = 0; s < excessFrames && running.get(); s++) {
                        int skipped = readFrame(input, frame);
                        if (skipped < 0) return;
                    }
                    sustainedBacklogFrames = 0;
                } else if (available >= BridgeProtocol.FRAME_BYTES * 4) {
                    sustainedBacklogFrames++;
                    if (sustainedBacklogFrames >= 6) {
                        int skipped = readFrame(input, frame);
                        if (skipped < 0) return;
                        sustainedBacklogFrames = 0;
                    }
                } else {
                    sustainedBacklogFrames = 0;
                }
                int count;
                try {
                    count = readFrame(input, packet);
                    if (testTx) {
                        if (count != packet.length) return;
                        int request = packet[0] & 255;
                        if (request > 3) throw new IOException("Invalid calibration rate");
                        if (request != 0 && request != (stats.txReply & 127)) {
                            int rate = request == 1 ? 8000 : request == 2 ? 16000 : 48000;
                            try {
                                if (pstnEndpoints.uplinkRate() != rate)
                                    pstnEndpoints.reopenUplinkTrack(rate, 1);
                                stats.txReply = request;
                            } catch (Exception | LinkageError rejected) {
                                stats.txReply = request | 128;
                            }
                        }
                        System.arraycopy(packet, 1, frame, 0, frame.length);
                        count = frame.length;
                    }
                } catch (SocketTimeoutException timeout) {
                    if (!routeWarningEmitted && voiceTxRouteTimedOut(
                            routeVerified, firstPlaybackAt, SystemClock.elapsedRealtime())) {
                        routeWarningEmitted = true;
                        emit(started, "voice_tx_route_unverified", Map.of(
                                "playback_route", playbackRoute.name().toLowerCase(),
                                "result", "degraded"));
                    }
                    continue;
                }
                if (count < 0) {
                    return;
                }
                uplinkFrameCounter++;
                boolean checkRoute = strictTelephony || uplinkFrameCounter <= 5 || (uplinkFrameCounter % 25 == 0);
                if (pstnEndpoints != null) {
                    int desiredRate = pstnEndpoints.uplinkRate();
                    int desiredCh = pstnEndpoints.uplinkChannels();
                    if (desiredRate != playbackRate || desiredCh != playbackChannels) {
                        playbackRate = desiredRate;
                        playbackChannels = desiredCh;
                        needsUpsample = playbackRate > SAMPLE_RATE || playbackChannels > 1;
                        use48kStereo = playbackRate == 48000 && playbackChannels == 2;
                        stereo48Converter = use48kStereo ? new PCM8kTo48kStereo() : null;
                        genericUpsampler = (needsUpsample && !use48kStereo)
                                ? new PCM8kUpsampler(playbackRate, playbackChannels) : null;
                        nativeFrame = use48kStereo
                                ? new byte[BridgeProtocol.FRAME_BYTES * 12]
                                : (genericUpsampler != null
                                    ? new byte[BridgeProtocol.FRAME_BYTES * genericUpsampler.outputMultiplier()]
                                    : frame);
                        routeVerified = false;
                    }
                }
                int nativeCount = stereo48Converter != null
                        ? stereo48Converter.convert(frame, count, nativeFrame)
                        : (genericUpsampler != null ? genericUpsampler.convert(frame, count, nativeFrame) : count);
                boolean complete;
                AudioDeviceInfo routed = null;
                if (pstnEndpoints != null) {
                    synchronized (pstnEndpoints.trackLock) {
                        AudioTrack cur = pstnEndpoints.currentTrack();
                        if (cur == null) {
                            if (!running.get()) return;
                            continue;
                        }
                        if (pstnEndpoints.uplinkRate() != playbackRate || pstnEndpoints.uplinkChannels() != playbackChannels) {
                            continue;
                        }
                        if (checkRoute) CallRouteGuard.checkPlayback(cur);
                        AudioDeviceInfo beforeWrite = strictTelephony ? cur.getRoutedDevice() : null;
                        if (beforeWrite != null && beforeWrite.getType() != AudioDeviceInfo.TYPE_TELEPHONY)
                            throw new IOException("playback is not routed to Telephony Tx");
                        try {
                            complete=writeTrackFrame(cur, nativeFrame, nativeCount, running);
                        } catch (IOException | IllegalStateException writeErr) {
                            if (running.get() && pstnEndpoints.currentTrack() != cur) continue;
                            throw writeErr;
                        }
                        if (checkRoute) routed = cur.getRoutedDevice();
                    }
                } else {
                    if (checkRoute) CallRouteGuard.checkPlayback(initialTrack);
                    AudioDeviceInfo beforeWrite = strictTelephony ? initialTrack.getRoutedDevice() : null;
                    if (beforeWrite != null && beforeWrite.getType() != AudioDeviceInfo.TYPE_TELEPHONY)
                        throw new IOException("playback is not routed to Telephony Tx");
                    complete=writeTrackFrame(initialTrack, nativeFrame, nativeCount, running);
                    if (checkRoute) routed = initialTrack.getRoutedDevice();
                }
                if(writes.incomplete(complete) && stats.requestedProfile!=0)
                    throw new IOException("Three incomplete uplink writes");
                if(!complete) continue;
                stats.recordUplink(frame, count);
                if (firstPlaybackAt == 0) {
                    firstPlaybackAt = SystemClock.elapsedRealtime();
                }
                if (!checkRoute) continue;
                int routedID = routed == null ? -1 : routed.getId();
                int routedType = routed == null ? -1 : routed.getType();
                if (routedID != observedRouteID || routedType != observedRouteType) {
                    observedRouteID = routedID;
                    observedRouteType = routedType;
                    // A route may change mid-call. Old verification is not evidence
                    // for the new destination, even while PCM bytes still advance.
                    routeVerified = false;
                    emit(started, "voice_tx_route_observed", Map.of(
                        "playback_route", playbackRoute.name().toLowerCase(),
                        "device_id", routedID,
                        "device_type", routedType,
                        "telephony_sink", routedType == AudioDeviceInfo.TYPE_TELEPHONY,
                        "route_kind", routed == null ? "unknown" : routedType == AudioDeviceInfo.TYPE_TELEPHONY ? "telephony" : "other",
                        "result", "observed"));
                }
                if (strictTelephony && routed != null && routedType != AudioDeviceInfo.TYPE_TELEPHONY)
                    throw new IOException("playback changed away from Telephony Tx");
                if (!routeVerified && routed != null
                        && routed.getType() == AudioDeviceInfo.TYPE_TELEPHONY) {
                    routeVerified = true;
                    emit(started, "voice_tx_route_verified", Map.of(
                        "device_id", routed.getId(),
                        "device_type", routed.getType(),
                        "result", "ok"));
                }
                if (!routeWarningEmitted && voiceTxRouteTimedOut(
                        routeVerified, firstPlaybackAt, SystemClock.elapsedRealtime())) {
                    // Do not tear down capture/downlink just because an OEM does not
                    // report its hidden telephony sink. Keep the call alive and expose
                    // the degraded route through diagnostics.
                    routeWarningEmitted = true;
                    emit(started, "voice_tx_route_unverified", Map.of(
                            "playback_route", playbackRoute.name().toLowerCase(),
                            "result", "degraded"));
                }
            }
        } catch (Throwable error) {
            if (running.get()) {
                emit(started, "uplink_error", Map.of(
                    "error_class", error.getClass().getName(),
                    "error_message", safeMessage(error)));
            }
        } finally {
            Arrays.fill(frame, (byte) 0);
            Arrays.fill(nativeFrame, (byte) 0);
            stop.run();
        }
    }

    private static int readFrame(InputStream input, byte[] frame) throws IOException {
        int offset = 0;
        while (offset < frame.length) {
            int count = input.read(frame, offset, frame.length - offset);
            if (count < 0) {
                return offset == 0 ? -1 : offset;
            }
            if (count > 0) {
                offset += count;
            }
        }
        return offset;
    }

    private static boolean writeTrackFrame(AudioTrack track, byte[] frame, int count, AtomicBoolean running)
            throws IOException {
        int offset = 0;
        long deadline = SystemClock.elapsedRealtime() + 180L;
        while (offset < count && running.get()) {
            int written = track.write(frame, offset, count - offset, AudioTrack.WRITE_NON_BLOCKING);
            if (written < 0) {
                throw new IOException("AudioTrack write failed: " + written);
            }
            if (written == 0) {
                if (SystemClock.elapsedRealtime() >= deadline) {
                    // Never deadlock holding trackLock if the vendor PSTN HAL stalls!
                    return false;
                }
                SystemClock.sleep(3L);
                continue;
            }
            offset += written;
        }
        return offset==count;
    }

    private static boolean tryAddSamsungVoiceTxTag(AudioAttributes.Builder builder) {
        try {
            Method addTag = AudioAttributes.Builder.class.getMethod(
                "semAddAudioTag", String.class);
            for (String tag : playbackTags()) {
                addTag.invoke(builder, tag);
            }
            return true;
        } catch (NoSuchMethodException | IllegalAccessException
                | InvocationTargetException error) {
            return false;
        }
    }

    private static AudioDeviceInfo findTelephonyTxDevice() {
        return findTelephonyDevice(false);
    }

    private static AudioDeviceInfo findTelephonyDeviceBestEffort(boolean input) {
        try { return findTelephonyDevice(input); }
        catch (Throwable ignored) { return null; }
    }

    private static AudioDeviceInfo findTelephonyDevice(boolean input) {
        try {
            Method getDevices = AudioManager.class.getMethod("getDevicesStatic", int.class);
            AudioDeviceInfo[] devices = (AudioDeviceInfo[]) getDevices.invoke(
                null, input ? AudioManager.GET_DEVICES_INPUTS : AudioManager.GET_DEVICES_OUTPUTS);
            for (AudioDeviceInfo device : devices) {
                if ((input ? device.isSource() : device.isSink()) && device.getType() == AudioDeviceInfo.TYPE_TELEPHONY) {
                    return device;
                }
            }
        } catch (NoSuchMethodException | IllegalAccessException
                | InvocationTargetException | ClassCastException error) {
            // A denied/unavailable OEM query is not evidence of an empty device list.
            // Keep its cause so diagnostics can distinguish permissions from no Tx sink.
            throw new IllegalStateException("Android Telephony Tx device query failed", error);
        }
        return null;
    }

    private static void reportStats(long started, BridgeStats stats, AtomicBoolean running, Runnable stop) {
        reportStats(started, stats, running, stop, null, null);
    }

    private static void reportStats(long started, BridgeStats stats, AtomicBoolean running, Runnable stop,
                                    AudioTrack track, PstnAudioEndpoints endpoints) {
        HandsetPatchProbe privacyProbe = HandsetPatchProbe.create();
        CallSignal.Progress progress = new CallSignal.Progress();
        CallSignal.TxHealth health=new CallSignal.TxHealth();
        int lastMode = -1;
        long lastDownBytes = -1L;
        long lastUpBytes = -1L;
        int idleSeconds = 0;
        long reportAt = SystemClock.elapsedRealtime()+1000;
        boolean fastDirectGuard = stats.reinforced && endpoints==null;
        while (running.get()) {
            try {
                Thread.sleep(fastDirectGuard?100:1000);
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                return;
            }
            if (!running.get()) return;
            int privacyMask = privacyProbe == null ? HandsetPatchProbe.UNKNOWN : privacyProbe.read();
            if (endpoints == null && track != null) PstnAudioEndpoints.zeroBuiltInVoiceOutputsCached();
            if (!HandsetPatchProbe.permitsForwarding(privacyMask) || !applyMuteMethod(stats.muteMethod,false) || !voiceOutputQuiet()) {
                if (endpoints != null) endpoints.silenceLocalOutput();
                emit(started,"handset_isolation_blocked",Map.of("result",HandsetPatchProbe.label(privacyMask)));
                stop.run();
                return;
            }
            if (fastDirectGuard && SystemClock.elapsedRealtime()<reportAt) continue;
            reportAt=SystemClock.elapsedRealtime()+1000;
            BridgeStats.Window window = stats.finishWindow();
            BridgeStats.Snapshot snap = window.totals();
            long head = -1;
            int mode = endpoints == null ? 0 : endpoints.targetMode();
            if (endpoints != null && track != endpoints.currentTrack()) {
                track = endpoints.currentTrack();
                progress = new CallSignal.Progress();
                health=new CallSignal.TxHealth();
            }
            if (mode != lastMode) { progress = new CallSignal.Progress(); lastMode = mode; }
            if (track != null) {
                try { head = Integer.toUnsignedLong(track.getPlaybackHeadPosition()); }
                catch (RuntimeException ignored) { }
            }
            if (!running.get()) return;
            String rendered = progress.sample(head, snap.uplinkBytes() > lastUpBytes, window.txActive());
            if(stats.requestedProfile!=0 && track!=null && !stats.calibration) {
                boolean playing=true;
                int route=-1;
                try {
                    playing=track.getPlayState()==AudioTrack.PLAYSTATE_PLAYING;
                    AudioDeviceInfo sink=track.getRoutedDevice();
                    if(sink!=null) route=sink.getType()==AudioDeviceInfo.TYPE_TELEPHONY ? 1 : 0;
                } catch(RuntimeException ignored) { }
                if(health.broken(window.txActive(),playing,"stalled".equals(rendered),route)){
                    emit(started,"verified_tx_failure",Map.of("profile",stats.requestedProfile,
                            "progress",rendered,"playing",playing,"sink",route));
                    // Retire this PCM socket only. The client owns the verified fallback list.
                    stop.run();
                    return;
                }
            } else if ("stalled".equals(rendered) && endpoints != null && window.txActive())
                endpoints.requestCaptureRepair();
            Map<String,Object> fields = statsFields(snap);
            fields.put("chip", CHIP.family.name().toLowerCase(java.util.Locale.ROOT));
            fields.put("rx_signal", window.rxActive() ? "active" : "quiet");
            fields.put("tx_signal", window.txActive() ? "active" : "quiet");
            fields.put("tx_progress", rendered);
            fields.put("rx_rms", window.rxRms());
            fields.put("tx_rms", window.txRms());
            emit(started, "pcm_stats", fields);
            if (snap.downlinkBytes() == lastDownBytes && snap.uplinkBytes() == lastUpBytes) {
                idleSeconds++;
                if (idleSeconds >= 6) {
                    // Both downlink and uplink have been completely frozen for >=6 seconds
                    // (e.g., call ended while vendor HAL stalled). Tear down zombie session!
                    emit(started, "pcm_session_idle_evicted", statsFields(snap));
                    if (stop != null) stop.run();
                    return;
                }
            } else {
                lastDownBytes = snap.downlinkBytes();
                lastUpBytes = snap.uplinkBytes();
                idleSeconds = 0;
            }
        }
    }

    private static Map<String, Object> statsFields(BridgeStats.Snapshot snapshot) {
        Map<String, Object> fields = new LinkedHashMap<>();
        fields.put("downlink_bytes", snapshot.downlinkBytes());
        fields.put("downlink_frames", snapshot.downlinkFrames());
        fields.put("downlink_peak", snapshot.downlinkPeak());
        // Nonzero samples are diagnostic evidence, not proof of intelligibility
        // or of acoustic silence on the Android handset.
        fields.put("downlink_signal", snapshot.downlinkSignal());
        fields.put("uplink_bytes", snapshot.uplinkBytes());
        fields.put("uplink_frames", snapshot.uplinkFrames());
        fields.put("uplink_peak", snapshot.uplinkPeak());
        fields.put("rejected_clients", snapshot.rejectedClients());
        return fields;
    }

    private static synchronized void emit(
            long started,
            String event,
            Map<String, ?> extra) {
        Map<String, Object> fields = new TreeMap<>();
        fields.put("component", "android_audio_bridge");
        fields.put("elapsed_ms", started == 0 ? 0 : SystemClock.elapsedRealtime() - started);
        fields.put("event", event);
        fields.put("pid", Process.myPid());
        fields.put("protocol", "itamaspcm1");
        fields.put("sdk", Build.VERSION.SDK_INT);
        fields.put("uid", Process.myUid());
        fields.putAll(extra);
        System.out.println(json(fields).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
    }

    private static String json(Map<String, ?> fields) {
        StringBuilder output = new StringBuilder("{");
        boolean first = true;
        for (Map.Entry<String, ?> entry : fields.entrySet()) {
            if (!first) {
                output.append(',');
            }
            first = false;
            output.append('"').append(escape(entry.getKey())).append("\":");
            Object value = entry.getValue();
            if (value == null) {
                output.append("null");
            } else if (value instanceof Number || value instanceof Boolean) {
                output.append(value);
            } else {
                output.append('"').append(escape(String.valueOf(value))).append('"');
            }
        }
        return output.append('}').toString();
    }

    private static String escape(String value) {
        return value.replace("\\", "\\\\")
            .replace("\"", "\\\"")
            .replace("\n", "\\n")
            .replace("\r", "\\r")
            .replace("\t", "\\t");
    }


    private static volatile android.content.Context legacyShellContext;
    private static volatile String legacyResolvedOpPackage = "unknown";
    private static volatile int[] cachedLegacySpec;

    private static final class LegacyShellApplication extends android.app.Application {
        LegacyShellApplication(android.content.Context base) {
            attachBaseContext(base);
        }
        @Override public String getPackageName() { return "com.android.shell"; }
        @Override public String getOpPackageName() { return "com.android.shell"; }
    }

    /**
     * Prepares shell ActivityThread/Context on Android 11-12 (API < 33) without touching Android 13+.
     * Setting mInitialApplication ensures ActivityThread.currentOpPackageName() returns
     * "com.android.shell" (matching uid=2000) instead of "android" (uid=1000) or null on API 30.
     */
    private static void prepareLegacyShellContext() {
        if (Build.VERSION.SDK_INT >= 33 || Process.myUid() != 2000) return;
        try {
            Class<?> activityThread = Class.forName("android.app.ActivityThread");
            Object thread = activityThread.getMethod("currentActivityThread").invoke(null);
            if (thread == null) thread = activityThread.getMethod("systemMain").invoke(null);
            android.content.Context system =
                    (android.content.Context) activityThread.getMethod("getSystemContext").invoke(thread);
            if (system != null) {
                android.content.Context shellPkg = system.createPackageContext("com.android.shell", 0);
                legacyShellContext = shellPkg;
                try {
                    LegacyShellApplication shellApp = new LegacyShellApplication(shellPkg);
                    Field initialApp = activityThread.getDeclaredField("mInitialApplication");
                    initialApp.setAccessible(true);
                    initialApp.set(thread, shellApp);
                } catch (Throwable ignored) { }
            }
            try {
                Object opPkg = activityThread.getMethod("currentOpPackageName").invoke(null);
                legacyResolvedOpPackage = opPkg == null ? "null" : String.valueOf(opPkg);
            } catch (Throwable ignored) {
                legacyResolvedOpPackage = "err";
            }
            if (Build.VERSION.SDK_INT == 30) {
                applyAndroid11RecordAudioAppOps();
            }
        } catch (Throwable ignored) { }
    }
    private static final class LegacyCaptureHandle {
        final AudioRecord recorder;
        final int source;
        final int sampleRate;
        final int channelCount;
        final boolean boundToTelephonyRx;
        final int bufferBytes;

        LegacyCaptureHandle(AudioRecord recorder, int source, int sampleRate,
                            int channelCount, boolean boundToTelephonyRx, int bufferBytes) {
            this.recorder = recorder;
            this.source = source;
            this.sampleRate = sampleRate;
            this.channelCount = channelCount;
            this.boundToTelephonyRx = boundToTelephonyRx;
            this.bufferBytes = bufferBytes;
        }

        String sourceName() {
            return "voice_downlink";
        }
    }

    private static final class LegacyPlaybackFormat {
        final int sampleRate;
        final int channelCount;

        LegacyPlaybackFormat(int sampleRate, int channelCount) {
            this.sampleRate = sampleRate;
            this.channelCount = channelCount;
        }

        int channelMask() {
            return channelCount == 2 ? AudioFormat.CHANNEL_OUT_STEREO : AudioFormat.CHANNEL_OUT_MONO;
        }
    }

    private static final class PCM8kUpsampler {
        private final int factor;
        private final int channels;
        private int previous;
        private boolean initialized;

        PCM8kUpsampler(int targetRate, int targetChannels) {
            this.factor = Math.max(1, targetRate / SAMPLE_RATE);
            this.channels = targetChannels == 2 ? 2 : 1;
        }

        int outputMultiplier() {
            return factor * channels;
        }

        int convert(byte[] source, int count, byte[] target) {
            int out = 0;
            for (int index = 0; index + 1 < count; index += 2) {
                int current = (short) ((source[index] & 255) | (source[index + 1] << 8));
                if (!initialized) {
                    previous = current;
                    initialized = true;
                }
                for (int step = 1; step <= factor; step++) {
                    int sample = previous + (current - previous) * step / factor;
                    byte lo = (byte) sample;
                    byte hi = (byte) (sample >> 8);
                    target[out++] = lo;
                    target[out++] = hi;
                    if (channels == 2) {
                        target[out++] = lo;
                        target[out++] = hi;
                    }
                }
                previous = current;
            }
            return out;
        }
    }

    private static int downsampleTo8kMono(byte[] source, int count, int srcRate, int srcChannels, byte[] target) {
        int factor = Math.max(1, srcRate / SAMPLE_RATE);
        int ch = srcChannels == 2 ? 2 : 1;
        int denom = factor * ch;
        int bytesPerOutSample = denom * 2;
        int outSamples = Math.min(count / bytesPerOutSample, target.length / 2);
        int inOff = 0;
        int outOff = 0;
        for (int i = 0; i < outSamples; i++) {
            int sum = 0;
            for (int k = 0; k < denom; k++) {
                int s = (short) ((source[inOff] & 255) | (source[inOff + 1] << 8));
                sum += s;
                inOff += 2;
            }
            int avg = sum / denom;
            if (avg > 32767) avg = 32767;
            else if (avg < -32768) avg = -32768;
            target[outOff++] = (byte) avg;
            target[outOff++] = (byte) (avg >> 8);
        }
        return outOff;
    }

    private static boolean deviceSupportsValue(int[] values, int target) {
        if (values == null || values.length == 0) return true;
        for (int v : values) {
            if (v == target) return true;
        }
        return false;
    }

    private static boolean deviceListsValue(int[] values, int target) {
        if (values == null) return false;
        for (int v : values) {
            if (v == target) return true;
        }
        return false;
    }

    private static String intArrayText(int[] values) {
        if (values == null) return "null";
        if (values.length == 0) return "any";
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < values.length; i++) {
            if (i > 0) sb.append(',');
            sb.append(values[i]);
        }
        return sb.toString();
    }

    private static LegacyPlaybackFormat selectLegacyPlaybackFormat(AudioDeviceInfo telephonyTx, boolean redmi9) {
        if (telephonyTx == null) return new LegacyPlaybackFormat(SAMPLE_RATE, 1);
        int[] rates = telephonyTx.getSampleRates();
        int[] channels = telephonyTx.getChannelCounts();
        int[] encodings = telephonyTx.getEncodings();
        if (redmi9) {
            int rate = Redmi9PCMProfile.playbackRate(rates, channels, encodings);
            return new LegacyPlaybackFormat(rate, rate == 48000 ? 2 : 1);
        }
        CallChipset.Format selected = CHIP.choose(rates, channels, encodings);
        if (selected == null) throw new IllegalStateException("No convertible PCM16 Telephony TX format");
        return new LegacyPlaybackFormat(selected.rate(), selected.channels());
    }

    private static AudioRecord buildLegacyAudioRecord(int source, int sampleRate, int channelCount, int bufferBytes) {
        int channelMask = channelCount == 2 ? AudioFormat.CHANNEL_IN_STEREO : AudioFormat.CHANNEL_IN_MONO;
        try {
            AudioAttributes.Builder attrsBuilder = new AudioAttributes.Builder();
            AudioAttributes.Builder.class
                    .getMethod("setInternalCapturePreset", int.class)
                    .invoke(attrsBuilder, source);
            AudioRecord.Builder builder = new AudioRecord.Builder();
            AudioRecord.Builder.class
                    .getMethod("setAudioAttributes", AudioAttributes.class)
                    .invoke(builder, attrsBuilder.build());
            builder.setAudioFormat(new AudioFormat.Builder()
                    .setEncoding(ENCODING)
                    .setSampleRate(sampleRate)
                    .setChannelMask(channelMask)
                    .build());
            builder.setBufferSizeInBytes(bufferBytes);
            if (Build.VERSION.SDK_INT >= 30) {
                try {
                    builder.setPrivacySensitive(false);
                } catch (Throwable ignored) { }
            }
            android.content.Context ctx = legacyShellContext != null
                    ? legacyShellContext : PstnAudioEndpoints.shellContextBestEffort();
            if (ctx != null && Build.VERSION.SDK_INT >= 31) {
                try {
                    AudioRecord.Builder.class
                            .getMethod("setContext", android.content.Context.class)
                            .invoke(builder, ctx);
                } catch (Throwable ignored) { }
            }
            AudioRecord built = builder.build();
            if (built != null && built.getState() == AudioRecord.STATE_INITIALIZED) {
                return built;
            }
            if (built != null) {
                try { built.release(); } catch (RuntimeException ignored) { }
            }
        } catch (Throwable ignored) { }
        return new AudioRecord(source, sampleRate, channelMask, ENCODING, bufferBytes);
    }

    private static AudioTrack buildLegacyAudioTrack(
            AudioAttributes attributes,
            LegacyPlaybackFormat fmt,
            int bufferBytes,
            AudioDeviceInfo telephonyTx,
            PlaybackRoute playbackRoute) {
        AudioTrack.Builder builder = new AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(new AudioFormat.Builder()
                        .setEncoding(ENCODING)
                        .setSampleRate(fmt.sampleRate)
                        .setChannelMask(fmt.channelMask())
                        .build())
                .setBufferSizeInBytes(bufferBytes)
                .setTransferMode(AudioTrack.MODE_STREAM);
        android.content.Context ctx = legacyShellContext != null
                ? legacyShellContext : PstnAudioEndpoints.shellContextBestEffort();
        if (ctx != null && Build.VERSION.SDK_INT >= 31) {
            try {
                AudioTrack.Builder.class
                        .getMethod("setContext", android.content.Context.class)
                        .invoke(builder, ctx);
            } catch (Throwable ignored) { }
        }
        AudioTrack track = builder.build();
        if (playbackRoute == PlaybackRoute.TELEPHONY_DEVICE && telephonyTx != null) {
            track.setPreferredDevice(telephonyTx);
        }
        return track;
    }

    private static volatile boolean legacyUidOpGranted;
    private static final Object A11_PREWARM_LOCK = new Object();
    private static volatile long a11PrewarmedAtMs = 0L;
    private static volatile long a11PrewarmDoneAtMs = 0L;
    private static volatile boolean a11PrewarmInFlight = false;
    private static volatile long a11LightPrewarmedAtMs = 0L;
    private static volatile long a11PrewarmGeneration = 0L;
    private static volatile ScreenWakeLease a11PrewarmWakeLease;

    /**
     * Non-visual Android 11 prewarm during incoming ringing: refreshes AppOps, exempts
     * com.android.shell from Doze, and dismisses non-secure keyguard BEFORE the user taps Answer,
     * without launching HeapDumpActivity over CallScreenActivity.
     */
    private static void prewarmAndroid11LightAsync() {
        if (Build.VERSION.SDK_INT != 30 || Process.myUid() != 2000) return;
        long now = SystemClock.elapsedRealtime();
        synchronized (A11_PREWARM_LOCK) {
            if (now - a11LightPrewarmedAtMs < 5_000L) return;
            a11LightPrewarmedAtMs = now;
        }
        Thread t = new Thread(() -> {
            try {
                applyAndroid11RecordAudioAppOps();
                runShellCommandBounded(300L, "cmd", "deviceidle", "tempwhitelist", "-d", "20000", "com.android.shell");
                if (isAndroid11KeyguardLocked() && !isAndroid11KeyguardSecure()) {
                    runShellCommandBounded(400L, "wm", "dismiss-keyguard");
                }
            } catch (Throwable ignored) { }
        }, "itamas-a11-prewarm-light");
        t.setDaemon(true);
        t.start();
    }

    private static void prewarmAndroid11ForegroundAsync() {
        if (Build.VERSION.SDK_INT != 30 || Process.myUid() != 2000) return;
        long now = SystemClock.elapsedRealtime();
        final long gen;
        synchronized (A11_PREWARM_LOCK) {
            if (now - a11PrewarmedAtMs < 4_500L) return;
            a11PrewarmedAtMs = now;
            a11PrewarmDoneAtMs = 0L;
            a11PrewarmInFlight = true;
            gen = ++a11PrewarmGeneration;
        }
        Thread t = new Thread(() -> {
            try {
                ScreenWakeLease lease = ensureScreenAwakeForAndroid11();
                synchronized (A11_PREWARM_LOCK) {
                    if (a11PrewarmGeneration != gen) {
                        lease.close();
                        return;
                    }
                    if (a11PrewarmWakeLease != null) {
                        try { a11PrewarmWakeLease.close(); } catch (Throwable ignored) { }
                    }
                    a11PrewarmWakeLease = lease;
                }
                launchAndroid11ForegroundWorkaround();
                // Safety auto-cleanup if the call is never answered/connected within 14s
                Thread cleaner = new Thread(() -> {
                    try { Thread.sleep(14_000L); }
                    catch (InterruptedException ignored) { return; }
                    synchronized (A11_PREWARM_LOCK) {
                        if (a11PrewarmGeneration != gen) return;
                        a11PrewarmedAtMs = 0L;
                        a11PrewarmDoneAtMs = 0L;
                        a11PrewarmInFlight = false;
                        if (a11PrewarmWakeLease != null) {
                            try { a11PrewarmWakeLease.close(); } catch (Throwable ignored) { }
                            a11PrewarmWakeLease = null;
                        }
                    }
                    stopAndroid11ForegroundWorkaround();
                }, "itamas-a11-prewarm-ttl");
                cleaner.setDaemon(true);
                cleaner.start();
            } catch (Throwable ignored) {
            } finally {
                synchronized (A11_PREWARM_LOCK) {
                    if (a11PrewarmGeneration == gen) {
                        a11PrewarmInFlight = false;
                        a11PrewarmDoneAtMs = SystemClock.elapsedRealtime();
                    }
                }
            }
        }, "itamas-a11-prewarm");
        t.setDaemon(true);
        t.start();
    }

    private static void scheduleStopAndroid11ForegroundAsync(long delayMs) {
        if (Build.VERSION.SDK_INT != 30 || Process.myUid() != 2000) return;
        final long gen;
        synchronized (A11_PREWARM_LOCK) {
            a11PrewarmedAtMs = 0L;
            a11PrewarmDoneAtMs = 0L;
            a11PrewarmInFlight = false;
            gen = ++a11PrewarmGeneration;
        }
        Thread t = new Thread(() -> {
            if (delayMs > 0L) {
                try { Thread.sleep(delayMs); }
                catch (InterruptedException ignored) { return; }
            }
            ScreenWakeLease leaseToClose = null;
            synchronized (A11_PREWARM_LOCK) {
                if (a11PrewarmGeneration != gen) return;
                leaseToClose = a11PrewarmWakeLease;
                a11PrewarmWakeLease = null;
            }
            if (leaseToClose != null) {
                try { leaseToClose.close(); } catch (Throwable ignored) { }
            }
            stopAndroid11ForegroundWorkaround();
        }, "itamas-a11-fg-stop");
        t.setDaemon(true);
        t.start();
    }

    private static boolean runShellCommandBounded(long timeoutMs, String... command) {
        java.lang.Process proc = null;
        try {
            java.io.File devNull = new java.io.File("/dev/null");
            ProcessBuilder pb = new ProcessBuilder(command)
                    .redirectOutput(devNull)
                    .redirectError(devNull);
            proc = pb.start();
            boolean finished = proc.waitFor(timeoutMs, java.util.concurrent.TimeUnit.MILLISECONDS);
            if (!finished) {
                proc.destroyForcibly();
                return false;
            }
            return proc.exitValue() == 0;
        } catch (Throwable ignored) {
            if (proc != null) {
                try { proc.destroyForcibly(); } catch (Throwable ignored2) { }
            }
            return false;
        }
    }

    /**
     * On Android 11 (API 30), RECORD_AUDIO is enforced at the UID AppOp level (MODE_FOREGROUND).
     * Setting both --uid and package AppOps to allow lets uid=2000 record even when screen is off.
     */
    private static boolean applyAndroid11RecordAudioAppOps() {
        if (Build.VERSION.SDK_INT != 30 || Process.myUid() != 2000) return false;
        boolean uidOk = runShellCommandBounded(
                900L, "cmd", "appops", "set", "--uid", "2000", "RECORD_AUDIO", "allow");
        boolean uidPkgOk = runShellCommandBounded(
                700L, "cmd", "appops", "set", "--uid", "com.android.shell", "RECORD_AUDIO", "allow");
        runShellCommandBounded(
                700L, "cmd", "appops", "set", "com.android.shell", "RECORD_AUDIO", "allow");
        boolean granted = uidOk || uidPkgOk;
        legacyUidOpGranted = granted;
        return granted;
    }

    private static final class ScreenWakeLease implements AutoCloseable {
        final android.os.PowerManager.WakeLock wakeLock;
        final boolean wokeScreen;
        final boolean keyguardLocked;
        final boolean keyguardSecure;

        ScreenWakeLease(
                android.os.PowerManager.WakeLock wakeLock,
                boolean wokeScreen,
                boolean keyguardLocked,
                boolean keyguardSecure) {
            this.wakeLock = wakeLock;
            this.wokeScreen = wokeScreen;
            this.keyguardLocked = keyguardLocked;
            this.keyguardSecure = keyguardSecure;
        }

        @Override public void close() {
            if (wakeLock != null) {
                try {
                    if (wakeLock.isHeld()) wakeLock.release();
                } catch (Throwable ignored) { }
            }
        }
    }

    private static boolean isAndroid11KeyguardLocked() {
        try {
            android.content.Context ctx = legacyShellContext;
            if (ctx == null) return false;
            android.app.KeyguardManager km = ctx.getSystemService(android.app.KeyguardManager.class);
            return km != null && km.isKeyguardLocked();
        } catch (Throwable ignored) {
            return false;
        }
    }

    private static boolean isAndroid11KeyguardSecure() {
        try {
            android.content.Context ctx = legacyShellContext;
            if (ctx == null) return false;
            android.app.KeyguardManager km = ctx.getSystemService(android.app.KeyguardManager.class);
            return km != null && km.isKeyguardSecure();
        } catch (Throwable ignored) {
            return false;
        }
    }

    private static int currentLegacyAudioMode() {
        try {
            android.content.Context ctx = legacyShellContext;
            if (ctx == null) return -1;
            android.media.AudioManager am = ctx.getSystemService(android.media.AudioManager.class);
            return am != null ? am.getMode() : -1;
        } catch (Throwable ignored) {
            return -1;
        }
    }

    @SuppressWarnings("deprecation")
    private static ScreenWakeLease ensureScreenAwakeForAndroid11() {
        if (Build.VERSION.SDK_INT != 30 || Process.myUid() != 2000) {
            return new ScreenWakeLease(null, false, false, false);
        }
        android.os.PowerManager pm = null;
        android.app.KeyguardManager km = null;
        boolean wasInteractive = true;
        boolean keyguardLocked = false;
        boolean keyguardSecure = false;
        try {
            android.content.Context ctx = legacyShellContext;
            if (ctx != null) {
                pm = ctx.getSystemService(android.os.PowerManager.class);
                if (pm != null) wasInteractive = pm.isInteractive();
                km = ctx.getSystemService(android.app.KeyguardManager.class);
                if (km != null) {
                    keyguardLocked = km.isKeyguardLocked();
                    keyguardSecure = km.isKeyguardSecure();
                }
            }
        } catch (Throwable ignored) { }

        // Fast-return when awake AND either unlocked or locked with a secure PIN/Pattern
        // (where `wm dismiss-keyguard` cannot unlock and only wastes ~570ms per call).
        if (wasInteractive && (!keyguardLocked || keyguardSecure)) {
            return new ScreenWakeLease(null, false, keyguardLocked, keyguardSecure);
        }

        android.os.PowerManager.WakeLock wakeLock = null;
        boolean woke = !wasInteractive;
        if (!wasInteractive) {
            try {
                if (pm != null) {
                    wakeLock = pm.newWakeLock(
                            android.os.PowerManager.SCREEN_BRIGHT_WAKE_LOCK
                                    | android.os.PowerManager.ACQUIRE_CAUSES_WAKEUP,
                            "itamas:a11_call_fg");
                    wakeLock.setReferenceCounted(false);
                    wakeLock.acquire(5_500L);
                }
            } catch (Throwable ignored) {
                wakeLock = null;
            }
            boolean nowInteractive = false;
            try {
                if (pm != null) nowInteractive = pm.isInteractive();
            } catch (Throwable ignored) { }
            if (!nowInteractive) {
                runShellCommandBounded(500L, "input", "keyevent", "224"); // KEYCODE_WAKEUP
            }
        }
        if (keyguardLocked && !keyguardSecure) {
            runShellCommandBounded(400L, "wm", "dismiss-keyguard");
            try { Thread.sleep(60L); }
            catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
        }
        boolean stillLocked = keyguardLocked;
        try {
            if (km != null) stillLocked = km.isKeyguardLocked();
        } catch (Throwable ignored) { }
        return new ScreenWakeLease(wakeLock, woke, stillLocked || keyguardLocked, keyguardSecure);
    }

    /**
     * Launches com.android.shell/.HeapDumpActivity WITHOUT -W (so it never stalls waiting for
     * window draw on slow CPUs or dim displays), moving uid=2000 into UID_STATE_TOP.
     */
    private static boolean launchAndroid11ForegroundWorkaround() {
        if (Build.VERSION.SDK_INT != 30 || Process.myUid() != 2000) return false;
        boolean ok = runShellCommandBounded(
                1_000L,
                "cmd", "activity", "start",
                "--activity-no-animation",
                "-f", "0x14000000",
                "-n", "com.android.shell/.HeapDumpActivity");
        if (!ok) {
            ok = runShellCommandBounded(
                    900L,
                    "am", "start",
                    "--activity-no-animation",
                    "-f", "0x14000000",
                    "-n", "com.android.shell/.HeapDumpActivity");
        }
        return ok;
    }

    private static void stopAndroid11ForegroundWorkaround() {
        if (Build.VERSION.SDK_INT != 30 || Process.myUid() != 2000) return;
        if (!runShellCommandBounded(400L, "cmd", "activity", "force-stop", "com.android.shell")) {
            runShellCommandBounded(400L, "am", "force-stop", "com.android.shell");
        }
    }

    private static String sanitizeLegacyDiag(String raw) {
        if (raw == null || raw.isEmpty()) return "none";
        String clean = raw.replaceAll("[^A-Za-z0-9_.,:;/-]", "_");
        return clean.length() > 170 ? clean.substring(0, 170) : clean;
    }

    private static final class LegacySpecAttempt {
        final LegacyCaptureHandle handle;
        final String failReason;

        LegacySpecAttempt(LegacyCaptureHandle handle, String failReason) {
            this.handle = handle;
            this.failReason = failReason;
        }
    }

    private static LegacySpecAttempt tryOpenLegacySpec(
            int source, int rate, int ch, boolean bindRx, AudioDeviceInfo telephonyRx, long started) {
        int chMask = ch == 2 ? AudioFormat.CHANNEL_IN_STEREO : AudioFormat.CHANNEL_IN_MONO;
        int minBuf = AudioRecord.getMinBufferSize(rate, chMask, ENCODING);
        if (minBuf <= 0) {
            return new LegacySpecAttempt(null, "bad_buf");
        }
        int frameScale = Math.max(1, rate / SAMPLE_RATE) * ch;
        int bufBytes = Math.max(minBuf, BridgeProtocol.FRAME_BYTES * frameScale * 8);
        AudioRecord candidate = null;
        try {
            candidate = buildLegacyAudioRecord(source, rate, ch, bufBytes);
            if (candidate == null || candidate.getState() != AudioRecord.STATE_INITIALIZED) {
                if (candidate != null) {
                    try { candidate.release(); } catch (RuntimeException ignored) { }
                }
                return new LegacySpecAttempt(null, "init_fail");
            }
            if (bindRx && telephonyRx != null && !candidate.setPreferredDevice(telephonyRx)) {
                try { candidate.release(); } catch (RuntimeException ignored) { }
                return new LegacySpecAttempt(null, "rx_reject");
            }
            startRecordingCompat(candidate, started);
            if (awaitRecording(candidate, 80)) {
                return new LegacySpecAttempt(
                        new LegacyCaptureHandle(candidate, source, rate, ch, bindRx, bufBytes), null);
            }
            try {
                if (candidate.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) candidate.stop();
            } catch (RuntimeException ignored) { }
            try { candidate.release(); } catch (RuntimeException ignored) { }
            return new LegacySpecAttempt(null, "not_rec");
        } catch (Throwable err) {
            if (candidate != null) {
                try {
                    if (candidate.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) candidate.stop();
                } catch (RuntimeException ignored) { }
                try { candidate.release(); } catch (RuntimeException ignored) { }
            }
            return new LegacySpecAttempt(null, err.getClass().getSimpleName());
        }
    }

    /**
     * Two-tier Android 11-12 (API < 33) capture opener:
     *  - Tier 1: Direct capture using UID AppOps (--uid 2000 RECORD_AUDIO allow): < 50ms, zero popup,
     *    works even when the screen is off and PIN-locked.
     *  - Tier 2 (API 30 fallback): Wakes screen if sleeping, launches HeapDumpActivity without -W,
     *    and polls AudioRecord creation every 100ms up to 1.2s until UID_STATE_TOP takes effect.
     */
    private static LegacyCaptureHandle openLegacyCapture(
            AudioDeviceInfo telephonyRx, AudioDeviceInfo telephonyTx, long started) throws Exception {
        int[] rxRates = telephonyRx == null ? null : telephonyRx.getSampleRates();
        int[] rxChannels = telephonyRx == null ? null : telephonyRx.getChannelCounts();
        int[] txRates = telephonyTx == null ? null : telephonyTx.getSampleRates();
        int[] txChannels = telephonyTx == null ? null : telephonyTx.getChannelCounts();

        int primaryRxRate = deviceListsValue(rxRates, 8000) ? 8000
                : (deviceListsValue(rxRates, 16000) ? 16000
                : (deviceListsValue(rxRates, 48000) ? 48000 : 8000));
        int primaryRxCh = deviceSupportsValue(rxChannels, 1) ? 1
                : (deviceListsValue(rxChannels, 2) ? 2 : 1);

        java.util.List<int[]> candidates = new java.util.ArrayList<>();
        int[] cached = cachedLegacySpec;
        if (cached != null && cached.length == 4 && cached[0] == captureSource()) {
            addLegacyCandidate(candidates, cached[0], cached[1], cached[2], cached[3]);
        }
        int rxFlag = telephonyRx != null ? 1 : 0;
        if (Build.VERSION.SDK_INT >= 33) {
            // On Android 13+ Direct Telephony fallback, 8kHz PSTN redirection already produced zeros;
            // prefer wideband 16kHz / 48kHz VOICE_DOWNLINK capture first, then 8kHz & explicit telephonyRx.
            addLegacyCandidate(candidates, 3, 16000, 1, 0);
            addLegacyCandidate(candidates, 3, 48000, 1, 0);
            addLegacyCandidate(candidates, 3, 48000, 2, 0);
            addLegacyCandidate(candidates, 3, 8000, 1, 0);
            if (rxFlag == 1) addLegacyCandidate(candidates, 3, primaryRxRate, primaryRxCh, 1);
            if (rxFlag == 1) addLegacyCandidate(candidates, 3, 16000, 1, 1);
        } else {
            addLegacyCandidate(candidates, 3, 8000, 1, 0);
            // Downlink only. Prefer mono, then try vendor stereo modem formats.
            addLegacyCandidate(candidates, 3, 16000, 1, 0);
            addLegacyCandidate(candidates, 3, 48000, 1, 0);
            addLegacyCandidate(candidates, 3, 48000, 2, 0);
            if (rxFlag == 1) addLegacyCandidate(candidates, 3, primaryRxRate, primaryRxCh, 1);
            if (rxFlag == 1) addLegacyCandidate(candidates, 3, 16000, 1, 1);
        }

        int[] primarySpec = candidates.get(0);
        StringBuilder attemptsLog = new StringBuilder();

        // Tier 1: Zero-popup fast path (works with screen OFF/locked if UID AppOp is allow).
        LegacySpecAttempt fast = tryOpenLegacySpec(
                primarySpec[0], primarySpec[1], primarySpec[2], primarySpec[3] == 1, telephonyRx, started);
        if (fast.handle != null) {
            cachedLegacySpec = new int[] {primarySpec[0], primarySpec[1], primarySpec[2], primarySpec[3]};
            String selDiag = sanitizeLegacyDiag(
                    "ok:s" + primarySpec[0] + "/" + (primarySpec[1] / 1000) + "k/c" + primarySpec[2]
                            + (primarySpec[3] == 1 ? "/rx" : "/def")
                            + ",t1,uop=" + (legacyUidOpGranted ? 1 : 0)
                            + ",op=" + legacyResolvedOpPackage);
            emit(started, "legacy_capture_selected", Map.of(
                    "source", primarySpec[0],
                    "rate", primarySpec[1],
                    "channels", primarySpec[2],
                    "bind_rx", primarySpec[3] == 1,
                    "op_pkg", legacyResolvedOpPackage,
                    "legacy_diag", selDiag));
            return fast.handle;
        }
        appendAttempt(attemptsLog, primarySpec[0], primarySpec[1], primarySpec[2], primarySpec[3] == 1, "t1_" + fast.failReason);

        // Tier 2: If answer/dialing prewarm is already in-flight or just completed, skip duplicate
        // shell subprocesses (which previously added ~1.0-1.4s stall after STATE_ACTIVE) and poll
        // every 25ms until UID_STATE_TOP takes effect. Teardown runs async AFTER READY!
        long nowMs = SystemClock.elapsedRealtime();
        boolean prewarmInFlightNow = Build.VERSION.SDK_INT == 30
                && a11PrewarmInFlight && (nowMs - a11PrewarmedAtMs) < 3_000L;
        boolean recentlyPrewarmed = Build.VERSION.SDK_INT == 30
                && ((a11PrewarmDoneAtMs > 0L && (nowMs - a11PrewarmDoneAtMs) < 6_000L) || prewarmInFlightNow);
        boolean launchedFg = recentlyPrewarmed;
        boolean succeeded = false;
        try (ScreenWakeLease wakeLease = prewarmInFlightNow
                ? new ScreenWakeLease(null, false, isAndroid11KeyguardLocked(), isAndroid11KeyguardSecure())
                : ensureScreenAwakeForAndroid11()) {
            if (Build.VERSION.SDK_INT == 30 && Process.myUid() == 2000 && !recentlyPrewarmed) {
                launchedFg = launchAndroid11ForegroundWorkaround() || launchedFg;
            }
            try {
                String probeDiag = sanitizeLegacyDiag(
                        "op=" + legacyResolvedOpPackage
                                + ",pw=" + (recentlyPrewarmed ? 1 : 0)
                                + ",pwi=" + (prewarmInFlightNow ? 1 : 0)
                                + ",wk=" + (wakeLease.wokeScreen ? 1 : 0)
                                + ",kg=" + (wakeLease.keyguardLocked ? 1 : 0)
                                + ",sec=" + (wakeLease.keyguardSecure ? 1 : 0)
                                + ",am=" + currentLegacyAudioMode()
                                + ",fg=" + (launchedFg ? 1 : 0)
                                + ",rx=" + intArrayText(rxRates)
                                + ",tx=" + intArrayText(txRates));
                Map<String, Object> probeInfo = new LinkedHashMap<>();
                probeInfo.put("sdk", Build.VERSION.SDK_INT);
                probeInfo.put("op_pkg", legacyResolvedOpPackage);
                probeInfo.put("fg_workaround", launchedFg);
                probeInfo.put("woke_screen", wakeLease.wokeScreen);
                probeInfo.put("legacy_diag", probeDiag);
                emit(started, "legacy_audio_probe", probeInfo);

                // Fast poll (20ms) while in-flight prewarm / HeapDumpActivity & MODE_IN_CALL settle.
                int maxPolls = (Build.VERSION.SDK_INT == 30) ? 40 : 2;
                String lastPollErr = "none";
                for (int poll = 1; poll <= maxPolls; poll++) {
                    try { Thread.sleep(20L); }
                    catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
                    if (poll == 14 && Build.VERSION.SDK_INT == 30 && Process.myUid() == 2000) {
                        if (isAndroid11KeyguardLocked() && !isAndroid11KeyguardSecure()) {
                            runShellCommandBounded(350L, "wm", "dismiss-keyguard");
                        }
                        launchedFg = launchAndroid11ForegroundWorkaround() || launchedFg;
                    } else if (poll == 26 && Build.VERSION.SDK_INT == 30 && Process.myUid() == 2000) {
                        // Refresh UID AppOps and temporarily exempt shell from Doze before final polls.
                        applyAndroid11RecordAudioAppOps();
                        runShellCommandBounded(300L, "cmd", "deviceidle", "tempwhitelist", "-d", "20000", "com.android.shell");
                        if (isAndroid11KeyguardLocked() && !isAndroid11KeyguardSecure()) {
                            runShellCommandBounded(350L, "wm", "dismiss-keyguard");
                        }
                        launchedFg = launchAndroid11ForegroundWorkaround() || launchedFg;
                    }
                    LegacySpecAttempt attempt = tryOpenLegacySpec(
                            primarySpec[0], primarySpec[1], primarySpec[2], primarySpec[3] == 1, telephonyRx, started);
                    if (attempt.handle != null) {
                        cachedLegacySpec = new int[] {primarySpec[0], primarySpec[1], primarySpec[2], primarySpec[3]};
                        String selDiag = sanitizeLegacyDiag(
                                "ok:s" + primarySpec[0] + "/" + (primarySpec[1] / 1000) + "k/c" + primarySpec[2]
                                        + (primarySpec[3] == 1 ? "/rx" : "/def")
                                        + ",fg=" + (launchedFg ? 1 : 0)
                                        + ",pw=" + (recentlyPrewarmed ? 1 : 0)
                                        + ",wk=" + (wakeLease.wokeScreen ? 1 : 0)
                                        + ",kg=" + (wakeLease.keyguardLocked ? 1 : 0)
                                        + ",p=" + poll
                                        + ",op=" + legacyResolvedOpPackage);
                        emit(started, "legacy_capture_selected", Map.of(
                                "source", primarySpec[0],
                                "rate", primarySpec[1],
                                "channels", primarySpec[2],
                                "bind_rx", primarySpec[3] == 1,
                                "op_pkg", legacyResolvedOpPackage,
                                "legacy_diag", selDiag));
                        succeeded = true;
                        return attempt.handle;
                    }
                    lastPollErr = attempt.failReason;
                }
                appendAttempt(attemptsLog, primarySpec[0], primarySpec[1], primarySpec[2], primarySpec[3] == 1,
                        "p" + maxPolls + "_" + lastPollErr);

                // Try remaining fallback specs once each.
                for (int idx = 1; idx < candidates.size() && idx < 8; idx++) {
                    int[] spec = candidates.get(idx);
                    LegacySpecAttempt attempt = tryOpenLegacySpec(
                            spec[0], spec[1], spec[2], spec[3] == 1, telephonyRx, started);
                    if (attempt.handle != null) {
                        cachedLegacySpec = new int[] {spec[0], spec[1], spec[2], spec[3]};
                        String selDiag = sanitizeLegacyDiag(
                                "ok:s" + spec[0] + "/" + (spec[1] / 1000) + "k/c" + spec[2]
                                        + (spec[3] == 1 ? "/rx" : "/def")
                                        + ",fg=" + (launchedFg ? 1 : 0)
                                        + ",pw=" + (recentlyPrewarmed ? 1 : 0)
                                        + ",wk=" + (wakeLease.wokeScreen ? 1 : 0)
                                        + ",kg=" + (wakeLease.keyguardLocked ? 1 : 0)
                                        + ",op=" + legacyResolvedOpPackage);
                        emit(started, "legacy_capture_selected", Map.of(
                                "source", spec[0],
                                "rate", spec[1],
                                "channels", spec[2],
                                "bind_rx", spec[3] == 1,
                                "op_pkg", legacyResolvedOpPackage,
                                "legacy_diag", selDiag));
                        succeeded = true;
                        return attempt.handle;
                    }
                    appendAttempt(attemptsLog, spec[0], spec[1], spec[2], spec[3] == 1, attempt.failReason);
                }

                String failDiag = sanitizeLegacyDiag(
                        "fg=" + (launchedFg ? 1 : 0)
                                + ",pw=" + (recentlyPrewarmed ? 1 : 0)
                                + ",wk=" + (wakeLease.wokeScreen ? 1 : 0)
                                + ",kg=" + (isAndroid11KeyguardLocked() ? 1 : 0)
                                + ",sec=" + (wakeLease.keyguardSecure ? 1 : 0)
                                + ",am=" + currentLegacyAudioMode()
                                + ",uop=" + (legacyUidOpGranted ? 1 : 0)
                                + ",op=" + legacyResolvedOpPackage
                                + ";" + attemptsLog);
                emit(started, "legacy_capture_exhausted", Map.of(
                        "attempts", candidates.size(),
                        "op_pkg", legacyResolvedOpPackage,
                        "legacy_diag", failDiag));
                throw new IOException("VOICE_DOWNLINK AudioRecord did not start (" + attemptsLog + ")");
            } finally {
                if (launchedFg && !succeeded) {
                    // Defer cleanup by 5s so immediate handoff retries keep com.android.shell warm
                    // instead of force-stopping it right between retry attempts.
                    scheduleStopAndroid11ForegroundAsync(5_000L);
                }
            }
        }
    }

    private static void addLegacyCandidate(
            java.util.List<int[]> list, int source, int rate, int ch, int bindRx) {
        for (int[] existing : list) {
            if (existing[0] == source && existing[1] == rate && existing[2] == ch && existing[3] == bindRx) {
                return;
            }
        }
        list.add(new int[] {source, rate, ch, bindRx});
    }
    private static void appendAttempt(StringBuilder sb, int source, int rate, int ch, boolean bindRx, String reason) {
        if (sb.length() > 0) sb.append(';');
        if (sb.length() > 220) return;
        sb.append('s').append(source).append('/').append(rate / 1000).append("k/c").append(ch)
                .append(bindRx ? "/rx:" : "/def:").append(reason);
    }

    private static String safeMessage(Throwable error) {
        String message = error.getMessage();
        return message == null ? "" : message.replace('\n', ' ').replace('\r', ' ');
    }
}
