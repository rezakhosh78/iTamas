package com.itamas.bridge;

import android.content.AttributionSource;
import android.content.Context;
import android.content.ContextWrapper;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.os.Build;
import android.os.Process;
import java.lang.reflect.Constructor;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

/** System call-redirection endpoints, created with the shell attribution used by iTell. */
final class PstnAudioEndpoints implements AutoCloseable {
    private static final int CALL_REDIRECT_PSTN = 1;
    private static final int SCREEN = 4;
    private static final int MODE_CALL_REDIRECT = 5;
    private static volatile boolean supportsScreening;
    private volatile int selectedMode = MODE_CALL_REDIRECT;
    private volatile boolean alternateTried;
    private long cleanSinceNanos;
    private int liveSwitches;
    static boolean supportsAlternate() { return supportsScreening; }
    final java.util.concurrent.Semaphore changes = new java.util.concurrent.Semaphore(0);
    private final java.util.concurrent.atomic.AtomicBoolean captureFault = new java.util.concurrent.atomic.AtomicBoolean();

    boolean requestCaptureRepair() {
        if (!supportsScreening || alternateTried || !captureFault.compareAndSet(false, true)) return false;
        changes.release();
        return true;
    }

    int targetMode() { return selectedMode; }

    boolean canRebind() {
        return !deferModeRelease && selectedMode == MODE_CALL_REDIRECT && "builder".equals(apiKind);
    }

    // Called with PSTN_LIFECYCLE_LOCK held. The MTK modem patch can be stale
    // even when both streams report a valid route. Reset once as in build 432.
    private void rebindModem(AudioManager manager, Context context) throws Exception {
        synchronized (trackLock) {
            AudioTrack old = track;
            if (old == null || !canRebind()) return;
            AudioTrack fresh = null;
            try {
                old.pause();
                old.flush();
                zeroBuiltInVoiceOutputsCached();
                try {
                    manager.setMode(AudioManager.MODE_IN_CALL);
                    zeroBuiltInVoiceOutputsCached();
                    Thread.sleep(45L);
                } finally {
                    manager.setMode(MODE_CALL_REDIRECT);
                    zeroBuiltInVoiceOutputsCached();
                }
                requireRedirect();
                int size = recommendedTrackBuffer(AudioTrack.getMinBufferSize(SAMPLE_RATE,
                        AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT));
                fresh = buildUplinkTrack(context, format(AudioFormat.CHANNEL_OUT_MONO), size);
                fresh.play();
                CallRouteGuard.checkPlayback(fresh);
                track = fresh;
                fresh = null;
                try { old.release(); } catch (RuntimeException ignored) { }
            } finally {
                if (fresh != null) try { fresh.release(); } catch (RuntimeException ignored) { }
                if (track == old) {
                    requireRedirect();
                    old.play();
                }
            }
        }
    }

    private final java.util.concurrent.CountDownLatch firstWrite = new java.util.concurrent.CountDownLatch(1);
    private volatile long firstWriteMs = -1;
    void noteFirstWrite() {
        firstWriteMs = android.os.SystemClock.elapsedRealtime();
        firstWrite.countDown();
    }
    long awaitFirstWrite() throws InterruptedException {
        // Only the diagnostic worker waits. A blocked recorder must not disable mode recovery.
        firstWrite.await(100, TimeUnit.MILLISECONDS);
        return firstWriteMs;
    }
    long firstWriteTime() { return firstWriteMs; }
    private static final int VOICE_DOWNLINK = 3;
    private static final int USAGE_CALL_ASSISTANT = 17;
    private static final long EARLY_HANDOFF_POLL_MS = 500L;
    private static final long EARLY_HANDOFF_MAX_WAIT_MS = 90_000L;
    private static final long EARLY_HANDOFF_UNKNOWN_GRACE_MS = 5_000L;
    private static final long ACTIVE_CALL_RELEASE_POLL_MS = 300L;
    private static final long ACTIVE_CALL_RELEASE_MAX_WAIT_MS = 5_000L;
    private static final AtomicLong MODE_GENERATION = new AtomicLong();
    private static final ScheduledExecutorService MODE_RELEASER =
            Executors.newSingleThreadScheduledExecutor(r -> {
                Thread t = new Thread(r, "itamas-pstn-mode-release");
                t.setDaemon(true);
                return t;
            });
    private static final Object PSTN_LIFECYCLE_LOCK = new Object();
    private static volatile AudioManager shellManager;
    private static volatile Context shellContext;
    private static volatile boolean audioSystemVolResolved;
    private static volatile Method audioSystemVolMethod4;
    private static volatile Method audioSystemVolMethod3;
    static Context shellContextBestEffort() { return shellContext; }
    final Object trackLock = new Object();
    volatile AudioRecord record;
    volatile AudioTrack track;
    AudioTrack currentTrack() { return track; }
    final int initialMode;
    final int effectiveMode;
    final boolean modeRedirectApplied;
    final String modeRedirectError;
    final String apiKind;
    private AudioManager modeManager;
    private final long modeGeneration;
    private final boolean deferModeRelease;
    private boolean closed;

    private PstnAudioEndpoints(AudioRecord record, AudioTrack track) {
        this(record, track, null, 0L, false, -1, -1, false, "none", "helper");
    }

    private PstnAudioEndpoints(
            AudioRecord record,
            AudioTrack track,
            AudioManager modeManager,
            long modeGeneration,
            boolean deferModeRelease,
            int initialMode,
            int effectiveMode,
            boolean modeRedirectApplied,
            String modeRedirectError,
            String apiKind) {
        this.record = record;
        this.track = track;
        this.modeManager = modeManager;
        this.modeGeneration = modeGeneration;
        this.deferModeRelease = deferModeRelease;
        this.initialMode = initialMode;
        this.effectiveMode = effectiveMode;
        if (modeRedirectApplied && effectiveMode == SCREEN) {
            selectedMode = SCREEN;
        }
        this.modeRedirectApplied = modeRedirectApplied;
        this.modeRedirectError = modeRedirectError == null ? "none" : modeRedirectError;
        this.apiKind = apiKind == null ? "builder" : apiKind;
    }

    static Map<String, Object> probeFields() {
        Map<String, Object> fields = new LinkedHashMap<>();
        AudioManager manager = shellManager;
        if (Build.VERSION.SDK_INT < 33 || Process.myUid() != 2000 || manager == null) {
            fields.put("pstn_interceptable", "unsupported");
            fields.put("audio_mode", -1);
            return fields;
        }
        int mode = -1;
        try { mode = manager.getMode(); }
        catch (Exception | LinkageError ignored) { }
        fields.put("audio_mode", mode);
        try {
            boolean interceptable = Boolean.TRUE.equals(invoke(manager, "isPstnCallAudioInterceptable"));
            fields.put("pstn_interceptable", interceptable ? "yes" : "no");
        } catch (Exception | LinkageError error) {
            fields.put("pstn_interceptable", "error");
            fields.put("pstn_probe_error", error.getClass().getSimpleName());
        }
        return fields;
    }

    static PstnAudioEndpoints open() throws Exception {
        return open(false);
    }

    static PstnAudioEndpoints open(boolean receiveOnly) throws Exception {
        return open(receiveOnly, false);
    }

    static PstnAudioEndpoints open(boolean receiveOnly, boolean incomingCall) throws Exception {
        return open(receiveOnly, incomingCall, false);
    }

    static PstnAudioEndpoints open(boolean receiveOnly, boolean incomingCall, boolean screening) throws Exception {
        return open(receiveOnly, incomingCall, screening, false);
    }

    static PstnAudioEndpoints open(boolean receiveOnly, boolean incomingCall, boolean screening, boolean inject) throws Exception {
        return open(receiveOnly, incomingCall, screening, inject, false, null);
    }

    static PstnAudioEndpoints open(boolean receiveOnly, boolean incomingCall, boolean screening, boolean inject,
            boolean managerRx, android.media.AudioDeviceInfo explicitRxPort) throws Exception {
        if (Build.VERSION.SDK_INT < 33 || Process.myUid() != 2000)
            throw new UnsupportedOperationException("PSTN redirection requires Android 13+ shell");
        AudioManager manager = shellManager;
        Context context = shellContext;
        if (manager == null || context == null)
            throw new IllegalStateException("Shell audio context unavailable");
        synchronized (PSTN_LIFECYCLE_LOCK) {
            return openWithShellAttribution(manager, context, receiveOnly, incomingCall, screening, inject,
                    managerRx, explicitRxPort);
        }
    }

    /** Prepare this before accepting PCM clients so the framework mode listener has a looper. */
    static void prepareShellManager() throws Exception {
        if (Build.VERSION.SDK_INT < 33 || Process.myUid() != 2000) return;
        Class<?> activityThread = Class.forName("android.app.ActivityThread");
        Object thread = activityThread.getMethod("currentActivityThread").invoke(null);
        if (thread == null) thread = activityThread.getMethod("systemMain").invoke(null);
        Context system = (Context) activityThread.getMethod("getSystemContext").invoke(thread);
        Context shell = new ShellAudioContext(system.createPackageContext("com.android.shell", 0));
        Constructor<AudioManager> constructor = AudioManager.class.getDeclaredConstructor(Context.class);
        constructor.setAccessible(true);
        AudioManager manager = constructor.newInstance(shell);
        // Probe once while starting the helper, never wait on this in answer().
        try { supportsScreening = Boolean.TRUE.equals(invoke(manager, "isCallScreeningModeSupported")); }
        catch (Exception | LinkageError unavailable) { supportsScreening = false; }
        shellContext = shell;
        shellManager = manager;
    }

    /**
     * iTell sets the Builder context and redirection mode explicitly. The AudioManager convenience
     * methods create AudioRecord.Builder internally without this shell Context in app_process.
     */
    private static PstnAudioEndpoints openWithShellAttribution(
            AudioManager manager, Context context, boolean receiveOnly, boolean incomingCall, boolean screening, boolean inject,
            boolean managerRx, android.media.AudioDeviceInfo explicitRxPort) throws Exception {
        // Cancel any pending delayed MODE_NORMAL release from a just-ended early-media session.
        long myGeneration = MODE_GENERATION.incrementAndGet();
        if (!Boolean.TRUE.equals(invoke(manager, "isPstnCallAudioInterceptable")))
            throw new UnsupportedOperationException("PSTN redirection not supported by device");

        long openStartNanos = System.nanoTime();
        int initialMode = manager.getMode();
        boolean waitedForCallMode = (initialMode != 2 && initialMode != 4 && initialMode != 5);
        // When pre-started right after iPhone answers an incoming call, poll every 5ms (up to
        // 850ms) for Telecom to transition AudioManager from MODE_RINGTONE -> MODE_IN_CALL (2),
        // then immediately lock MODE_CALL_REDIRECT (5) so Android's physical mic & earpiece are
        // hardware-decoupled BEFORE STATE_ACTIVE finishes!
        boolean fastIncoming = Build.VERSION.SDK_INT >= 33 && incomingCall && !receiveOnly;
        long waitMs = fastIncoming ? 850L : 1_600L;
        long pollMs = receiveOnly ? 20L : 5L;
        long modeWaitDeadline = openStartNanos + TimeUnit.MILLISECONDS.toNanos(waitMs);
        while (initialMode != 2 && initialMode != 4 && initialMode != 5
                && System.nanoTime() < modeWaitDeadline) {
            try { Thread.sleep(pollMs); }
            catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                break;
            }
            initialMode = manager.getMode();
        }
        if (receiveOnly && initialMode != 2 && initialMode != 4 && initialMode != 5) {
            // Early media must not force MODE_CALL_REDIRECT before Telecom enters a call mode.
            throw new IllegalStateException("No active PSTN audio mode for early media: " + initialMode);
        }

        boolean ownsModeLock = false;
        boolean modeRedirectApplied = false;
        String modeRedirectError = "none";
        // The InCallService owns the temporary microphone mute until READY.
        // Never bounce through MODE_IN_CALL during an early-media handoff.
        int preferred = screening && supportsScreening && !receiveOnly ? SCREEN : MODE_CALL_REDIRECT;
        for (int attempt = 0; attempt < 2; attempt++) {
            int requested = attempt == 0 ? preferred : (preferred == SCREEN ? MODE_CALL_REDIRECT : SCREEN);
            if (requested == SCREEN && (!supportsScreening || receiveOnly)) break;
            try {
                manager.setMode(requested);
                ownsModeLock = true;
                modeRedirectApplied = manager.getMode() == requested;
                if (modeRedirectApplied) break;
            } catch (RuntimeException | LinkageError denied) {
                modeRedirectError = denied.getClass().getSimpleName();
            }
        }
        // For an answered full-duplex call, even if initialMode was momentarily 0 (MODE_NORMAL)
        // during a carrier/VoLTE handover or after an early-media stop, forcing MODE_CALL_REDIRECT
        // directly recovers PSTN redirection instead of falling back to silent legacy VOICE_DOWNLINK.
        if (!receiveOnly && initialMode != 2 && initialMode != 4 && initialMode != 5 && !modeRedirectApplied) {
            int postMode = initialMode;
            try { postMode = manager.getMode(); }
            catch (Exception | LinkageError ignored) { }
            if (postMode != 2 && postMode != 4 && postMode != 5) {
                throw new IllegalStateException("No active PSTN audio mode: " + initialMode + " (after redirect: " + postMode + ")");
            }
        }
        int effectiveMode = initialMode;
        try { effectiveMode = manager.getMode(); }
        catch (Exception | LinkageError ignored) { }
        if (modeRedirectApplied) {
            // LocalOutputMuteController owns capture gain and restoration. Reopening
            // PCM must never raise the global call volume on the active handset.
            try {
                if (manager.isSpeakerphoneOn()) manager.setSpeakerphoneOn(false);
            } catch (RuntimeException ignored) { }
            zeroBuiltInVoiceOutputsCached();
        }

        AudioRecord record = null;
        AudioTrack track = null;
        String apiKind = managerRx ? "manager_full" : explicitRxPort != null ? "telephony_rx" : inject ? "manager_tx" : "builder";
        try {
            AudioFormat inputFormat = format(AudioFormat.CHANNEL_IN_MONO);
            AudioFormat outputFormat = format(AudioFormat.CHANNEL_OUT_MONO);

            // Always use explicit Builders with ShellAudioContext + CALL_REDIRECT_PSTN (iTell openRedirection).
            // AudioManager's convenience getCallDownlinkExtractionAudioRecord() lacks this shell Context in
            // app_process and can return an initialized AudioRecord that fails at startRecording().
            int recordBuffer = recommendedRecordBuffer(
                    AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO,
                            AudioFormat.ENCODING_PCM_16BIT));
            int trackBuffer = recommendedTrackBuffer(
                    AudioTrack.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_OUT_MONO,
                            AudioFormat.ENCODING_PCM_16BIT));

            if (managerRx) {
                if (effectiveMode != MODE_CALL_REDIRECT && (!screening || effectiveMode != SCREEN))
                    throw new IllegalStateException("Redirect unavailable for manager RX");
                record = (AudioRecord) invoke(manager, "getCallDownlinkExtractionAudioRecord",
                        new Class<?>[] {AudioFormat.class}, inputFormat);
                if (record == null || record.getState() != AudioRecord.STATE_INITIALIZED)
                    throw new IllegalStateException("Manager downlink initialization failed");
            } else {
                AudioAttributes.Builder captureAttributes = new AudioAttributes.Builder();
                invoke(captureAttributes, "setInternalCapturePreset",
                        new Class<?>[] {int.class}, VOICE_DOWNLINK);
                AudioRecord.Builder recordBuilder = new AudioRecord.Builder();
                invoke(recordBuilder, "setAudioAttributes",
                        new Class<?>[] {AudioAttributes.class}, captureAttributes.build());
                recordBuilder.setAudioFormat(inputFormat).setBufferSizeInBytes(recordBuffer);
                setBuilderContext(recordBuilder, context);
                if (explicitRxPort == null) {
                    invoke(recordBuilder, "setCallRedirectionMode",
                            new Class<?>[] {int.class}, CALL_REDIRECT_PSTN);
                }
                record = recordBuilder.build();
                if (record == null || record.getState() != AudioRecord.STATE_INITIALIZED)
                    throw new IllegalStateException("PSTN downlink initialization failed");
                if (explicitRxPort != null) {
                    try { record.setPreferredDevice(explicitRxPort); } catch (Throwable ignored) { }
                }
            }
            // Do NOT attach microphone AcousticEchoCanceler to VOICE_DOWNLINK capture;
            // on Android 13-15 OEM HALs it can zero or suppress the remote caller's downlink voice.
            // Echo cancellation is handled cleanly by iOS VoiceProcessingIO on the iPhone side.

            // During receive-only early media (ringback), do not allocate or start an unused
            // CALL_REDIRECT_PSTN uplink AudioTrack; an empty playing track can stall OEM call mixers.
            if (!receiveOnly) {
                if (inject) {
                    if (effectiveMode != MODE_CALL_REDIRECT && (!screening || effectiveMode != SCREEN))
                        throw new IllegalStateException("Redirect unavailable");
                    track=(AudioTrack)invoke(manager,"getCallUplinkInjectionAudioTrack",
                            new Class<?>[]{AudioFormat.class}, outputFormat);
                    if (track==null || track.getState()!=AudioTrack.STATE_INITIALIZED)
                        throw new IllegalStateException("Injection unavailable");
                } else track = buildUplinkTrack(context, outputFormat, trackBuffer);
            }
            return new PstnAudioEndpoints(
                    record,
                    track,
                    ownsModeLock ? manager : null,
                    myGeneration,
                    receiveOnly,
                    initialMode,
                    effectiveMode,
                    modeRedirectApplied,
                    modeRedirectError,
                    apiKind);
        } catch (Exception | LinkageError error) {
            try {
                new PstnAudioEndpoints(
                        record,
                        track,
                        ownsModeLock ? manager : null,
                        myGeneration,
                        false,
                        initialMode,
                        effectiveMode,
                        modeRedirectApplied,
                        modeRedirectError,
                        apiKind).close();
            } catch (RuntimeException secondary) { error.addSuppressed(secondary); }
            throw error;
        }
    }

    private static final int SAMPLE_RATE = 8000;

    /** Test seam for the public AudioManager API boundary. Production uses the explicit builders. */
    static PstnAudioEndpoints open(Object manager) throws Exception {
        int mode = ((Number) invoke(manager, "getMode")).intValue();
        if (mode != 2 && mode != 4 && mode != 5)
            throw new IllegalStateException("No active PSTN audio mode");
        if (!Boolean.TRUE.equals(invoke(manager, "isPstnCallAudioInterceptable")))
            throw new UnsupportedOperationException("PSTN redirection not supported by device");
        AudioRecord record = null;
        AudioTrack track = null;
        AudioFormat input = format(AudioFormat.CHANNEL_IN_MONO);
        AudioFormat output = format(AudioFormat.CHANNEL_OUT_MONO);
        try {
            record = (AudioRecord) invoke(manager, "getCallDownlinkExtractionAudioRecord",
                    new Class<?>[] {AudioFormat.class}, input);
            if (record == null || record.getState() != AudioRecord.STATE_INITIALIZED)
                throw new IllegalStateException("PSTN downlink initialization failed");
            track = (AudioTrack) invoke(manager, "getCallUplinkInjectionAudioTrack",
                    new Class<?>[] {AudioFormat.class}, output);
            if (track == null || track.getState() != AudioTrack.STATE_INITIALIZED)
                throw new IllegalStateException("PSTN uplink initialization failed");
            return new PstnAudioEndpoints(record, track);
        } catch (Exception | LinkageError error) {
            try { new PstnAudioEndpoints(record, track).close(); }
            catch (RuntimeException secondary) { error.addSuppressed(secondary); }
            throw error;
        }
    }

    private static AudioTrack buildUplinkTrack(Context context, AudioFormat outputFormat, int trackBuffer) throws Exception {
        AudioAttributes.Builder injectionAttributes = new AudioAttributes.Builder()
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH);
        invoke(injectionAttributes, "setSystemUsage",
                new Class<?>[] {int.class}, USAGE_CALL_ASSISTANT);
        AudioTrack.Builder trackBuilder = new AudioTrack.Builder()
                .setAudioAttributes(injectionAttributes.build())
                .setAudioFormat(outputFormat)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setBufferSizeInBytes(trackBuffer);
        if (Build.VERSION.SDK_INT >= 26) {
            try { trackBuilder.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY); }
            catch (RuntimeException ignored) { }
        }
        setBuilderContext(trackBuilder, context);
        invoke(trackBuilder, "setCallRedirectionMode",
                new Class<?>[] {int.class}, CALL_REDIRECT_PSTN);
        AudioTrack built = trackBuilder.build();
        if (built == null || built.getState() != AudioTrack.STATE_INITIALIZED)
            throw new IllegalStateException("PSTN uplink initialization failed");
        if (Build.VERSION.SDK_INT >= 31) {
            try {
                int cap = built.getBufferCapacityInFrames();
                if (cap > 0) {
                    // 10ms start threshold for instant voice start + 80ms active buffer:
                    // absorbs normal 30-60ms BLE bursts with zero underruns while capping
                    // AudioFlinger uplink latency at <=80ms!
                    built.setStartThresholdInFrames(Math.min(cap, 80));
                    built.setBufferSizeInFrames(Math.min(cap, 640));
                }
            } catch (RuntimeException ignored) { }
        }
        // Do NOT call setPreferredDevice(TYPE_TELEPHONY) on CALL_REDIRECT_PSTN tracks:
        // on MediaTek/OEM HALs where TYPE_TELEPHONY only accepts 48kHz stereo ("conversion"),
        // overriding the preferred device bypasses AOSP's 8kHz mono PSTN redirection mixer.
        return built;
    }

    private static void zeroBuiltInVoiceOutputsCached() {
        if (!audioSystemVolResolved) {
            synchronized (PstnAudioEndpoints.class) {
                if (!audioSystemVolResolved) {
                    try {
                        Class<?> audioSystem = Class.forName("android.media.AudioSystem");
                        try {
                            audioSystemVolMethod4 = audioSystem.getMethod(
                                    "setStreamVolumeIndexAS", int.class, int.class, boolean.class, int.class);
                        } catch (Throwable ignored) { }
                        if (audioSystemVolMethod4 == null) {
                            try {
                                audioSystemVolMethod3 = audioSystem.getMethod(
                                        "setStreamVolumeIndexAS", int.class, int.class, int.class);
                            } catch (Throwable ignored) { }
                        }
                    } catch (Throwable ignored) { }
                    audioSystemVolResolved = true;
                }
            }
        }
        Method m4 = audioSystemVolMethod4;
        Method m3 = audioSystemVolMethod3;
        if (m4 == null && m3 == null) return;
        int[] devs = {1, 2, 0x400000};
        for (int dev : devs) {
            try {
                if (m4 != null) m4.invoke(null, AudioManager.STREAM_VOICE_CALL, 0, true, dev);
                else m3.invoke(null, AudioManager.STREAM_VOICE_CALL, 0, dev);
            } catch (Throwable ignored) { }
        }
    }

    private static void setBuilderContext(Object builder, Context context) throws Exception {
        invoke(builder, "setContext", new Class<?>[] {Context.class}, context);
    }

    private static int recommendedBuffer(int minBuffer, int sampleRate) {
        return Math.max(minBuffer, Math.max(BridgeProtocol.FRAME_BYTES * 10, sampleRate / 50 * 8));
    }

    /** 160 ms downlink capture buffer prevents AudioRecord underruns during long calls. */
    private static int recommendedRecordBuffer(int minBuffer) {
        return Math.max(minBuffer, BridgeProtocol.FRAME_BYTES * 8);
    }

    /** 80 ms uplink injection buffer: snappy iPhone->caller latency while absorbing BLE bursts. */
    private static int recommendedTrackBuffer(int minBuffer) {
        return Math.max(minBuffer, BridgeProtocol.FRAME_BYTES * 4);
    }

    private static AudioFormat format(int channels) {
        return new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(SAMPLE_RATE).setChannelMask(channels).build();
    }

    private static Object invoke(Object target, String method, Class<?>[] parameterTypes,
            Object... args) throws Exception {
        try {
            Method declared = target.getClass().getMethod(method, parameterTypes);
            return declared.invoke(target, args);
        } catch (InvocationTargetException error) {
            Throwable cause = error.getCause();
            if (cause instanceof Exception exception) throw exception;
            if (cause instanceof Error fatal) throw fatal;
            throw error;
        }
    }

    private static Object invoke(Object target, String method) throws Exception {
        return invoke(target, method, new Class<?>[0]);
    }

    private static final class ShellAudioContext extends ContextWrapper {
        private final AttributionSource source;

        ShellAudioContext(Context base) {
            super(base);
            source = new AttributionSource.Builder(Process.myUid())
                    .setPackageName("com.android.shell")
                    .build();
        }

        @Override public Context getApplicationContext() { return this; }
        @Override public AttributionSource getAttributionSource() { return source; }
        @Override public String getPackageName() { return "com.android.shell"; }
        @Override public String getOpPackageName() { return "com.android.shell"; }
        // Present on newer releases; kept without @Override so Android 13 can load this class.
        public int getDeviceId() { return 0; }
    }

    /**
     * Reopens ONLY the PSTN downlink AudioRecord in-place while keeping MODE_CALL_REDIRECT,
     * the live TCP socket, and the uplink AudioTrack untouched (eliminates 1.5s EOF + replay drops!).
     */
    AudioRecord reopenDownlinkRecord() throws Exception {
        return reopenDownlinkRecord(1, null);
    }

    AudioRecord reopenDownlinkRecord(int attempt, android.media.AudioDeviceInfo telephonyRx) throws Exception {
        synchronized (PSTN_LIFECYCLE_LOCK) {
            if (closed) throw new IllegalStateException("PSTN endpoints already closed");
            AudioManager manager = shellManager;
            Context context = shellContext;
            if (Build.VERSION.SDK_INT < 33 || Process.myUid() != 2000 || manager == null || context == null) {
                throw new UnsupportedOperationException("Shell PSTN context unavailable");
            }
            requireRedirect();
            AudioRecord previous = this.record;
            if (previous != null) {
                try {
                    if (previous.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) previous.stop();
                } catch (RuntimeException ignored) { }
                try { previous.release(); } catch (RuntimeException ignored) { }
            }
            if (attempt == CallChipset.REBIND_PSTN && canRebind()) rebindModem(manager, context);
            AudioFormat inputFormat = format(AudioFormat.CHANNEL_IN_MONO);
            if (attempt==3) {
                AudioRecord direct=(AudioRecord)invoke(manager,"getCallDownlinkExtractionAudioRecord",
                    new Class<?>[]{AudioFormat.class},inputFormat);
                if(direct==null||direct.getState()!=AudioRecord.STATE_INITIALIZED){
                    if(direct!=null)direct.release();
                    throw new IllegalStateException("Manager RX unavailable");
                }
                this.record=direct;
                return direct;
            }
            int recordBuffer = recommendedRecordBuffer(
                    AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO,
                            AudioFormat.ENCODING_PCM_16BIT));
            AudioAttributes.Builder captureAttributes = new AudioAttributes.Builder();
            int preset = VOICE_DOWNLINK;
            invoke(captureAttributes, "setInternalCapturePreset",
                    new Class<?>[] {int.class}, preset);
            AudioRecord.Builder recordBuilder = new AudioRecord.Builder();
            invoke(recordBuilder, "setAudioAttributes",
                    new Class<?>[] {AudioAttributes.class}, captureAttributes.build());
            recordBuilder.setAudioFormat(inputFormat).setBufferSizeInBytes(recordBuffer);
            setBuilderContext(recordBuilder, context);
            if (attempt != 2 || telephonyRx == null) {
                invoke(recordBuilder, "setCallRedirectionMode",
                        new Class<?>[] {int.class}, CALL_REDIRECT_PSTN);
            }
            AudioRecord fresh = recordBuilder.build();
            if (fresh == null || fresh.getState() != AudioRecord.STATE_INITIALIZED) {
                if (fresh != null) {
                    try { fresh.release(); } catch (RuntimeException ignored) { }
                }
                throw new IllegalStateException("PSTN downlink reopen initialization failed (attempt=" + attempt + ")");
            }
            if (attempt == 2 && telephonyRx != null) {
                try { fresh.setPreferredDevice(telephonyRx); } catch (Throwable ignored) { }
            }
            this.record = fresh;
            return fresh;
        }
    }

    // Called only by the existing mode guard after the bridge has sent READY.
    // A missing patch list never proves that a handset is isolated.
    void silenceLocalOutput() {
        synchronized (PSTN_LIFECYCLE_LOCK) {
            if (!closed && track != null && MODE_GENERATION.get() == modeGeneration)
                zeroBuiltInVoiceOutputsCached();
        }
    }

    void repairHandsetPath(int mask) {
        synchronized (PSTN_LIFECYCLE_LOCK) {
            boolean captureBlocked = captureFault.getAndSet(false);
            if (closed || track == null || modeManager == null
                    || MODE_GENERATION.get() != modeGeneration) return;
            if (mask <= 0 && !captureBlocked) {
                if (mask < 0) cleanSinceNanos = 0;
                else if (cleanSinceNanos == 0) cleanSinceNanos = System.nanoTime();
                else if (alternateTried && liveSwitches < 3 &&
                        System.nanoTime() - cleanSinceNanos >= 15_000_000_000L) alternateTried = false;
                return;
            }
            cleanSinceNanos = 0;
            if (mask > 0 && (mask & HandsetPatchProbe.OUTPUT) != 0) zeroBuiltInVoiceOutputsCached();
            if (alternateTried || !supportsScreening) return;
            int previous = selectedMode;
            int candidate = previous == SCREEN ? MODE_CALL_REDIRECT : SCREEN;
            try {
                if (modeManager.getMode() != previous) return;
                alternateTried = true;
                liveSwitches++;
                modeManager.setMode(candidate);
                if (modeManager.getMode() == candidate) {
                    selectedMode = candidate;
                    zeroBuiltInVoiceOutputsCached();
                } else {
                    modeManager.setMode(previous);
                }
            } catch (RuntimeException ignored) { /* requireRedirect checks ownership on the next event. */ }
        }
    }

    void requireRedirect() {
        synchronized (PSTN_LIFECYCLE_LOCK) {
            AudioManager manager = modeManager != null ? modeManager : shellManager;
            if (manager == null || closed || MODE_GENERATION.get() != modeGeneration)
                throw new IllegalStateException("PSTN owner changed");
            if (manager.getMode() == selectedMode) return;
            restoreRedirectIfOwned(manager);
            if (manager.getMode() != selectedMode)
                throw new IllegalStateException("PSTN redirect lost");
        }
    }

    void restoreRedirectIfOwned(AudioManager manager) {
        synchronized (PSTN_LIFECYCLE_LOCK) {
            if (closed || track == null || MODE_GENERATION.get() != modeGeneration) return;
            if (modeManager != null) manager = modeManager;
            int mode = manager.getMode();
            if (mode == selectedMode) return;
            if (mode != AudioManager.MODE_IN_CALL && !Boolean.TRUE.equals(isCallStillActive(shellContext))) return;
            manager.setMode(selectedMode);
            modeManager = manager;
            zeroBuiltInVoiceOutputsCached();
        }
    }

    @Override public void close() {
        synchronized (PSTN_LIFECYCLE_LOCK) {
            closeLocked();
        }
    }

    private synchronized void closeLocked() {
        if (closed) return;
        closed = true;
        try {
            try {
                AudioTrack liveTrack = this.track;
                if (liveTrack != null) {
                    try { if (liveTrack.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) liveTrack.stop(); }
                    catch (RuntimeException ignored) { }
                }
                synchronized (trackLock) {
                    AudioTrack cur = this.track;
                    this.track = null;
                    if (cur != null) {
                        try { if (cur.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) cur.stop(); }
                        finally { cur.release(); }
                    }
                }
            } finally {
                if (record != null) {
                    try { if (record.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) record.stop(); }
                    finally { record.release(); }
                }
            }
        } finally {
            if (modeManager != null && modeGeneration > 0L) {
                if (deferModeRelease) {
                    // Keep the redirect through the handoff. The next owner supersedes
                    // this generation; the existing release timer handles abandoned calls.
                    scheduleCallAwareModeRelease(
                            modeManager, modeGeneration, selectedMode, EARLY_HANDOFF_POLL_MS,
                            EARLY_HANDOFF_MAX_WAIT_MS, EARLY_HANDOFF_UNKNOWN_GRACE_MS);
                } else if (MODE_GENERATION.get() == modeGeneration) {
                    Boolean inCall = isCallStillActive(shellContext);
                    if (Boolean.TRUE.equals(inCall)) {
                        scheduleCallAwareModeRelease(
                                modeManager, modeGeneration, selectedMode, ACTIVE_CALL_RELEASE_POLL_MS,
                                ACTIVE_CALL_RELEASE_MAX_WAIT_MS, ACTIVE_CALL_RELEASE_POLL_MS);
                    } else {
                        try {
                            if (modeManager.getMode() == selectedMode) {
                                modeManager.setMode(AudioManager.MODE_NORMAL);
                            }
                        } catch (RuntimeException ignored) { }
                    }
                }
            }
        }
    }

    private static void scheduleCallAwareModeRelease(
            AudioManager targetManager,
            long expectedGeneration, int expectedMode,
            long pollMs,
            long maxWaitMs,
            long unknownGraceMs) {
        final long startNanos = System.nanoTime();
        final long maxWaitNanos = TimeUnit.MILLISECONDS.toNanos(maxWaitMs);
        final long unknownGraceNanos = TimeUnit.MILLISECONDS.toNanos(unknownGraceMs);
        final Runnable[] step = new Runnable[1];
        step[0] = () -> {
            if (MODE_GENERATION.get() != expectedGeneration) return;
            long elapsed = System.nanoTime() - startNanos;
            Boolean inCall = isCallStillActive(shellContext);
            if (Boolean.FALSE.equals(inCall)) {
                try {
                    if (targetManager.getMode() == expectedMode) {
                        targetManager.setMode(AudioManager.MODE_NORMAL);
                    }
                } catch (RuntimeException ignored) { }
                return;
            }
            if (inCall == null) {
                if (elapsed >= unknownGraceNanos) {
                    try {
                        // Never overwrite Telecom's MODE_IN_CALL if call state could not be read.
                        if (targetManager.getMode() == expectedMode) {
                            targetManager.setMode(AudioManager.MODE_NORMAL);
                        }
                    } catch (RuntimeException ignored) { }
                    return;
                }
            } else if (elapsed >= maxWaitNanos) {
                // Safety bound so MODE_CALL_REDIRECT cannot leak indefinitely if Telecom sticks.
                try {
                    if (targetManager.getMode() == expectedMode) {
                        targetManager.setMode(AudioManager.MODE_NORMAL);
                    }
                } catch (RuntimeException ignored) { }
                return;
            }
            try {
                MODE_RELEASER.schedule(step[0], pollMs, TimeUnit.MILLISECONDS);
            } catch (RuntimeException ignored) { }
        };
        try {
            MODE_RELEASER.schedule(step[0], pollMs, TimeUnit.MILLISECONDS);
        } catch (RuntimeException rejected) {
            if (MODE_GENERATION.get() == expectedGeneration && Boolean.FALSE.equals(isCallStillActive(shellContext))) {
                try { if (targetManager.getMode() == expectedMode) targetManager.setMode(AudioManager.MODE_NORMAL); }
                catch (RuntimeException ignored) { }
            }
        }
    }

    /**
     * Queries Android Telecom/Telephony from the shell context to determine whether a carrier
     * call is still dialing, ringing, or active. Returns null if the state cannot be queried.
     */
    private static Boolean isCallStillActive(Context context) {
        if (context == null) return null;
        try {
            android.telecom.TelecomManager telecom = context.getSystemService(android.telecom.TelecomManager.class);
            if (telecom != null) {
                return telecom.isInCall();
            }
        } catch (Throwable ignored) { }
        try {
            android.telephony.TelephonyManager telephony = context.getSystemService(android.telephony.TelephonyManager.class);
            if (telephony != null) {
                return telephony.getCallState() != android.telephony.TelephonyManager.CALL_STATE_IDLE;
            }
        } catch (Throwable ignored) { }
        return null;
    }
}
