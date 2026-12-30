package com.itamas;

import android.content.Context;
import android.os.PowerManager;

import com.itamas.voble.VoBLEPCMBackendResolver;
import com.itamas.voble.VoBLEPCMBridgeSession;

import org.json.JSONObject;

import java.net.InetSocketAddress;
import java.net.URI;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Executes Remote Server commands and full-duplex voice media independently of Bluetooth state,
 * so Remote Server continues working seamlessly even when Android Bluetooth is turned OFF.
 */
public final class RemoteRelayBridge {
    private static final Object MEDIA_LOCK = new Object();
    private static volatile VoBLEPCMBridgeSession activePcm;
    private static long mediaEpoch; // guarded by MEDIA_LOCK
    private static volatile String activeCallId = "";
    private static volatile long pendingRemoteDialAtMs = 0L;
    private static volatile boolean mediaRunning;
    private static volatile boolean mediaStartedWhileActive;
    private static volatile ExecutorService mediaPumps;
    private static final ArrayBlockingQueue<byte[]> UPLINK_QUEUE = new ArrayBlockingQueue<>(4);
    private static final java.util.concurrent.atomic.AtomicLong DOWNLINK_FRAMES_SENT = new java.util.concurrent.atomic.AtomicLong(0L);
    private static final java.util.concurrent.atomic.AtomicInteger RECOVER_COUNT = new java.util.concurrent.atomic.AtomicInteger(0);

    private RemoteRelayBridge() {}

    public static boolean hasPendingRemoteDial() {
        return pendingRemoteDialAtMs > 0L
                && (android.os.SystemClock.elapsedRealtime() - pendingRemoteDialAtMs) < 10_000L;
    }

    public static boolean isMediaRunning() {
        return mediaRunning;
    }

    public static JSONObject buildDeviceSnapshot(Context context) throws Exception {
        Context app = context.getApplicationContext();
        JSONObject battery = AndroidBatteryStatus.snapshot(app);
        Object hotspotState = JSONObject.NULL;
        try { hotspotState = ItamasBridgeManager.isHotspotEnabled(app); } catch (Exception ignored) { }
        boolean airplane = android.provider.Settings.Global.getInt(
                app.getContentResolver(), android.provider.Settings.Global.AIRPLANE_MODE_ON, 0) != 0;
        return new JSONObject()
                .put("battery", battery)
                .put("airplane_mode", airplane)
                .put("hotspot_enabled", hotspotState)
                .put("mobile_data_enabled", ItamasBridgeManager.isMobileDataEnabled(app))
                .put("wifi_enabled", ItamasBridgeManager.isWifiEnabled(app))
                .put("wifi_ssid", ItamasBridgeManager.connectedWifiSsid(app))
                .put("agent_id", AndroidAgentIdentity.agentID(app))
                .put("device_name", AndroidAgentIdentity.deviceName(app))
                .put("agent_kind", RuntimeMode.isStandalone(app) ? "standalone" : "avf")
                .put("call_generation", 0)
                .put("phone_number", AndroidAgentIdentity.phoneNumber(app))
                .put("sim_slots", SimSlotJson.slots(app))
                .put("radio_slots", SimSlotJson.radioSlots(app));
    }

    public static JSONObject executeCommand(Context context, String action, String callId, long generation, JSONObject body) throws Exception {
        Context app = context.getApplicationContext();
        PowerManager.WakeLock wl = acquireShortWakeLock(app, "iTamas:RemoteRelayBridge", 25_000L);
        try {
            if ("ping".equals(action)) {
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ready");
            }
            if ("device_info".equals(action) || "device_metrics".equals(action)) {
                return new JSONObject().put("ok", true).put("code", "ok")
                        .put("detail", buildDeviceSnapshot(app).toString());
            }
            if ("sms_send".equals(action)) {
                String reqId = "relay-" + System.currentTimeMillis();
                String sent = SMSCommandExecutor.sendFromVoBLE(
                        app, reqId, body.optString("number", ""),
                        body.optString("message", ""), body.optString("sim_account", ""));
                boolean ok = sent.startsWith("ok:");
                BridgeLog.info("remote_relay_cmd action=sms_send ok=" + ok);
                return new JSONObject().put("ok", ok)
                        .put("code", ok ? "ok" : "sms_failed")
                        .put("detail", ok ? sent.substring(3) : (sent.startsWith("error:") ? sent.substring(6) : sent));
            }
            if ("sms_ack".equals(action)) {
                String deliveryId = body == null ? "" : body.optString("delivery_id", "").trim();
                if (!deliveryId.isEmpty()) {
                    RemoteRelayClient.get(app).acknowledgeSms(deliveryId);
                    com.itamas.voble.VoBLEGatewayService.acknowledgeSmsFromRemote(app, deliveryId);
                }
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "acked");
            }
            if ("sms_refresh".equals(action)) {
                try { SMSInboxScanner.scanAfterInboxChange(app); } catch (Exception ignored) { }
                RemoteRelayClient.get(app).flushPendingRemoteSmsAsync();
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "refreshed");
            }
            if ("start_media".equals(action)) {
                String targetId = (callId != null && !callId.isEmpty()) ? callId : CallRepository.firstId();
                if (targetId == null || targetId.isEmpty()) targetId = "remote-call";
                boolean forceRestart = body != null && body.optBoolean("force_restart", false);
                String res = startMedia(app, targetId, forceRestart);
                boolean ok = "media_ready".equals(res);
                return new JSONObject().put("ok", ok).put("code", ok ? "ok" : "pcm_unavailable").put("detail", res);
            }
            if ("stop_media".equals(action)) {
                stopMedia(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "stopped");
            }
            if ("dial".equals(action) || "answer".equals(action) || "reject".equals(action)
                    || "hangup".equals(action) || "end".equals(action) || "dtmf".equals(action)) {
                String normalized = "hangup".equals(action) ? "end" : action;
                if (("dial".equals(normalized) || "answer".equals(normalized))
                        && com.itamas.voble.VerifiedCallAudio.missing(app))
                    return new JSONObject().put("ok",false).put("code","audio_route_test_required");
                String effectiveCallId = (callId != null && !callId.isEmpty()) ? callId : CallRepository.firstId();
                if ("end".equals(normalized) || "reject".equals(normalized) || "dtmf".equals(normalized)) {
                    if ("end".equals(normalized) || "reject".equals(normalized)) {
                        pendingRemoteDialAtMs = 0L;
                        stopMedia(app);
                    }
                    if (effectiveCallId == null || effectiveCallId.isEmpty()
                            || effectiveCallId.startsWith("pending-remote")
                            || !CallRepository.callIDs().contains(effectiveCallId)) {
                        effectiveCallId = CallRepository.firstId();
                    }
                } else if ("dial".equals(normalized)) {
                    pendingRemoteDialAtMs = android.os.SystemClock.elapsedRealtime();
                } else if ("answer".equals(normalized)) {
                    String liveId = (effectiveCallId != null && !effectiveCallId.isEmpty()
                            && !effectiveCallId.startsWith("pending-remote")
                            && CallRepository.callIDs().contains(effectiveCallId))
                            ? effectiveCallId : CallRepository.firstId();
                    if (liveId != null && !liveId.isEmpty()) {
                        effectiveCallId = liveId;
                        if (CallRepository.resolvesToLocalCall(liveId))
                            return new JSONObject().put("ok", false).put("code", "answered_on_android");
                        CallRepository.markRemoteOwned(liveId);
                        synchronized (MEDIA_LOCK) {
                            activeCallId = liveId;
                            RemoteAudioSessionRegistry.setCloud(MEDIA_LOCK, true, liveId);
                        }
                        iTamasInCallService.reassertAudioSilence();
                    }
                }
                CallRepository.ActionResult res = CallRepository.executeRemote(
                        app, "relay-" + System.currentTimeMillis(), normalized,
                        effectiveCallId == null ? "" : effectiveCallId,
                        body.optString("number", ""), body.optString("sim_account", ""));
                if (!res.success && "dial".equals(normalized)) pendingRemoteDialAtMs = 0L;
                BridgeLog.info("remote_relay_cmd action=" + normalized + " ok=" + res.success
                        + (res.success ? "" : (" err=" + (res.error == null ? "failed" : res.error))));
                if (res.success && "answer".equals(normalized)) {
                    final String answeredId = (effectiveCallId != null && !effectiveCallId.isEmpty())
                            ? effectiveCallId : CallRepository.firstId();
                    if (answeredId != null && !answeredId.isEmpty()) {
                        android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
                        for (long delayMs : new long[]{80L, 320L}) {
                            main.postDelayed(() -> {
                                if (!mediaRunning && !CallRepository.resolvesToLocalCall(answeredId)) {
                                    int st = CallRepository.state(answeredId);
                                    if (st == android.telecom.Call.STATE_RINGING || st == android.telecom.Call.STATE_ACTIVE) {
                                        new Thread(() -> startMedia(app, answeredId, false), "itamas-remote-prestart").start();
                                    }
                                }
                            }, delayMs);
                        }
                    }
                }
                return new JSONObject().put("ok", res.success)
                        .put("code", res.success ? "ok" : "telecom_failed")
                        .put("detail", res.success ? "accepted" : (res.error == null ? "failed" : res.error));
            }
            if ("find_phone".equals(action)) {
                String res = com.itamas.voble.VoBLEGatewayService.startFindPhoneAlert(app);
                boolean ok = !"in_call".equals(res);
                return new JSONObject().put("ok", ok).put("code", ok ? "ok" : "in_call").put("detail", res);
            }
            if ("find_phone_stop".equals(action)) {
                com.itamas.voble.VoBLEGatewayService.stopFindPhoneAlert(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "stopped");
            }
            if ("keep_screen_off_set".equals(action)) {
                com.itamas.AppConfig.setKeepScreenOffInCalls(app, body.optBoolean("enabled", false));
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ok");
            }
            if ("airplane_set".equals(action)) {
                ItamasBridgeManager.setAirplaneMode(app, body.getBoolean("enabled"));
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ok");
            }
            if ("mobile_data_set".equals(action)) {
                ItamasBridgeManager.setMobileData(app, body.getBoolean("enabled"));
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ok");
            }
            if ("hotspot_set".equals(action)) {
                String payload = ItamasBridgeManager.setHotspot(app, body.getBoolean("enabled"));
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", payload);
            }
            if ("hotspot_config_get".equals(action)) {
                return new JSONObject().put("ok", true).put("code", "ok")
                        .put("detail", ItamasBridgeManager.getHotspotConfig(app));
            }
            if ("hotspot_config_set".equals(action)) {
                return new JSONObject().put("ok", true).put("code", "ok")
                        .put("detail", ItamasBridgeManager.setHotspotConfig(app, body.getString("config")));
            }
            if ("wifi_set".equals(action)) {
                ItamasBridgeManager.setWifiEnabled(app, body.getBoolean("enabled"));
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ok");
            }
            if ("wifi_scan".equals(action)) {
                return new JSONObject().put("ok", true).put("code", "ok")
                        .put("detail", ItamasBridgeManager.wifiScan(app));
            }
            if ("wifi_connect".equals(action)) {
                String res = ItamasBridgeManager.wifiConnect(app, body.getString("config"));
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", res);
            }
            if ("wifi_forget".equals(action)) {
                ItamasBridgeManager.wifiForget(app, body.getInt("network_id"));
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ok");
            }
            if ("ussd".equals(action)) {
                int sub = body.optInt("subscription", -1);
                String code = body.optString("value", "").trim();
                String reply = ItamasBridgeManager.sendUssd(app, sub, code);
                return new JSONObject().put("ok", true).put("code", "ok")
                        .put("detail", reply == null ? "" : reply);
            }
            if ("ussd_reply".equals(action)) {
                String input = body.optString("value", "").trim();
                String reply = ItamasBridgeManager.ussdReply(app, input);
                return new JSONObject().put("ok", true).put("code", "ok")
                        .put("detail", reply == null ? "" : reply);
            }
            if ("ussd_cancel".equals(action)) {
                ItamasBridgeManager.ussdCancel(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ok");
            }
            if ("data_sim".equals(action)) {
                ItamasBridgeManager.changeDataSIM(app, body.getInt("subscription"));
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", "ok");
            }
            if ("network_set".equals(action)) {
                int sub = body.getInt("subscription");
                String mode = body.getString("mode");
                String r = ItamasBridgeManager.changeNetworkMode(app, sub, mode);
                SimSlotJson.recordPreferredMode(sub, mode);
                pushMetricsAsync(app);
                return new JSONObject().put("ok", true).put("code", "ok").put("detail", r);
            }
            if ("apn".equals(action)) {
                int sub = body.getInt("subscription");
                String val = body.optString("value", "");
                android.content.SharedPreferences cache = app.getSharedPreferences("itamas_apn_cache", Context.MODE_PRIVATE);
                String key = "sub_" + sub;
                try {
                    String live = ItamasBridgeManager.changeApn(app, sub, val);
                    if (":list".equals(val) && live != null && live.contains("\"apn\"")) {
                        cache.edit().putString(key, live).apply();
                    }
                    return new JSONObject().put("ok", true).put("code", "ok").put("detail", live);
                } catch (Exception err) {
                    if (":list".equals(val)) {
                        String cached = cache.getString(key, "");
                        if (!cached.isEmpty()) {
                            return new JSONObject().put("ok", true).put("code", "ok").put("detail", cached);
                        }
                    }
                    throw err;
                }
            }
            return new JSONObject().put("ok", false).put("code", "unsupported").put("detail", "Unknown command: " + action);
        } finally {
            releaseWakeLock(wl);
        }
    }

    public static void onTelecomCallEvent(Context context, String callId, String direction, String state) {
        if (callId == null || callId.isEmpty()) return;
        if ("ended".equals(state)) {
            pendingRemoteDialAtMs = 0L;
            onCallEnded(context, callId);
            return;
        }
        if (CallRepository.isLocallyOwnedOnAndroid(callId)) return;
        boolean recentRemoteDial = "outgoing".equals(direction)
                && pendingRemoteDialAtMs > 0L
                && (android.os.SystemClock.elapsedRealtime() - pendingRemoteDialAtMs) < 10_000L;
        // Remote ownership also includes BLE. Only a relay command can claim relay audio.
        if (RemoteAudioSessionRegistry.bluetoothReserved()) return;
        if (recentRemoteDial || callId.equals(activeCallId)) {
            if (recentRemoteDial) {
                pendingRemoteDialAtMs = 0L;
                CallRepository.markRemoteOwned(callId);
            }
            synchronized (MEDIA_LOCK) {
                activeCallId = callId;
                RemoteAudioSessionRegistry.setCloud(MEDIA_LOCK, true, callId);
            }
            iTamasInCallService.reassertAudioSilence();
            // When a remote-owned call transitions to ACTIVE, ensure MODE_CALL_REDIRECT PCM
            // media is freshly bound to the active call (never stuck on a dead dialing attempt!).
            if ("active".equals(state)) {
                final Context app = context.getApplicationContext();
                if (RemoteRelayClient.get(app).isPartnerOnline()
                        && (!mediaRunning || !mediaStartedWhileActive || DOWNLINK_FRAMES_SENT.get() == 0L)) {
                    final String cid = callId;
                    new Thread(() -> {
                        try {
                            String res;
                            synchronized (MEDIA_LOCK) {
                                if (!cid.equals(activeCallId) || CallRepository.state(cid) != android.telecom.Call.STATE_ACTIVE) return;
                                res = startMedia(app, cid, false);
                            }
                            BridgeLog.info("remote_relay_active_media_ensure call_id=" + cid + " res=" + res);
                        } catch (Throwable ignored) { }
                    }, "itamas-remote-active-media").start();
                }
            }
        }
    }

    public static void replayLiveCallsToRemote(Context context) {
        try {
            Context app = context.getApplicationContext();
            RemoteRelayClient relay = RemoteRelayClient.get(app);
            if (!relay.isPartnerOnline()) return;
            for (String callId : CallRepository.callIDs()) {
                if (android.os.Build.VERSION.SDK_INT >= 33 && CallRepository.isLocallyOwnedOnAndroid(callId)) continue;
                int st = CallRepository.state(callId);
                String wireState = null;
                String direction = "incoming";
                if (st == android.telecom.Call.STATE_RINGING) {
                    wireState = "incoming";
                    direction = "incoming";
                } else if (st == android.telecom.Call.STATE_DIALING || st == android.telecom.Call.STATE_CONNECTING) {
                    wireState = "dialing";
                    direction = "outgoing";
                } else if (st == android.telecom.Call.STATE_ACTIVE || st == android.telecom.Call.STATE_HOLDING) {
                    wireState = "active";
                    direction = CallRepository.isOutgoing(callId) ? "outgoing" : "incoming";
                }
                if (wireState != null) {
                    JSONObject callBody = new JSONObject()
                            .put("direction", direction)
                            .put("state", wireState)
                            .put("number", CallRepository.number(callId))
                            .put("slot_index", CallRepository.slotIndex(app, callId));
                    relay.publishEvent("call_state", callId, 1, callBody);
                    BridgeLog.info("remote_relay_replayed_live_call call_id=" + callId + " state=" + wireState);
                }
            }
        } catch (Exception ignored) { }
    }

    public static void onCallEnded(Context context, String callId) {
        RECOVER_COUNT.set(0);
        if (callId != null && (callId.equals(activeCallId) || activeCallId.isEmpty() || "remote-call".equals(activeCallId))) {
            stopMedia(context);
        }
    }

    private static String startMedia(Context app, String callId) {
        return startMedia(app, callId, false);
    }

    private static String startMedia(Context app, String callId, boolean forceRestart) {
        if (CallRepository.isLocallyOwnedOnAndroid(callId)
                || CallRepository.resolvesToLocalCall(callId)) return "answered_on_android";
        synchronized (MEDIA_LOCK) {
            if (RemoteAudioSessionRegistry.bluetoothReserved()) return "bluetooth_in_use";
            String resolvedCheckId = (callId != null && CallRepository.callIDs().contains(callId))
                    ? callId : CallRepository.firstId();
            String effectiveOwnId = (resolvedCheckId != null && !resolvedCheckId.isEmpty()) ? resolvedCheckId : callId;
            boolean callIsNowActive = effectiveOwnId != null
                    && CallRepository.state(effectiveOwnId) == android.telecom.Call.STATE_ACTIVE;
            boolean staleDialingSession = callIsNowActive && !mediaStartedWhileActive;
            if (mediaRunning && activePcm != null && activePcm.ready() && !forceRestart && !staleDialingSession) {
                activeCallId = effectiveOwnId;
                RemoteAudioSessionRegistry.setCloud(MEDIA_LOCK, true, effectiveOwnId);
                iTamasInCallService.reassertAudioSilence();
                return "media_ready";
            }
            if (mediaRunning && activePcm != null && activePcm.ready() && forceRestart && callIsNowActive
                    && mediaStartedWhileActive && DOWNLINK_FRAMES_SENT.get() >= 5L) {
                // Already streaming healthy active audio — avoid unnecessary glitch on duplicate start_media.
                activeCallId = effectiveOwnId;
                RemoteAudioSessionRegistry.setCloud(MEDIA_LOCK, true, effectiveOwnId);
                iTamasInCallService.reassertAudioSilence();
                return "media_ready";
            }
            if (mediaRunning && staleDialingSession) {
                BridgeLog.info("remote_relay_reopening_pcm_on_active call_id=" + effectiveOwnId);
            }
            stopMediaLocked(app);
            try {
                InetSocketAddress endpoint = RuntimeMode.isStandalone(app)
                        ? VoBLEPCMBackendResolver.resolve(VoBLEPCMBackendResolver.Runtime.STANDALONE, "")
                        : VoBLEPCMBackendResolver.resolve(VoBLEPCMBackendResolver.Runtime.AVF, URI.create(AppConfig.endpoint(app)).getHost());
                boolean incomingCall = CallRepository.isIncoming(callId);
                VoBLEPCMBridgeSession opened;
                try {
                    opened = com.itamas.voble.VerifiedCallAudio.open(app,endpoint,incomingCall);
                } catch (java.net.ConnectException pcmDown) {
                    BridgeLog.info("remote_relay_media_reviving_pcm_bridge");
                    ItamasBridgeManager.ensureAudioBridgeReady(app);
                    VoBLEPCMBridgeSession revived = null;
                    java.net.ConnectException lastErr = pcmDown;
                    for (int attempt = 1; attempt <= 7; attempt++) {
                        try { Thread.sleep(350L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); throw pcmDown; }
                        if (attempt == 4) ItamasBridgeManager.ensureAudioBridgeReady(app);
                        try {
                            revived = com.itamas.voble.VerifiedCallAudio.open(app,endpoint,incomingCall);
                            break;
                        } catch (java.net.ConnectException retryErr) {
                            lastErr = retryErr;
                        }
                    }
                    if (revived == null) throw lastErr;
                    opened = revived;
                } catch (java.io.IOException handoffBusy) {
                    BridgeLog.info("remote_relay_media_handoff_retry reason=" + handoffBusy.getClass().getSimpleName());
                    VoBLEPCMBridgeSession retried = null;
                    java.io.IOException lastIo = handoffBusy;
                    for (long delayMs : new long[]{120L, 250L, 450L}) {
                        try { Thread.sleep(delayMs); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); throw handoffBusy; }
                        if (CallRepository.resolvesToLocalCall(callId)) return "answered_on_android";
                        try {
                            retried = com.itamas.voble.VerifiedCallAudio.open(app,endpoint,incomingCall);
                            break;
                        } catch (java.io.IOException retryErr) {
                            lastIo = retryErr;
                        }
                    }
                    if (retried == null) throw lastIo;
                    opened = retried;
                }
                if (RemoteAudioSessionRegistry.bluetoothReserved()) {
                    opened.close();
                    return "bluetooth_in_use";
                }
                if (CallRepository.resolvesToLocalCall(callId)) {
                    opened.close();
                    return "answered_on_android";
                }
                activePcm = opened;
                activeCallId = callId;
                mediaRunning = true;
                mediaStartedWhileActive = callIsNowActive;
                DOWNLINK_FRAMES_SENT.set(0L);
                UPLINK_QUEUE.clear();
                RemoteRelayClient relay = RemoteRelayClient.get(app);
                relay.clearAudioQueues();
                relay.setAudioListener(pcm16 -> {
                    if (!mediaRunning || pcm16 == null || pcm16.length == 0) return;
                    while (!UPLINK_QUEUE.offer(pcm16)) UPLINK_QUEUE.poll();
                });
                String resolvedLiveId = (callId != null && CallRepository.callIDs().contains(callId))
                        ? callId : CallRepository.firstId();
                String finalOwnId = (resolvedLiveId != null && !resolvedLiveId.isEmpty()) ? resolvedLiveId : callId;
                activeCallId = finalOwnId;
                RemoteAudioSessionRegistry.setCloud(MEDIA_LOCK, true, finalOwnId);
                iTamasInCallService.onRemoteMediaStarted(finalOwnId);
                iTamasInCallService.reassertAudioSilence();

                final VoBLEPCMBridgeSession bound = opened;
                ExecutorService pool = Executors.newFixedThreadPool(2, r -> {
                    Thread t = new Thread(r, "itamas-remote-bridge-media");
                    t.setDaemon(true);
                    return t;
                });
                mediaPumps = pool;
                pool.execute(() -> {
                    try { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
                    byte[] frame = new byte[320];
                    try {
                        java.io.InputStream in = bound.input();
                        while (mediaRunning && activePcm == bound && bound.ready()) {
                            int off = 0;
                            while (off < frame.length) {
                                int n = in.read(frame, off, frame.length - off);
                                if (n < 0) throw new java.io.EOFException("remote_pcm_eof");
                                if (n > 0) off += n;
                            }
                            DOWNLINK_FRAMES_SENT.incrementAndGet();
                            relay.sendAudioPcm(frame.clone());
                        }
                    } catch (Exception err) {
                        synchronized (MEDIA_LOCK) {
                            if (!mediaRunning || activePcm != bound) return;
                            final String recoverId = activeCallId;
                            BridgeLog.info("remote_relay_downlink_stopped reason=" + err.getClass().getSimpleName());
                            stopMediaLocked(app);
                            final long failedEpoch = mediaEpoch;
                            if (recoverId != null && !recoverId.isEmpty()
                                    && CallRepository.state(recoverId) == android.telecom.Call.STATE_ACTIVE
                                    && RECOVER_COUNT.incrementAndGet() <= 3) {
                                BridgeLog.info("remote_relay_bridge_auto_recovering call_id=" + recoverId);
                                new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                                    if (!mediaRunning && CallRepository.state(recoverId) == android.telecom.Call.STATE_ACTIVE) {
                                        new Thread(() -> {
                                            synchronized (MEDIA_LOCK) {
                                                if (mediaEpoch != failedEpoch || mediaRunning
                                                        || CallRepository.state(recoverId) != android.telecom.Call.STATE_ACTIVE) return;
                                                startMedia(app, recoverId, false);
                                            }
                                        }, "itamas-remote-recover").start();
                                    }
                                }, 300L);
                            }
                        }
                    }
                });
                pool.execute(() -> {
                    try { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO); } catch (Throwable ignored) { }
                    try {
                        java.io.OutputStream out = bound.output();
                        while (mediaRunning && activePcm == bound && bound.ready()) {
                            byte[] pcm = UPLINK_QUEUE.take();
                            out.write(pcm);
                            out.flush();
                        }
                    } catch (InterruptedException ignored) {
                        Thread.currentThread().interrupt();
                    } catch (Exception err) {
                        synchronized (MEDIA_LOCK) {
                            if (!mediaRunning || activePcm != bound) return;
                            BridgeLog.info("remote_relay_uplink_stopped reason=" + err.getClass().getSimpleName());
                            stopMedia(app);
                        }
                    }
                });
                BridgeLog.info("remote_relay_media_started call_id=" + callId);
                return "media_ready";
            } catch (Exception err) {
                BridgeLog.error("remote_relay_media_start_failed", err);
                stopMediaLocked(app);
                return err.getClass().getSimpleName();
            }
        }
    }

    public static void stopMedia(Context context) {
        synchronized (MEDIA_LOCK) {
            stopMediaLocked(context.getApplicationContext());
        }
    }

    private static void stopMediaLocked(Context app) {
        mediaEpoch++;
        mediaRunning = false;
        mediaStartedWhileActive = false;
        DOWNLINK_FRAMES_SENT.set(0L);
        RemoteRelayClient.get(app).setAudioListener(null);
        RemoteRelayClient.get(app).clearAudioQueues();
        UPLINK_QUEUE.clear();
        String previousId = activeCallId;
        RemoteAudioSessionRegistry.setCloud(MEDIA_LOCK, false, null);
        activeCallId = "";
        if (previousId != null && !previousId.isEmpty()) {
            iTamasInCallService.onRemoteMediaStopped(previousId);
        }
        ExecutorService pool = mediaPumps;
        mediaPumps = null;
        if (pool != null) pool.shutdownNow();
        VoBLEPCMBridgeSession b = activePcm;
        activePcm = null;
        if (b != null) {
            try { b.close(); } catch (Exception ignored) { }
        }
    }

    private static void pushMetricsAsync(Context app) {
        try {
            RemoteRelayClient relay = RemoteRelayClient.get(app);
            if (relay.isPartnerOnline()) {
                relay.publishEvent("metrics_update", "", 0, buildDeviceSnapshot(app));
            }
        } catch (Exception ignored) { }
    }

    private static PowerManager.WakeLock acquireShortWakeLock(Context app, String tag, long timeoutMs) {
        try {
            PowerManager pm = app.getSystemService(PowerManager.class);
            if (pm == null) return null;
            PowerManager.WakeLock wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, tag);
            wl.setReferenceCounted(false);
            wl.acquire(timeoutMs);
            return wl;
        } catch (Throwable ignored) {
            return null;
        }
    }

    private static void releaseWakeLock(PowerManager.WakeLock wl) {
        if (wl == null) return;
        try {
            if (wl.isHeld()) wl.release();
        } catch (Throwable ignored) { }
    }
}
