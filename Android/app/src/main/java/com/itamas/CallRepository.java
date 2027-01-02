package com.itamas;

import android.content.Context;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.telecom.Call;
import android.telecom.TelecomManager;
import android.telecom.VideoProfile;

import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

public final class CallRepository {
    private static final Map<String, Call> CALLS = new ConcurrentHashMap<>();
    private static final Map<Call, String> IDS = new ConcurrentHashMap<>();
    private static final java.util.Set<String> LOCAL_ANDROID_CALLS = ConcurrentHashMap.newKeySet();
    private static final java.util.Set<String> REMOTE_OWNED_CALLS = ConcurrentHashMap.newKeySet();
    private static volatile long pendingLocalDialAtMs = 0L;

    public static void markLocalDialPending() {
        pendingLocalDialAtMs = android.os.SystemClock.elapsedRealtime();
    }

    public static boolean consumeLocalDialPending() {
        long at = pendingLocalDialAtMs;
        if (at > 0L && (android.os.SystemClock.elapsedRealtime() - at) < 8_000L) {
            pendingLocalDialAtMs = 0L;
            return true;
        }
        return false;
    }

    private static final java.util.Set<String> REMOTE_ANSWER_INVOKED = ConcurrentHashMap.newKeySet();

    static boolean remoteAnswerInvoked(String id) { return REMOTE_ANSWER_INVOKED.contains(id); }

    public static synchronized void markLocalAndroidOwned(String callId) {
        if (callId == null || callId.isEmpty()) return;
        LOCAL_ANDROID_CALLS.add(callId);
        REMOTE_OWNED_CALLS.remove(callId);
        REMOTE_ANSWER_INVOKED.remove(callId);
    }

    public static synchronized void markRemoteOwned(String callId) {
        if (android.os.Build.VERSION.SDK_INT >= 33 && isLocallyOwnedOnAndroid(callId)) return;
        if (callId == null || callId.isEmpty()) return;
        LOCAL_ANDROID_CALLS.remove(callId);
        REMOTE_OWNED_CALLS.add(callId);
    }

    public static boolean isLocallyOwnedOnAndroid(String callId) {
        return callId != null && !callId.isEmpty() && LOCAL_ANDROID_CALLS.contains(callId);
    }

    /** Resolve relay placeholder IDs before opening or publishing the audio stream. */
    public static boolean resolvesToLocalCall(String id) {
        if (android.os.Build.VERSION.SDK_INT < 33) return false;
        String target = id != null && CALLS.containsKey(id) ? id : firstId();
        return isLocallyOwnedOnAndroid(target);
    }

    public static void cancelRemoteAnswer(String id) {
        REMOTE_ANSWER_INVOKED.remove(id);
        REMOTE_OWNED_CALLS.remove(id);
        iTamasInCallService.refreshAudioPolicy();
    }

    public static boolean isRemoteOwned(String callId) {
        return callId != null && !callId.isEmpty() && REMOTE_OWNED_CALLS.contains(callId);
    }

    public static long connectTimeMillis(String callId) {
        Call call = callId == null ? null : CALLS.get(callId);
        if (call == null || call.getDetails() == null) return 0L;
        return call.getDetails().getConnectTimeMillis();
    }
    private static final Object OUTGOING_LOCK = new Object();
    private static final java.util.Set<OutgoingCallObservation> OUTGOING =
            java.util.Collections.newSetFromMap(new java.util.WeakHashMap<>());

    static final EarlyMediaLeases EARLY_MEDIA = new EarlyMediaLeases(() -> System.nanoTime()/1_000_000L, CallRepository::earlyMediaEligible);
    static void revokeEarlyMedia(String id) { EARLY_MEDIA.revokeAndroid(id); }
    static void earlyMediaCallStateChanged(String id, int state) {
        // A dial receipt can precede repeated CONNECTING/details callbacks.
        // Keep its identity through setup; only DIALING may actually open PCM.
        if (!earlyMediaSetupState(state)) revokeEarlyMedia(id);
    }
    private static boolean earlyMediaSetupState(int state) {
        return state == Call.STATE_DIALING || state == Call.STATE_CONNECTING
            || state == Call.STATE_SELECT_PHONE_ACCOUNT;
    }
    private CallRepository() {}

    public static String add(Call call) {
        String id = UUID.randomUUID().toString();
        synchronized (OUTGOING_LOCK) {
            if (android.os.Build.VERSION.SDK_INT < 29) Hanofer.incoming(call);
            IDS.put(call, id);
            CALLS.put(id, call);
            var iterator = OUTGOING.iterator();
            while (iterator.hasNext()) {
                OutgoingCallObservation observation = iterator.next();
                if (System.nanoTime() >= observation.deadline || observation.created.size() >= 64) {
                    if (observation.created.size() >= 64) observation.overflow = true;
                    iterator.remove();
                } else observation.created.put(id, call);
            }
        }
        return id;
    }

    /** Capture creation identity before placeCall, independently of delayed network events. */
    static OutgoingCallObservation observeOutgoing(String number) {
        synchronized (OUTGOING_LOCK) {
            var observation = new OutgoingCallObservation(number);
            OUTGOING.add(observation);
            return observation;
        }
    }

    static final class OutgoingCallObservation implements AutoCloseable {
        private final String number;
        private final long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15);
        private final Map<String, Call> created = new java.util.LinkedHashMap<>();
        private boolean closed;
        private boolean overflow;

        private OutgoingCallObservation(String number) { this.number = number == null ? "" : number; }

        String matchingCallID() {
            synchronized (OUTGOING_LOCK) {
                if (System.nanoTime() >= deadline) OUTGOING.remove(this);
                if (closed || overflow || number.isBlank()) return "";
                String candidate = "";
                for (Map.Entry<String, Call> entry : created.entrySet()) {
                    Call.Details details = entry.getValue().getDetails();
                    if (details == null || (android.os.Build.VERSION.SDK_INT < 29 ? Hanofer.incoming(entry.getValue()) : details.getCallDirection() != Call.Details.DIRECTION_OUTGOING)
                            || details.getHandle() == null || !android.telephony.PhoneNumberUtils.compare(
                            details.getHandle().getSchemeSpecificPart(), number)) continue;
                    if (!candidate.isEmpty()) return "";
                    candidate = entry.getKey();
                }
                return candidate;
            }
        }

        @Override public void close() {
            synchronized (OUTGOING_LOCK) {
                closed = true;
                OUTGOING.remove(this);
                created.clear();
            }
        }
    }

    public static String id(Call call) {
        return IDS.getOrDefault(call, "");
    }

    public static void remove(Call call) {
        String id = IDS.remove(call);
        if (id != null) {
            CALLS.remove(id);
            REMOTE_ANSWER_INVOKED.remove(id);
            LOCAL_ANDROID_CALLS.remove(id);
            REMOTE_OWNED_CALLS.remove(id);
        }
    }

    public static String firstId() {
        return idForAction("end");
    }

    public static java.util.Set<String> callIDs() { return new java.util.HashSet<>(CALLS.keySet()); }

    public static String newOutgoingCallSince(java.util.Set<String> before, String number) {
        if (number == null || number.trim().isEmpty()) return "";
        String candidate = "";
        for (Map.Entry<String, Call> entry : CALLS.entrySet()) {
            int state = entry.getValue().getState();
            if (before.contains(entry.getKey()) || state == Call.STATE_DISCONNECTED || state == Call.STATE_DISCONNECTING) continue;
            Call.Details details = entry.getValue().getDetails();
            if (details == null || (android.os.Build.VERSION.SDK_INT < 29 ? Hanofer.incoming(entry.getValue()) : details.getCallDirection() != Call.Details.DIRECTION_OUTGOING)
                    || details.getHandle() == null || !android.telephony.PhoneNumberUtils.compare(
                            details.getHandle().getSchemeSpecificPart(), number)) continue;
            if (!candidate.isEmpty()) return "";
            candidate = entry.getKey();
        }
        return candidate;
    }

    static void disconnectRemote(String callID) { disconnect(callID, true); }

    public static void disconnect(String callID) { disconnect(callID, false); }

    private static void disconnect(String callID, boolean remote) {
        Call owned = CALLS.get(callID);
        if (owned == null) return;
        new Handler(Looper.getMainLooper()).post(() -> {
            if (remote && android.os.Build.VERSION.SDK_INT >= 33 && isLocallyOwnedOnAndroid(callID)) return;
            if (CALLS.get(callID) != owned || owned.getState() == Call.STATE_DISCONNECTED
                    || owned.getState() == Call.STATE_DISCONNECTING) return;
            try { owned.disconnect(); } catch (RuntimeException ignored) {}
        });
    }

    /** Only the one still-unconnected outgoing carrier call may expose early downlink. */
    public static boolean earlyMediaEligible(String callId) {
        Call call = CALLS.get(callId);
        if (call == null || CALLS.size() != 1) return false;
        int state = call.getState();
        if (!earlyMediaSetupState(state)) return false;
        Call.Details details = call.getDetails();
        return details != null && (android.os.Build.VERSION.SDK_INT < 29 ? !Hanofer.incoming(call) : details.getCallDirection() == Call.Details.DIRECTION_OUTGOING)
            && details.getConnectTimeMillis() == 0;
    }

    public static int state(String callId) {
        Call call = CALLS.get(callId);
        return call == null ? -1 : call.getState();
    }

    public static boolean isOutgoing(String callId) {
        Call call = CALLS.get(callId);
        Call.Details details = call == null ? null : call.getDetails();
        return details != null && (android.os.Build.VERSION.SDK_INT < 29 ? !Hanofer.incoming(call) : details.getCallDirection() == Call.Details.DIRECTION_OUTGOING);
    }

    public static boolean isIncoming(String callId) {
        Call call = CALLS.get(callId);
        if (call == null) return false;
        if (call.getState() == Call.STATE_RINGING) return true;
        Call.Details details = call.getDetails();
        return details != null && (android.os.Build.VERSION.SDK_INT < 29 ? Hanofer.incoming(call) : details.getCallDirection() == Call.Details.DIRECTION_INCOMING);
    }

    /** Privacy-safe Telecom state for feedback diagnostics; never includes numbers or IDs. */
    public static String diagnosticState() {
        for (Call call : CALLS.values()) {
            if (call.getState() == Call.STATE_ACTIVE) return "active";
            if (call.getState() == Call.STATE_RINGING) return "ringing";
            if (call.getState() == Call.STATE_DIALING) return "dialing";
            if (call.getState() == Call.STATE_HOLDING) return "holding";
        }
        return CALLS.isEmpty() ? "idle" : "disconnecting";
    }

    public static int slotIndex(Context context, String callId) {
        Call call = CALLS.get(callId);
        Call.Details details = call == null ? null : call.getDetails();
        return details == null ? -1 : DefaultCallAccount.slotIndex(context, details.getAccountHandle());
    }

    public static String number(String callId) {
        Call call = CALLS.get(callId);
        if (call == null || call.getDetails() == null || call.getDetails().getHandle() == null) return "";
        String value = call.getDetails().getHandle().getSchemeSpecificPart();
        return value == null ? "" : value;
    }

    public static String idForAction(String action) {
        int preferred = ("answer".equals(action) || "reject".equals(action))
                ? Call.STATE_RINGING : Call.STATE_ACTIVE;
        for (Map.Entry<String, Call> entry : CALLS.entrySet()) {
            if (entry.getValue().getState() == preferred) return entry.getKey();
        }
        if ("answer".equals(action)) return "";
        for (Map.Entry<String, Call> entry : CALLS.entrySet()) {
            int state = entry.getValue().getState();
            if (state != Call.STATE_DISCONNECTED && state != Call.STATE_DISCONNECTING) return entry.getKey();
        }
        return "";
    }

    static String idForPublishedAction(String action, String requestedID,
                                       String publishedID, String androidID) {
        if (requestedID == null || requestedID.isBlank()) return idForAction(action);
        if (!requestedID.equals(publishedID)) return "";
        Call call = CALLS.get(androidID);
        if (call == null) return "";
        int state = call.getState();
        if (state == Call.STATE_DISCONNECTED || state == Call.STATE_DISCONNECTING
                || ("answer".equals(action) && state != Call.STATE_RINGING
                    && state != Call.STATE_ACTIVE && state != Call.STATE_HOLDING)) return "";
        return androidID;
    }

    public static void disconnectAll() {
        new Handler(Looper.getMainLooper()).post(() -> {
            for (Call call : CALLS.values()) {
                try { call.disconnect(); }
                catch (RuntimeException ignored) {}
            }
        });
    }

    /** A Watch may claim only a still-ringing exact native instance, not take over an active call. */
    static ActionResult answerForWatch(String callID) {
        Call expected = CALLS.get(callID);
        if (expected == null) return ActionResult.failure("stale watch call");
        String error = TelecomInvocation.run(task -> new Handler(Looper.getMainLooper()).post(task), () -> {
            if (CALLS.get(callID) != expected || expected.getState() != Call.STATE_RINGING)
                throw new IllegalStateException("call answered elsewhere");
            expected.answer(VideoProfile.STATE_AUDIO_ONLY);
        }, 2_000L);
        return error.isEmpty() ? ActionResult.success() : ActionResult.failure(error);
    }

    public static ActionResult execute(Context context, AgentCommand command) {
        return execute(context, command, false, false);
    }

    public static ActionResult dispatchBluetoothAnswer(Context context, String requestId, String id) {
        return execute(context, new AgentCommand(requestId, "answer", id, ""), true, true);
    }

    static ActionResult executeGateway(Context context, AgentCommand command) {
        return execute(context, command, false, true);
    }

    private static ActionResult execute(Context context, AgentCommand command, boolean dispatchOnly,
                                        boolean remoteCommand) {
        if (!command.isSupported()) return ActionResult.failure("unsupported action");
        if ("dial".equals(command.action)) {
            if (command.number.isEmpty()) return ActionResult.failure("number missing");
            String error = TelecomInvocation.run(
                    task -> new Handler(Looper.getMainLooper()).post(task),
                    () -> context.getSystemService(TelecomManager.class).placeCall(
                            Uri.parse("tel:" + command.number), DefaultCallAccount.dialExtras(context, command.simAccount)),
                    2_000L);
            return error.isEmpty() ? ActionResult.success() : ActionResult.failure(error);
        }
        Call call = CALLS.get(command.callId);
        if (call == null) return ActionResult.failure("active call id mismatch");
        CountDownLatch invoked = new CountDownLatch(1);
		AtomicReference<Throwable> invocationError = new AtomicReference<>();
        Handler mainHandler = new Handler(Looper.getMainLooper());
        if (android.os.Build.VERSION.SDK_INT >= 33 && !remoteCommand
                && "answer".equals(command.action) && call.getState() == Call.STATE_RINGING) {
            markLocalAndroidOwned(command.callId);
            iTamasInCallService.refreshAudioPolicy();
        }
        boolean remoteIncoming = android.os.Build.VERSION.SDK_INT >= 33 && remoteCommand
                && "answer".equals(command.action) && (dispatchOnly || isRemoteOwned(command.callId))
                && call.getState() == Call.STATE_RINGING;
        Runnable telecomTask = () -> {
            try {
                if (remoteCommand && android.os.Build.VERSION.SDK_INT >= 33
                        && isLocallyOwnedOnAndroid(command.callId))
                    throw new IllegalStateException("answered_on_android");
                switch (command.action) {
                    case "answer" -> {
                        // A retry for this exact Telecom call must not re-answer or
                        // disturb the established audio route.
                        int state = call.getState();
                        if (state == Call.STATE_RINGING) {
                            if ((dispatchOnly || remoteIncoming) && (!isRemoteOwned(command.callId) || CALLS.get(command.callId) != call))
                                throw new IllegalStateException("answer ownership changed");
                            if (dispatchOnly || (remoteIncoming && android.os.Build.VERSION.SDK_INT >= 33))
                                iTamasInCallService.armBluetoothAnswer(command.callId);
                            if (remoteIncoming) REMOTE_ANSWER_INVOKED.add(command.callId);
                            try { call.answer(VideoProfile.STATE_AUDIO_ONLY); }
                            catch (RuntimeException error) {
                                if (remoteIncoming) REMOTE_ANSWER_INVOKED.remove(command.callId);
                                throw error;
                            }
                        }
                        else if (state != Call.STATE_ACTIVE && state != Call.STATE_HOLDING)
                            throw new IllegalStateException("call is not answerable");
                    }
                    case "reject" -> {
                        if (call.getState() == Call.STATE_RINGING) call.reject(false, null);
                        else call.disconnect();
                    }
                    case "end" -> call.disconnect();
                    case "dtmf" -> {
                        if (command.number.length() != 1) throw new IllegalArgumentException("DTMF digit missing");
                        call.playDtmfTone(command.number.charAt(0));
                        // Some ColorOS/Telecom stacks cancel a DTMF tone when
                        // stopDtmfTone() is called in the same main-thread turn.
                        // Let the tone reach the network before stopping it.
                        new Handler(Looper.getMainLooper()).postDelayed(() -> {
                            try { call.stopDtmfTone(); } catch (RuntimeException ignored) {}
                        }, 180);
                    }
                    default -> throw new IllegalArgumentException("unsupported action");
                }
			} catch (Throwable error) {
				invocationError.set(error);
            } finally {
                invoked.countDown();
            }
        };
        IncomingAnswerDispatch dispatch = new IncomingAnswerDispatch(telecomTask);
        if (remoteIncoming && android.os.Build.VERSION.SDK_INT < 33) {
            mainHandler.postAtFrontOfQueue(() -> {
                if (CALLS.get(command.callId) != call || call.getState() != Call.STATE_RINGING
                        || !isRemoteOwned(command.callId)) {
                    dispatch.release();
                    return;
                }
                long start = android.os.SystemClock.elapsedRealtime();
                Runnable fallback = () -> {
                    dispatch.release();
                    BridgeLog.info("answer_output_deadline continue_telecom=true");
                };
                mainHandler.postDelayed(fallback, IncomingAnswerDispatch.MAX_WAIT_MS);
                try {
                    iTamasInCallService.armBluetoothAnswer(command.callId);
                    ItamasBridgeManager.get(context).afterPendingOutput(() -> {
                        mainHandler.removeCallbacks(fallback);
                        dispatch.release();
                        BridgeLog.info("answer_output_worker_finished elapsed_ms="
                                + (android.os.SystemClock.elapsedRealtime() - start));
                    });
                } catch (RuntimeException unavailable) {
                    mainHandler.removeCallbacks(fallback);
                    dispatch.release();
                    BridgeLog.error("answer_output_unavailable", unavailable);
                }
            });
        } else if ("answer".equals(command.action)) {
            mainHandler.postAtFrontOfQueue(telecomTask);
        } else {
            mainHandler.post(telecomTask);
        }
        try {
            if (!invoked.await(2, TimeUnit.SECONDS)) {
                dispatch.cancel();
                return ActionResult.failure("Telecom invocation timeout");
            }
			if (invocationError.get() != null) {
				Throwable error = invocationError.get();
				return ActionResult.failure(error.getClass().getSimpleName() + ": " + error.getMessage());
			}
            // BLE reports activation independently through the Telecom state callback.
            if (dispatchOnly || "dtmf".equals(command.action)) return ActionResult.success();
            int expected = "answer".equals(command.action) ? Call.STATE_ACTIVE : Call.STATE_DISCONNECTED;
            long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
            while (System.nanoTime() < deadline) {
                if (call.getState() == expected
                        || (expected == Call.STATE_ACTIVE && call.getState() == Call.STATE_HOLDING)
                        || (expected == Call.STATE_DISCONNECTED && !IDS.containsKey(call))) {
                    return ActionResult.success();
                }
                if (expected == Call.STATE_ACTIVE && (call.getState() == Call.STATE_DISCONNECTED
                        || call.getState() == Call.STATE_DISCONNECTING || !IDS.containsKey(call))) {
                    return ActionResult.failure("call ended before answer was confirmed");
                }
                Thread.sleep(15);
            }
            // A few OEM Telecom implementations accept Call.disconnect() but
            // never deliver the terminal callback. Ask Telecom to end the same
            // call once before reporting failure; never reboot/restart audio.
            if ("end".equals(command.action) && !IDS.containsKey(call)) return ActionResult.success();
            if ("end".equals(command.action)) {
                if (remoteCommand && android.os.Build.VERSION.SDK_INT >= 33
                        && CALLS.keySet().stream().anyMatch(CallRepository::isLocallyOwnedOnAndroid))
                    return ActionResult.failure("local call protected");
                try {
                    TelecomManager telecom = context.getSystemService(TelecomManager.class);
                    if (telecom != null) {
                        java.lang.reflect.Method endCall =
                                TelecomManager.class.getMethod("endCall");
                        endCall.invoke(telecom);
                    }
                } catch (Exception ignored) {}
                long fallbackDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
                while (System.nanoTime() < fallbackDeadline) {
                    if (!IDS.containsKey(call) || call.getState() == Call.STATE_DISCONNECTED) {
                        return ActionResult.success();
                    }
                    Thread.sleep(50);
                }
            }
            return ActionResult.failure("Telecom state confirmation timeout");
        } catch (Exception error) {
            dispatch.cancel();
            return ActionResult.failure(error.getClass().getSimpleName() + ": " + error.getMessage());
        }
    }

    public static ActionResult executeRemote(
            Context context, String requestId, String action, String callId, String number) {
        return executeRemote(context, requestId, action, callId, number, "");
    }

    public static ActionResult executeRemote(
            Context context, String requestId, String action, String callId, String number,
            String simAccount) {
        if ("answer".equals(action)) {
            String targetId = (callId != null && !callId.isEmpty()) ? callId : idForAction("answer");
            if (targetId != null && !targetId.isEmpty()) {
                markRemoteOwned(targetId);
            }
        }
        return executeGateway(context, new AgentCommand(requestId, action, callId, number, "", simAccount));
    }

    public static final class ActionResult {
        public final boolean success;
        public final String error;

        ActionResult(boolean success, String error) {
            this.success = success;
            this.error = error;
        }

        static ActionResult success() { return new ActionResult(true, ""); }
        static ActionResult failure(String error) { return new ActionResult(false, error == null ? "unknown" : error); }
    }
}
