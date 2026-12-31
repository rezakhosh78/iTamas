package com.itamas;

import android.content.Intent;
import android.net.Uri;
import android.telecom.Call;
import android.telecom.DisconnectCause;
import android.telecom.InCallService;
import android.os.Handler;
import android.os.Looper;

import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicLong;

public final class iTamasInCallService extends InCallService {
    private static volatile iTamasInCallService instance;
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private final ExecutorService network = Executors.newSingleThreadExecutor();
    private final Map<Call, Call.Callback> callbacks = new ConcurrentHashMap<>();
	private final Map<Call, String> callStates = new ConcurrentHashMap<>();
    private final AtomicLong events = new AtomicLong();
    private final CallEventDeduplicator deduplicator = new CallEventDeduplicator();
	private LocalCallAudioController localAudio;

    private final RemoteOutputTail outputTail = new RemoteOutputTail();
    private long scheduledTailDeadline;
    private boolean remoteMicMutedByService;
    private boolean android13PreRedirectMicMuted;
    private long releaseMuteUntil;
    private String lastSleptCallId = "";
    private boolean remoteAnswerPending;
    private String lastActiveReassertCallId = "";
    private volatile String pstnMediaActiveCallId = "";
    private int lastAudioRoute = -1;
    private final CallProximity proximity = new CallProximity();
    private android.os.PowerManager.WakeLock incomingWake;
    private boolean localConversation;

    private void updateProximity(boolean earpiece) {
        if (instance == this) {
            proximity.update(getSystemService(android.os.PowerManager.class), localConversation, earpiece);
        }
    }

    private boolean usingEarpiece() {
        try {
            if (android.os.Build.VERSION.SDK_INT >= 34) {
                android.telecom.CallEndpoint endpoint = getCurrentCallEndpoint();
                if (endpoint != null) return endpoint.getEndpointType() == android.telecom.CallEndpoint.TYPE_EARPIECE;
            }
            android.telecom.CallAudioState audio = getCallAudioState();
            if (audio != null) return audio.getRoute() == android.telecom.CallAudioState.ROUTE_EARPIECE;
        } catch (RuntimeException ignored) { }
        return lastAudioRoute == android.telecom.CallAudioState.ROUTE_EARPIECE;
    }

    private void releaseIncomingWake() {
        android.os.PowerManager.WakeLock wake = incomingWake;
        incomingWake = null;
        try { if (wake != null && wake.isHeld()) wake.release(); }
        catch (RuntimeException ignored) { }
    }
    private boolean legacyLocalSilenceActive = false;
    private int legacySavedVoiceVolume = -1;
    private boolean legacySavedVoiceMuted = false;
    private long legacySilenceRestoreGen = 0L;
    private static final Object MMI_LOCK = new Object();
    private static volatile String lastMmiMessage = "";
    private static volatile long lastMmiMessageAtMs = 0L;
    private static java.util.concurrent.CountDownLatch mmiWaitLatch;
    private final java.util.Set<Call> mmiCalls = java.util.Collections.newSetFromMap(new ConcurrentHashMap<>());

    public static void beginMmiWait() {
        synchronized (MMI_LOCK) {
            lastMmiMessage = "";
            lastMmiMessageAtMs = 0L;
            mmiWaitLatch = new java.util.concurrent.CountDownLatch(1);
        }
    }

    public static String consumeRecentMmiMessage() {
        synchronized (MMI_LOCK) {
            if (lastMmiMessage != null && !lastMmiMessage.isEmpty()
                    && (android.os.SystemClock.elapsedRealtime() - lastMmiMessageAtMs) < 15_000L) {
                String msg = lastMmiMessage;
                lastMmiMessage = "";
                return msg;
            }
            return "";
        }
    }

    public static String awaitMmiMessage(long timeoutMs) {
        java.util.concurrent.CountDownLatch latch;
        synchronized (MMI_LOCK) {
            String already = consumeRecentMmiMessage();
            if (!already.isEmpty()) return already;
            latch = mmiWaitLatch;
        }
        if (latch == null) return "";
        try {
            latch.await(Math.max(100L, timeoutMs), java.util.concurrent.TimeUnit.MILLISECONDS);
        } catch (InterruptedException ie) {
            Thread.currentThread().interrupt();
        }
        return consumeRecentMmiMessage();
    }

    private static void publishMmiFromDisconnect(Call call) {
        if (call == null) return;
        try {
            Call.Details details = call.getDetails();
            DisconnectCause dc = details == null ? null : details.getDisconnectCause();
            if (dc == null) return;
            String desc = dc.getDescription() == null ? "" : dc.getDescription().toString().trim();
            String label = dc.getLabel() == null ? "" : dc.getLabel().toString().trim();
            String reason = dc.getReason() == null ? "" : dc.getReason().trim();
            String best = !desc.isEmpty() ? desc : (!label.isEmpty() ? label : "");
            if (best.isEmpty() && !reason.isEmpty()
                    && !reason.equalsIgnoreCase("NORMAL") && !reason.equalsIgnoreCase("LOCAL")) {
                best = reason;
            }
            if (best.isEmpty()) return;
            synchronized (MMI_LOCK) {
                lastMmiMessage = best;
                lastMmiMessageAtMs = android.os.SystemClock.elapsedRealtime();
                if (mmiWaitLatch != null) mmiWaitLatch.countDown();
            }
        } catch (Throwable ignored) { }
    }

    private static boolean isMmiOrUssdCall(Call call) {
        if (call == null) return false;
        try {
            Call.Details details = call.getDetails();
            Uri handle = details == null ? null : details.getHandle();
            String raw = handle == null ? "" : handle.getSchemeSpecificPart();
            if (raw == null) return false;
            String trimmed = raw.trim();
            return !trimmed.isEmpty() && (trimmed.endsWith("#") || trimmed.startsWith("*#")
                    || trimmed.startsWith("**") || trimmed.startsWith("##"));
        } catch (Throwable ignored) {
            return false;
        }
    }

    @android.annotation.TargetApi(34)
    @Override public void onCallEndpointChanged(android.telecom.CallEndpoint endpoint) {
        super.onCallEndpointChanged(endpoint);
        updateProximity(endpoint != null && endpoint.getEndpointType() == android.telecom.CallEndpoint.TYPE_EARPIECE);
        // Telecom can deliver endpoint transitions without the old CallAudioState callback.
        if (instance != this || localAudio == null || callStates.size() != 1
                || pstnMediaActiveCallId.isEmpty()) return;
        String id = CallRepository.id(callStates.keySet().iterator().next());
        if (id.equals(pstnMediaActiveCallId) && CallRepository.isRemoteOwned(id)
                && !CallRepository.isLocallyOwnedOnAndroid(id)) {
            localAudio.forceReassertIfSilencing();
        }
    }

    @Override public void onCallAudioStateChanged(android.telecom.CallAudioState state) {
        super.onCallAudioStateChanged(state);
        if (state != null) updateProximity(state.getRoute() == android.telecom.CallAudioState.ROUTE_EARPIECE);
        if (instance != this || localAudio == null) return;
        boolean usesPstnRedirection = android.os.Build.VERSION.SDK_INT >= 33;
        boolean redirectReady = usesPstnRedirection
                && !pstnMediaActiveCallId.isEmpty();
        boolean micUnexpectedlyUnmuted = !usesPstnRedirection && remoteMicMutedByService
                && state != null && !state.isMuted();
        // On Android 13+, never let a stale Telecom mute silence CALL_REDIRECT_PSTN uplink.
        boolean lateMute = redirectReady && state != null && state.isMuted()
                && (remoteMicMutedByService || releaseMuteUntil > 0L);
        boolean speakerActive = state != null && state.getRoute() == android.telecom.CallAudioState.ROUTE_SPEAKER;
        boolean virtualHeadsetReady = state != null
                && (state.getSupportedRouteMask() & android.telecom.CallAudioState.ROUTE_WIRED_HEADSET) != 0
                && state.getRoute() != android.telecom.CallAudioState.ROUTE_WIRED_HEADSET;
        if (state != null && state.getRoute() == lastAudioRoute && !micUnexpectedlyUnmuted
                && !speakerActive && !virtualHeadsetReady && !lateMute) return;
        boolean remoteRouteChanged = usesPstnRedirection && state != null
                && lastAudioRoute != state.getRoute();
        if (state != null) lastAudioRoute = state.getRoute();
        if (micUnexpectedlyUnmuted) {
            try { setMuted(true); } catch (RuntimeException ignored) { }
            if (android.os.Build.VERSION.SDK_INT < 33) {
                localAudio.setMicMuted(true);
            }
            BridgeLog.info("local_mic_remuted_after_audio_state_change");
        }
        updateLocalAudioPolicy();
        // Reassert privileged output silence on speaker leak, or on Android 10-12
        // when virtual headset route appears. On Android 13+, avoid redundant IPC
        // during incoming answer that contends with MODE_CALL_REDIRECT startup.
        if (!usesPstnRedirection && legacyLocalSilenceActive) {
            applyImmediateLegacyLocalSilence();
        }
        if (remoteRouteChanged && callStates.size() == 1
                && (remoteAnswerPending || !pstnMediaActiveCallId.isEmpty())) {
            String id = CallRepository.id(callStates.keySet().iterator().next());
            if (CallRepository.isRemoteOwned(id) && !CallRepository.isLocallyOwnedOnAndroid(id)) {
                // A route change can reset per-device indices within the normal throttle window.
                localAudio.forceReassertIfSilencing();
                BridgeLog.info("remote_route_reassert route=" + state.getRoute());
                return;
            }
        }
        if (speakerActive || (!usesPstnRedirection && virtualHeadsetReady)) {
            localAudio.reassertIfSilencing();
        }
    }

    @Override
    public void onCallAdded(Call call) {
        super.onCallAdded(call);
		instance = this;
		if (localAudio == null) localAudio = new LocalCallAudioController(this);
        // Never treat MMI/USSD/Call-Forwarding codes (*141#, **21*...#, *#21#, ##002#) as voice calls!
        // Launching CallScreenActivity over them hides system USSD dialogs and breaks Call Forwarding.
        if (isMmiOrUssdCall(call)) {
            mmiCalls.add(call);
            Call.Callback mmiCb = new Call.Callback() {
                @Override public void onStateChanged(Call changed, int state) {
                    if (state == Call.STATE_SELECT_PHONE_ACCOUNT) {
                        android.telecom.PhoneAccountHandle chosen = DefaultCallAccount.resolveDefaultDialHandle(iTamasInCallService.this);
                        if (chosen != null) {
                            try { changed.phoneAccountSelected(chosen, false); } catch (RuntimeException ignored) { }
                        }
                    } else if (state == Call.STATE_DISCONNECTED) {
                        publishMmiFromDisconnect(changed);
                    }
                }
                @Override public void onDetailsChanged(Call changed, Call.Details details) {
                    if (changed.getState() == Call.STATE_DISCONNECTED) {
                        publishMmiFromDisconnect(changed);
                    }
                }
            };
            callbacks.put(call, mmiCb);
            call.registerCallback(mmiCb);
            if (call.getState() == Call.STATE_SELECT_PHONE_ACCOUNT) {
                android.telecom.PhoneAccountHandle chosen = DefaultCallAccount.resolveDefaultDialHandle(this);
                if (chosen != null) {
                    try { call.phoneAccountSelected(chosen, false); } catch (RuntimeException ignored) { }
                }
            }
            if (call.getState() == Call.STATE_DISCONNECTED) {
                publishMmiFromDisconnect(call);
            }
            return;
        }
        String callId = CallRepository.add(call);
        BridgeLog.info("telecom_call_added call_id=" + DebugRedactor.safeIdentifier(callId)
                + " direction=" + direction(call) + " state=" + TelecomStateMapper.toWireState(call.getState()));
        Call.Callback callback = new Call.Callback() {
            @Override public void onStateChanged(Call changed, int state) { emit(changed, state); }
            @Override public void onDetailsChanged(Call changed, Call.Details details) { emit(changed, changed.getState()); }
        };
        callbacks.put(call, callback);
        call.registerCallback(callback);
        if (call.getState() == Call.STATE_SELECT_PHONE_ACCOUNT) {
            android.telecom.PhoneAccountHandle chosen = DefaultCallAccount.resolveDefaultDialHandle(this);
            if (chosen != null) {
                try { call.phoneAccountSelected(chosen, false); } catch (RuntimeException ignored) { }
            }
        }
        MAIN.post(() -> {
            try { StandaloneAgentService.start(getApplicationContext()); } catch (RuntimeException ignored) { }
        });
        String dir = direction(call);
        if ("outgoing".equals(dir)) {
            boolean localDial = CallRepository.consumeLocalDialPending()
                    || (!CallRepository.isRemoteOwned(callId)
                    && !RemoteAudioSessionRegistry.ownsCall(callId)
                    && !com.itamas.voble.VoBLEGatewayService.hasPendingRemoteDial()
                    && !RemoteRelayBridge.hasPendingRemoteDial());
            if (localDial) {
                CallRepository.markLocalAndroidOwned(callId);
            }
        }
        emit(call, call.getState());
        if ("incoming".equals(dir) && call.getState() == Call.STATE_RINGING) {
            if (AppConfig.keepScreenOffInCalls(this)) {
                BridgeLog.info("incoming_screen_sleep_scheduled call_id=" + DebugRedactor.safeIdentifier(callId));
                scheduleKeepScreenOffForCall(callId, 280L, 900L);
            } else if (AppConfig.shouldShowIncomingCallScreen(this)) {
                wakeScreenForIncomingCallIfNeeded();
                showFullScreenIncoming(callId);
            } else {
                BridgeLog.info("incoming_full_screen_suppressed mode=" + AppConfig.incomingCallScreenMode(this));
            }
        } else if ("outgoing".equals(dir) && CallRepository.isLocallyOwnedOnAndroid(callId)) {
            showFullScreenIncoming(callId);
        }
    }

    @Override
    public void onCallRemoved(Call call) {
        if (mmiCalls.remove(call) || isMmiOrUssdCall(call)) {
            publishMmiFromDisconnect(call);
            Call.Callback mmiCb = callbacks.remove(call);
            if (mmiCb != null) {
                try { call.unregisterCallback(mmiCb); } catch (RuntimeException ignored) { }
            }
            super.onCallRemoved(call);
            return;
        }
        String callId = CallRepository.id(call);
        CallRepository.revokeEarlyMedia(callId);
        Call.Details details = call.getDetails();
        DisconnectCause disconnect = details == null ? null : details.getDisconnectCause();
        BridgeLog.info("telecom_call_removed call_id=" + DebugRedactor.safeIdentifier(callId)
                + " raw_state=" + call.getState()
                + " connect_time_ms=" + (details == null ? 0 : details.getConnectTimeMillis())
                + " disconnect_code=" + (disconnect == null ? "none" : disconnect.getCode()));
        boolean missed = "incoming".equals(direction(call))
                && (details == null || details.getConnectTimeMillis() == 0);
        int disconnectCode = disconnect == null ? -1 : disconnect.getCode();
        String disconnectReason = sanitizeDisconnectReason(disconnect);
        emit(callId, direction(call), "ended", number(call), slotIndex(call), missed,
                disconnectCode, disconnectReason);
		deduplicator.remove(callId);
		callStates.remove(call);
		updateLocalAudioPolicy();
        Call.Callback callback = callbacks.remove(call);
        if (callback != null) call.unregisterCallback(callback);
        cachedSlots.remove(call);
        CallRepository.remove(call);
        if (android.os.Build.VERSION.SDK_INT >= 33)
            ItamasBridgeManager.get(this).refreshStandbyOutput(true);
        BridgeNotification.clearCall(this, callId);
        super.onCallRemoved(call);
    }

    private void emit(Call call, int state) {
        if (state == Call.STATE_SELECT_PHONE_ACCOUNT) {
            android.telecom.PhoneAccountHandle chosen = DefaultCallAccount.resolveDefaultDialHandle(this);
            if (chosen != null) {
                try { call.phoneAccountSelected(chosen, false); } catch (RuntimeException ignored) { }
            }
        }
        String cid = CallRepository.id(call);
        // A system/headset answer can bypass our buttons. Only a ringing-to-active
        // transition without a dispatched remote answer belongs to Android.
        if (android.os.Build.VERSION.SDK_INT >= 33 && state == Call.STATE_ACTIVE
                && "incoming".equals(callStates.get(call)) && !CallRepository.remoteAnswerInvoked(cid)) {
            CallRepository.markLocalAndroidOwned(cid);
        }
        CallRepository.earlyMediaCallStateChanged(cid, state);
        String wireState = TelecomStateMapper.toWireState(state);
		callStates.put(call, wireState);
		updateLocalAudioPolicy();
        String callId = CallRepository.id(call);
        String callDirection = direction(call);
        String callNumber = number(call);
        Call.Details details = call.getDetails();
        DisconnectCause disconnect = details == null ? null : details.getDisconnectCause();
        BridgeLog.debug("telecom_state_changed call_id=" + DebugRedactor.safeIdentifier(callId)
                + " direction=" + callDirection + " state=" + wireState
                + " raw_state=" + state
                + " connect_time_ms=" + (details == null ? 0 : details.getConnectTimeMillis())
                + " disconnect_code=" + (disconnect == null ? "none" : disconnect.getCode()));
        if (!"unknown".equals(wireState) && deduplicator.shouldSend(callId, callDirection, wireState, callNumber)) {
			boolean missed = "incoming".equals(callDirection)
                    && (wireState.equals("ended") || wireState.equals("ending"))
                    && (details == null || details.getConnectTimeMillis() == 0);
			int disconnectCode = "ended".equals(wireState) && disconnect != null ? disconnect.getCode() : -1;
			String disconnectReason = "ended".equals(wireState) ? sanitizeDisconnectReason(disconnect) : "";
			emit(callId, callDirection, wireState, callNumber, slotIndex(call), missed,
                    disconnectCode, disconnectReason);
		}
        BridgeNotification.showCall(this, callId, callDirection,
                AppConfig.mode(this), wireState, callNumber);
    }

	private void updateLocalAudioPolicy() {
		if (localAudio == null || instance != this) return;
        java.util.List<String> liveCalls = new java.util.ArrayList<>();
        boolean relayingAudio = false;
        for (Map.Entry<Call, String> item : callStates.entrySet()) {
            if (!"ended".equals(item.getValue())) liveCalls.add(CallRepository.id(item.getKey()));
            // A prepared incoming PCM connection is not an answered call. Also do not
            // treat STATE_DISCONNECTING (mapped to dialing by the legacy wire protocol)
            // as permission to re-mute while hangup/media cleanup is still asynchronous.
            if (item.getKey().getState() != Call.STATE_DISCONNECTING
                    && ("dialing".equals(item.getValue()) || "active".equals(item.getValue())
                    || "held".equals(item.getValue()))) relayingAudio = true;
        }
        java.util.Collections.sort(liveCalls);
        String transports = RemoteAudioSessionRegistry.diagnostic();
        boolean ownsRemoteCall = RemoteAudioSessionRegistry.ownsCall(liveCalls);
        // Notification presentation mode never proves remote audio ownership. Only
        // the unique, authenticated call with a ready PCM owner may silence output.
        // Media loss while the carrier call is active restores local audio. A
        // confirmed teardown may retain the existing policy for at most two seconds.
        // Microphone and PCM gain remain untouched.
        // Audio ownership is independent of the presentation mode: when the
        // authenticated iPhone owns the media, Android must mute its local output
        // in both remote_silent and local_and_push. The mode controls presentation
        // and is persisted/forwarded separately.
        boolean anyLocallyOwned = false;
        boolean anyRemoteOwned = false;
        for (String id : liveCalls) {
            if (CallRepository.isLocallyOwnedOnAndroid(id)) {
                anyLocallyOwned = true;
            }
            if (CallRepository.isRemoteOwned(id)) {
                anyRemoteOwned = true;
            }
        }
        boolean localVoice = false;
        for (Call call : callStates.keySet()) {
            int state = call.getState();
            if (state != Call.STATE_ACTIVE && state != Call.STATE_CONNECTING && state != Call.STATE_DIALING) continue;
            String id = CallRepository.id(call);
            if (CallRepository.isLocallyOwnedOnAndroid(id)
                    || (!CallRepository.isRemoteOwned(id) && !RemoteAudioSessionRegistry.ownsCall(id)
                        && !remoteAnswerPending)) {
                localVoice = true;
                break;
            }
        }
        boolean anyIncomingRinging = false;
        for (Map.Entry<Call, String> item : callStates.entrySet()) {
            if (item.getKey().getState() == Call.STATE_RINGING) {
                anyIncomingRinging = true;
                break;
            }
        }
        if (!anyIncomingRinging) releaseIncomingWake();
        localConversation = localVoice;
        updateProximity(localConversation && usingEarpiece());
        // On Android 13+, pre-zero OUT_EARPIECE / OUT_SPEAKER on STREAM_VOICE_CALL during
        // incoming STATE_RINGING while AudioPolicyService is completely idle (STREAM_RING is
        // unaffected and virtual_hp is deferred until pcmEvidence.isInitialized()). When iPhone
        // answers, earpiece is ALREADY silent (0ms leak) and zero AudioPolicy IPC contends with
        // call.answer() or PstnAudioEndpoints.open()! If answered locally on Android,
        // anyLocallyOwned=true immediately restores earpiece volume.
        boolean blePeerReady = com.itamas.voble.VoBLEGatewayService.isPeerReady();
        boolean remoteRelayReady = com.itamas.RemoteRelayClient.get(this).isPartnerOnline();
        boolean preSilenceIncomingPstn = android.os.Build.VERSION.SDK_INT >= 33
                && anyIncomingRinging && !anyLocallyOwned
                && (blePeerReady || remoteRelayReady);
        boolean shouldSilence = (((relayingAudio || anyRemoteOwned) && (ownsRemoteCall || anyRemoteOwned))
                || preSilenceIncomingPstn) && !anyLocallyOwned;
        String policyTransport = preSilenceIncomingPstn
                ? (blePeerReady ? PrivilegedBridgeProtocol.TRANSPORT_VOBLE : PrivilegedBridgeProtocol.TRANSPORT_VOWLAN)
                : RemoteAudioSessionRegistry.streamPolicy();
        Call sole = callStates.size() == 1 ? callStates.keySet().iterator().next() : null;
        boolean terminal = sole != null && (sole.getState() == Call.STATE_DISCONNECTING
                || sole.getState() == Call.STATE_DISCONNECTED);
        boolean retaining = outputTail.update(sole == null ? "" : CallRepository.id(sole),
                terminal, shouldSilence, policyTransport, System.nanoTime() / 1_000_000L);
        if (retaining) {
            shouldSilence = true;
            policyTransport = outputTail.transport();
            if (scheduledTailDeadline != outputTail.deadline()) {
                scheduledTailDeadline = outputTail.deadline();
                MAIN.postDelayed(this::updateLocalAudioPolicy, RemoteOutputTail.MAX_MILLIS);
            }
        } else if (!terminal) { scheduledTailDeadline = 0; }
        // Never attach virtual headset during STATE_RINGING: mutating AudioPolicy
        // before Telecom answers breaks CALL_REDIRECT_PSTN uplink on incoming calls.
        if (android.os.Build.VERSION.SDK_INT < 33) {
            if (shouldSilence && !terminal) {
                applyImmediateLegacyLocalSilence();
            } else if (!shouldSilence || terminal) {
                restoreImmediateLegacyLocalSilence();
            }
        } else if (!shouldSilence || terminal) {
            restoreImmediateLegacyLocalSilence();
        }
        localAudio.update(shouldSilence, policyTransport);
        if (android.os.Build.VERSION.SDK_INT >= 33)
            ItamasBridgeManager.get(this).refreshStandbyOutput(false);
        // Passive ringing and answering used to look identical to the mute deduplicator.
        boolean answering = android.os.Build.VERSION.SDK_INT >= 33 && shouldSilence
                && sole != null && sole.getState() == Call.STATE_RINGING && anyRemoteOwned;
        if (remoteAnswerPending != answering) {
            remoteAnswerPending = answering;
            localAudio.forceReassertIfSilencing();
        }
        if (shouldSilence && !terminal) enforceSilentCallAudioRoute();
        BridgeLog.info("local_audio_policy mode=" + AppConfig.mode(this)
                + " silence=" + shouldSilence);
        // On Android 13+ (API 33+), NEVER call Telecom setMuted(true) during incoming answer
        // or call setup: on MediaTek IMS/VoLTE HALs, toggling Telecom TX mute across RINGING ->
        // ACTIVE can leave modem TX muted and block iPhone's CALL_REDIRECT_PSTN uplink!
        // MODE_CALL_REDIRECT opens within ~300ms of STATE_ACTIVE and hardware-decouples Android's
        // physical microphone directly; keep Telecom TX unmuted so iPhone voice always goes through.
        boolean usesPstnRedirection = android.os.Build.VERSION.SDK_INT >= 33;
        boolean protectMic = shouldSilence && !terminal && anyRemoteOwned && protectHandsetMic();
        boolean wantMicMute = !usesPstnRedirection && shouldSilence && !terminal && protectHandsetMic();
        // On Android 13+, mute the physical microphone via AudioManager ONLY during the brief window
        // after a remote answer (e.g. Voicemail) BEFORE MODE_CALL_REDIRECT (`pstnMediaActiveCallId`)
        // opens, without touching Telecom setMuted(true). As soon as MODE_CALL_REDIRECT opens,
        // unmute AudioManager immediately so CALL_REDIRECT_PSTN uplink from iPhone flows cleanly!
        boolean wantAndroid13PreRedirectMicMute = usesPstnRedirection
                && protectMic && liveCalls.size() == 1 && !liveCalls.contains(pstnMediaActiveCallId);
        if (wantAndroid13PreRedirectMicMute && !android13PreRedirectMicMuted) {
            localAudio.setMicMuted(true);
            android13PreRedirectMicMuted = true;
            BridgeLog.info("local_mic_pre_redirect_muted muted=true");
        } else if (!wantAndroid13PreRedirectMicMute && android13PreRedirectMicMuted) {
            localAudio.setMicMuted(false);
            android13PreRedirectMicMuted = false;
            BridgeLog.info("local_mic_pre_redirect_muted muted=false");
        }
        if (usesPstnRedirection && shouldSilence && !terminal && !pstnMediaActiveCallId.isEmpty()) {
            try {
                android.telecom.CallAudioState curAudio = getCallAudioState();
                if (remoteMicMutedByService || (curAudio != null && curAudio.isMuted())) {
                    releaseMuteUntil = android.os.SystemClock.elapsedRealtime() + 5_000L;
                    setMuted(false);
                    if (remoteMicMutedByService) {
                        remoteMicMutedByService = false;
                    }
                    BridgeLog.info("local_mic_unmuted_for_pstn_redirect");
                }
            } catch (RuntimeException ignored) { }
        } else if (wantMicMute && !remoteMicMutedByService) {
            try { setMuted(true); } catch (RuntimeException ignored) { }
            if (!usesPstnRedirection) localAudio.setMicMuted(true);
            remoteMicMutedByService = true;
            BridgeLog.info("local_mic_muted_for_remote_call muted=true");
        } else if (wantMicMute) {
            try { setMuted(true); } catch (RuntimeException ignored) { }
            try {
                android.media.AudioManager am = getSystemService(android.media.AudioManager.class);
                if (am != null && !am.isMicrophoneMute()) {
                    localAudio.setMicMuted(true);
                }
            } catch (RuntimeException ignored) { }
        } else if (!wantMicMute && remoteMicMutedByService) {
            try { setMuted(false); } catch (RuntimeException ignored) { }
            if (!usesPstnRedirection) localAudio.setMicMuted(false);
            remoteMicMutedByService = false;
            BridgeLog.info("local_mic_muted_for_remote_call muted=false");
        }
        if (shouldSilence && !terminal && !preSilenceIncomingPstn) {
            CallScreenActivity.dismissForRemoteCall();
            String activeCallId = sole != null ? CallRepository.id(sole) : (liveCalls.isEmpty() ? "" : liveCalls.get(0));
            if (!activeCallId.isEmpty() && !activeCallId.equals(lastSleptCallId)) {
                lastSleptCallId = activeCallId;
                if (AppConfig.keepScreenOffInCalls(this)) {
                    scheduleKeepScreenOffForCall(activeCallId, 180L, 750L);
                }
                MAIN.postDelayed(() -> {
                    if (instance == this && localAudio != null && activeCallId.equals(lastSleptCallId)) {
                        if (!usesPstnRedirection && remoteMicMutedByService && protectHandsetMic()) {
                            try { setMuted(true); } catch (RuntimeException ignored) { }
                            localAudio.setMicMuted(true);
                        }
                        enforceSilentCallAudioRoute();
                        if (!usesPstnRedirection) localAudio.reassertIfSilencing();
                    }
                }, 350L);
                MAIN.postDelayed(() -> {
                    if (instance == this && localAudio != null && activeCallId.equals(lastSleptCallId)) {
                        if (!usesPstnRedirection && remoteMicMutedByService && protectHandsetMic()) {
                            try { setMuted(true); } catch (RuntimeException ignored) { }
                            localAudio.setMicMuted(true);
                            enforceSilentCallAudioRoute();
                            localAudio.reassertIfSilencing();
                        } else if (pstnMediaActiveCallId.isEmpty()) {
                            enforceSilentCallAudioRoute();
                        }
                    }
                }, 1_400L);
            }
            if (sole != null && sole.getState() == Call.STATE_ACTIVE
                    && !activeCallId.isEmpty() && !activeCallId.equals(lastActiveReassertCallId)) {
                lastActiveReassertCallId = activeCallId;
                if (usesPstnRedirection && anyRemoteOwned && !anyLocallyOwned) {
                    // ACTIVE may reset sink gains before the first full-duplex frame.
                    localAudio.forceReassertIfSilencing();
                    if (android13PreRedirectMicMuted && !activeCallId.equals(pstnMediaActiveCallId)) {
                        localAudio.setMicMuted(true);
                    }
                } else if (!usesPstnRedirection) {
                    applyImmediateLegacyLocalSilence();
                    scheduleImmediateLegacySilenceRelocks(activeCallId, 40L, 120L, 260L, 500L);
                    reassertAudioSilence();
                }
            }
        } else if (!shouldSilence || terminal) {
            lastSleptCallId = "";
            lastActiveReassertCallId = "";
            pstnMediaActiveCallId = "";
        }
        // Multiple native calls cannot safely share a global mute-repair decision.
        // Do not start the call-audio watchdog during passive incoming pre-silence.
        localAudio.updateWatchdog(shouldSilence && !preSilenceIncomingPstn,
                liveCalls.toString() + transports, transports);
	}

    private void scheduleKeepScreenOffForCall(String callId, long... delaysMs) {
        if (!AppConfig.keepScreenOffInCalls(this) || callId == null || callId.isEmpty()) return;
        for (long delayMs : delaysMs) {
            MAIN.postDelayed(() -> {
                if (instance != this || localAudio == null || !AppConfig.keepScreenOffInCalls(this)) return;
                if (CallRepository.isLocallyOwnedOnAndroid(callId)) return;
                int st = CallRepository.state(callId);
                if (st == Call.STATE_DISCONNECTED || st < 0) return;
                localAudio.sleepScreen();
            }, delayMs);
        }
    }

    @SuppressWarnings("deprecation")
    private void wakeScreenForIncomingCallIfNeeded() {
        try {
            android.os.PowerManager pm = getSystemService(android.os.PowerManager.class);
            if (pm != null && !pm.isInteractive()) {
                android.os.PowerManager.WakeLock wl = pm.newWakeLock(
                        android.os.PowerManager.SCREEN_BRIGHT_WAKE_LOCK
                                | android.os.PowerManager.ACQUIRE_CAUSES_WAKEUP
                                | android.os.PowerManager.ON_AFTER_RELEASE,
                        "iTamas:IncomingCallWake");
                wl.setReferenceCounted(false);
                releaseIncomingWake();
                incomingWake = wl;
                wl.acquire(6_000L);
            }
        } catch (Throwable ignored) { }
    }

    private void showFullScreenIncoming(String callId) {
        try {
            Intent intent = new Intent(this, CallScreenActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                            | Intent.FLAG_ACTIVITY_CLEAR_TOP
                            | Intent.FLAG_ACTIVITY_SINGLE_TOP
                            | Intent.FLAG_ACTIVITY_NO_USER_ACTION)
                    .putExtra(CallScreenActivity.EXTRA_CALL_ID, callId);
            startActivity(intent);
            BridgeLog.info("incoming_full_screen_requested");
        } catch (RuntimeException error) {
            BridgeLog.error("incoming_full_screen_failed", error);
        }
    }

    public static void refreshAudioPolicy() {
        iTamasInCallService active = instance;
        if (active != null) MAIN.post(active::updateLocalAudioPolicy);
    }

    public static boolean isLocalSpeakerOn() {
        iTamasInCallService active = instance;
        if (active == null) return false;
        try {
            android.telecom.CallAudioState st = active.getCallAudioState();
            return st != null && st.getRoute() == android.telecom.CallAudioState.ROUTE_SPEAKER;
        } catch (RuntimeException ignored) { return false; }
    }

    public static void toggleLocalSpeaker() {
        iTamasInCallService active = instance;
        if (active == null) return;
        MAIN.post(() -> {
            try {
                boolean currentlySpeaker = isLocalSpeakerOn();
                active.setAudioRoute(currentlySpeaker
                        ? android.telecom.CallAudioState.ROUTE_EARPIECE
                        : android.telecom.CallAudioState.ROUTE_SPEAKER);
            } catch (RuntimeException ignored) { }
        });
    }

    public static boolean isLocalMicMuted() {
        iTamasInCallService active = instance;
        if (active == null) return false;
        try {
            android.telecom.CallAudioState st = active.getCallAudioState();
            return st != null && st.isMuted();
        } catch (RuntimeException ignored) { return false; }
    }

    public static void toggleLocalMicMute() {
        iTamasInCallService active = instance;
        if (active == null) return;
        MAIN.post(() -> {
            try {
                active.releaseMuteUntil = 0L;
                boolean next = !isLocalMicMuted();
                active.setMuted(next);
            } catch (RuntimeException ignored) { }
        });
    }

    public static void onRemoteMediaStopped(String id) {
        iTamasInCallService active = instance;
        if (active == null || id == null || !id.equals(active.pstnMediaActiveCallId)) return;
        active.pstnMediaActiveCallId = "";
        MAIN.postAtFrontOfQueue(() -> {
            if (instance == active && active.pstnMediaActiveCallId.isEmpty()) active.updateLocalAudioPolicy();
        });
    }

    // Route negotiation can reset device gains after Telecom already reports ACTIVE.
    // On Android 13+ once PSTN redirection is active, avoid repeatedly reasserting output
    // mute across 180ms/750ms timers (which disrupts VOICE_DOWNLINK capture on MediaTek HALs).
    public static void relockIncomingOutput(String callId) {
        iTamasInCallService owner = instance;
        if (owner == null || callId == null || callId.isEmpty() || android.os.Build.VERSION.SDK_INT < 33) return;
        if (callId.equals(owner.pstnMediaActiveCallId)) return;
        Runnable check = () -> {
            if (instance != owner || owner.localAudio == null || owner.callStates.size() != 1
                    || !CallRepository.isRemoteOwned(callId)
                    || CallRepository.isLocallyOwnedOnAndroid(callId)) return;
            Call call = owner.callStates.keySet().iterator().next();
            if (call.getState() == Call.STATE_ACTIVE && callId.equals(CallRepository.id(call))) {
                owner.localAudio.forceReassertIfSilencing();
            }
        };
        MAIN.post(check);
    }

    /**
     * Marks PSTN redirection starting and releases pre-redirect mic / Telecom mute
     * BEFORE opening the PCM AudioRecord so outgoing calls match incoming startup timing.
     */
    public static void prepareForRemoteMedia(String callId) {
        iTamasInCallService active = instance;
        if (active == null || callId == null || callId.isEmpty()) return;
        active.pstnMediaActiveCallId = callId;
        MAIN.postAtFrontOfQueue(() -> {
            if (instance != active || !callId.equals(active.pstnMediaActiveCallId)
                    || active.localAudio == null) return;
            if (android.os.Build.VERSION.SDK_INT >= 33) {
                if (active.android13PreRedirectMicMuted) {
                    active.localAudio.setMicMuted(false);
                    active.android13PreRedirectMicMuted = false;
                }
                try {
                    android.telecom.CallAudioState st = active.getCallAudioState();
                    if (st != null && st.isMuted()) {
                        active.releaseMuteUntil = android.os.SystemClock.elapsedRealtime() + 5_000L;
                        active.setMuted(false);
                    }
                } catch (RuntimeException ignored) { }
            }
            active.updateLocalAudioPolicy();
        });
    }

    public static void onRemoteMediaStarted(String callId) {
        iTamasInCallService active = instance;
        if (active == null) return;
        if (callId != null && !callId.isEmpty()) {
            active.pstnMediaActiveCallId = callId;
            MAIN.postAtFrontOfQueue(() -> {
                if (instance != active || !callId.equals(active.pstnMediaActiveCallId)
                        || active.localAudio == null) return;
                if (android.os.Build.VERSION.SDK_INT >= 33) {
                    // Release pre-redirect AudioManager mic mute & guarantee Telecom TX is unmuted
                    // now that MODE_CALL_REDIRECT is live and hardware-decouples Android's mic.
                    if (active.android13PreRedirectMicMuted) {
                        active.localAudio.setMicMuted(false);
                        active.android13PreRedirectMicMuted = false;
                    }
                    try {
                        android.telecom.CallAudioState st = active.getCallAudioState();
                        if (st != null && st.isMuted()) {
                            active.releaseMuteUntil = android.os.SystemClock.elapsedRealtime() + 5_000L;
                            active.setMuted(false);
                        }
                    } catch (RuntimeException ignored) { }
                }
                active.updateLocalAudioPolicy();
                if (android.os.Build.VERSION.SDK_INT < 33) {
                    active.localAudio.reassertIfSilencing();
                }
            });
        }
    }

    public static void reassertAudioSilence() {
        iTamasInCallService active = instance;
        if (active == null) return;
        Runnable reapply = () -> {
            if (instance != active || active.localAudio == null) return;
            active.updateLocalAudioPolicy();

            active.localAudio.reassertIfSilencing();
        };
        MAIN.post(reapply);
        MAIN.postDelayed(reapply, 450L);
    }

    static void armBluetoothAnswer(String id) {
        iTamasInCallService active = instance;
        if (active == null || !CallRepository.isRemoteOwned(id)) return;
        if (android.os.Build.VERSION.SDK_INT < 33) {
            active.applyImmediateLocalSilenceBeforeAnswer();
            active.scheduleImmediateLegacySilenceRelocks(id, 60L, 180L, 350L);
        }
        try {
            active.updateLocalAudioPolicy();
        } catch (RuntimeException error) {
            BridgeLog.error("voble_answer_audio_retry", error);
            MAIN.post(() -> {
                if (instance == active && CallRepository.isRemoteOwned(id)) {
                    try { active.updateLocalAudioPolicy(); }
                    catch (RuntimeException retry) { BridgeLog.error("voble_answer_audio_failed", retry); }
                }
            });
        }
    }

    private void applyImmediateLocalSilenceBeforeAnswer() {
        try {
            android.media.AudioManager am = getSystemService(android.media.AudioManager.class);
            if (am == null) return;
            if (!legacyLocalSilenceActive) {
                int currentVol = am.getStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL);
                boolean currentMuted = am.isStreamMute(android.media.AudioManager.STREAM_VOICE_CALL);
                legacySavedVoiceVolume = currentVol;
                legacySavedVoiceMuted = currentMuted;
                legacyLocalSilenceActive = true;
                legacySilenceRestoreGen++;
            }
            if (am.isSpeakerphoneOn()) {
                try { am.setSpeakerphoneOn(false); } catch (RuntimeException ignored) { }
            }
            try {
                am.adjustStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL,
                        android.media.AudioManager.ADJUST_MUTE, 0);
            } catch (RuntimeException ignored) { }
            try {
                am.setStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL, 0, 0);
            } catch (IllegalArgumentException clamped) {
                try {
                    int minVol = am.getStreamMinVolume(android.media.AudioManager.STREAM_VOICE_CALL);
                    am.setStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL, Math.max(0, minVol), 0);
                } catch (RuntimeException ignored) { }
            } catch (RuntimeException ignored) { }
            try {
                am.adjustStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL,
                        android.media.AudioManager.ADJUST_MUTE, 0);
            } catch (RuntimeException ignored) { }
        } catch (Throwable ignored) { }
    }

    private void applyImmediateLegacyLocalSilence() {
        if (android.os.Build.VERSION.SDK_INT >= 33) return;
        try {
            android.media.AudioManager am = getSystemService(android.media.AudioManager.class);
            if (am == null) return;
            if (!legacyLocalSilenceActive) {
                int currentVol = am.getStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL);
                boolean currentMuted = am.isStreamMute(android.media.AudioManager.STREAM_VOICE_CALL);
                legacySavedVoiceVolume = currentVol;
                legacySavedVoiceMuted = currentMuted;
                legacyLocalSilenceActive = true;
                legacySilenceRestoreGen++;
            }
            if (am.isSpeakerphoneOn()) {
                try { am.setSpeakerphoneOn(false); } catch (RuntimeException ignored) { }
            }
            try {
                am.adjustStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL,
                        android.media.AudioManager.ADJUST_MUTE, 0);
            } catch (RuntimeException ignored) { }
            try {
                am.setStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL, 0, 0);
            } catch (IllegalArgumentException clamped) {
                try {
                    int minVol = am.getStreamMinVolume(android.media.AudioManager.STREAM_VOICE_CALL);
                    am.setStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL, Math.max(0, minVol), 0);
                } catch (RuntimeException ignored) { }
            } catch (RuntimeException ignored) { }
            // Re-assert mute bit after setStreamVolume (some OEM ROMs unmute on volume write).
            try {
                am.adjustStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL,
                        android.media.AudioManager.ADJUST_MUTE, 0);
            } catch (RuntimeException ignored) { }
        } catch (Throwable ignored) { }
    }

    private void scheduleImmediateLegacySilenceRelocks(String callId, long... delaysMs) {
        if (android.os.Build.VERSION.SDK_INT >= 33 || callId == null || callId.isEmpty()) return;
        for (long delayMs : delaysMs) {
            MAIN.postDelayed(() -> {
                if (instance != this || !legacyLocalSilenceActive) return;
                if (!CallRepository.isRemoteOwned(callId)
                        || CallRepository.isLocallyOwnedOnAndroid(callId)) return;
                int st = CallRepository.state(callId);
                if (st == Call.STATE_DISCONNECTING || st == Call.STATE_DISCONNECTED || st < 0) return;
                applyImmediateLegacyLocalSilence();
                enforceSilentCallAudioRoute();
            }, delayMs);
        }
    }

    private void restoreImmediateLegacyLocalSilence() {
        if (!legacyLocalSilenceActive) return;
        final int targetVol = legacySavedVoiceVolume;
        final boolean targetMuted = legacySavedVoiceMuted;
        legacyLocalSilenceActive = false;
        legacySavedVoiceVolume = -1;
        legacySavedVoiceMuted = false;
        final long gen = ++legacySilenceRestoreGen;
        Runnable restoreTask = () -> {
            if (legacyLocalSilenceActive || legacySilenceRestoreGen != gen) return;
            try {
                android.media.AudioManager am = getSystemService(android.media.AudioManager.class);
                if (am == null) return;
                if (targetVol >= 0) {
                    try {
                        am.setStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL, targetVol, 0);
                    } catch (RuntimeException ignored) { }
                }
                try {
                    am.adjustStreamVolume(android.media.AudioManager.STREAM_VOICE_CALL,
                            targetMuted ? android.media.AudioManager.ADJUST_MUTE : android.media.AudioManager.ADJUST_UNMUTE, 0);
                } catch (RuntimeException ignored) { }
            } catch (Throwable ignored) { }
        };
        restoreTask.run();
        // Run once more after privileged LocalOutputMuteController.restore() settles so the user's
        // original voice volume & unmuted state always win cleanly on call end.
        MAIN.postDelayed(restoreTask, 550L);
    }

    private boolean protectHandsetMic() {
        return getSharedPreferences("call_audio_prefs", MODE_PRIVATE)
                .getBoolean("mute_android_mic_on_remote_call", true);
    }

    private void enforceSilentCallAudioRoute() {
        try {
            android.telecom.CallAudioState audioState = getCallAudioState();
            if (audioState == null) return;
            int supported = audioState.getSupportedRouteMask();
            int route = audioState.getRoute();
            if (android.os.Build.VERSION.SDK_INT < 33
                    && (supported & android.telecom.CallAudioState.ROUTE_WIRED_HEADSET) != 0) {
                if (route != android.telecom.CallAudioState.ROUTE_WIRED_HEADSET) {
                    setAudioRoute(android.telecom.CallAudioState.ROUTE_WIRED_HEADSET);
                    BridgeLog.info("local_route_switched_to_virtual_headphone");
                }
            } else if (route == android.telecom.CallAudioState.ROUTE_SPEAKER) {
                setAudioRoute(android.telecom.CallAudioState.ROUTE_EARPIECE);
                BridgeLog.info("local_speaker_forced_off_for_remote_call");
            }
        } catch (RuntimeException ignored) { }
    }

    private final Map<Call, android.util.Pair<android.telecom.PhoneAccountHandle, Integer>> cachedSlots =
            new java.util.IdentityHashMap<>();

    private int slotIndex(Call call) {
        Call.Details details = call.getDetails();
        if (details == null || details.getAccountHandle() == null) return -1;
        android.telecom.PhoneAccountHandle handle = details.getAccountHandle();
        android.util.Pair<android.telecom.PhoneAccountHandle, Integer> cached = cachedSlots.get(call);
        if (cached != null && handle.equals(cached.first)) return cached.second;
        int slot = DefaultCallAccount.slotIndex(this, handle);
        if (slot >= 0) cachedSlots.put(call, android.util.Pair.create(handle, slot));
        return slot;
    }

    private void emit(String callId, String direction, String state, String number, int slotIndex) {
        emit(callId, direction, state, number, slotIndex, false);
    }

    private static String sanitizeDisconnectReason(DisconnectCause disconnect) {
        if (disconnect == null) return "";
        String raw = disconnect.getReason();
        if (raw == null || raw.isBlank()) {
            CharSequence label = disconnect.getLabel();
            raw = label == null ? "" : label.toString();
        }
        String cleaned = DebugRedactor.sanitize(raw).trim();
        return cleaned.length() > 64 ? cleaned.substring(0, 64) : cleaned;
    }

    private void emit(String callId, String direction, String state, String number, int slotIndex,
                      boolean missed) {
        emit(callId, direction, state, number, slotIndex, missed, -1, "");
    }

    private void emit(String callId, String direction, String state, String number, int slotIndex,
                      boolean missed, int disconnectCode, String disconnectReason) {
        com.itamas.voble.VoBLEGatewayService.publishCallState(
                this, callId, direction, state, number, slotIndex, disconnectCode, disconnectReason);
        String eventId = Long.toString(System.currentTimeMillis()) + "-" + events.incrementAndGet();
        boolean localAnswer = android.os.Build.VERSION.SDK_INT >= 33 && "incoming".equals(direction)
                && CallRepository.isLocallyOwnedOnAndroid(callId)
                && ("active".equals(state) || "held".equals(state));
        String json = WireJson.callEvent(eventId, callId, direction, localAnswer ? "ended" : state, number, AppConfig.mode(this),
                slotIndex, missed);
        network.execute(() -> {
            try {
                new AgentClient(this).sendEvent(json);
                BridgeLog.info("call_event_sent state=" + state + " call_id=" + DebugRedactor.safeIdentifier(callId));
            } catch (Exception error) {
                BridgeLog.error("call_event_failed state=" + state, error);
            }
        });
    }

    private static String direction(Call call) {
        if (call.getState() == Call.STATE_RINGING) return "incoming";
        Call.Details details = call.getDetails();
        return details != null && details.getCallDirection() == Call.Details.DIRECTION_INCOMING ? "incoming" : "outgoing";
    }

    private static String number(Call call) {
        Call.Details details = call.getDetails();
        Uri handle = details == null ? null : details.getHandle();
        return handle == null || handle.getSchemeSpecificPart() == null ? "" : handle.getSchemeSpecificPart();
    }

    @Override public void onDestroy() {
        localConversation = false;
        proximity.release();
        releaseIncomingWake();
        outputTail.clear();
		BridgeLog.info("incall_service_destroyed");
        restoreImmediateLegacyLocalSilence();
        if (remoteMicMutedByService) {
            try { setMuted(false); } catch (RuntimeException ignored) { }
            if (localAudio != null) localAudio.setMicMuted(false);
            remoteMicMutedByService = false;
        }
        if (android13PreRedirectMicMuted) {
            if (localAudio != null) localAudio.setMicMuted(false);
            android13PreRedirectMicMuted = false;
        }
        lastSleptCallId = "";
		if (localAudio != null) {
            localAudio.updateWatchdog(false, "", "");
            localAudio.update(false);
        }
        if (instance == this) instance = null;
        network.shutdownNow();
        super.onDestroy();
    }
}
