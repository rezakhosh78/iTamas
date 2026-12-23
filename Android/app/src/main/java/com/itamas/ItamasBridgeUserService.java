package com.itamas;

import android.content.Context;
import android.media.AudioManager;
import android.net.Uri;
import android.provider.BaseColumns;
import android.provider.Telephony;
import android.os.Binder;
import android.os.Build;
import android.os.IBinder;
import android.os.Parcel;
import android.os.Process;
import android.os.RemoteException;
import android.telephony.SmsManager;
import android.util.Log;

import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.io.InputStreamReader;
import java.net.NetworkInterface;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;

import org.json.JSONArray;
import org.json.JSONObject;

public final class ItamasBridgeUserService extends Binder {
    private static final String TAG = "iTamasBridge";
    private static final int DESTROY_TRANSACTION = 16777115;
    private static final int DESTROY_TRANSACTION_AIDL = 16777114;

    private final Object lock = new Object();
    private final Object audioLock = new Object();
    private final BoundedAudioOperation audioOperations = new BoundedAudioOperation(3500);
    private String sourceApk = "";
    private String packageName = "";
    private boolean standalonePCM;
    private java.lang.Process bridgeProcess;
    private boolean bridgeDesired;
    private int bridgeLaunchCount;
    private int bridgeLastExit = -1;
    private String bridgeLastOutput = "none";
    private volatile boolean shuttingDown;
    private android.net.LocalServerSocket bridgeOwnership;
    private Context serviceContext;
    private volatile LocalOutputMuteController outputMute;
    private volatile String outputStrategy = "vowlan";
    private volatile CallOutputPolicyMute callOutputPolicyMute;
    static final int SERVICE_REVISION = Build.VERSION.SDK_INT >= 33 ? 43 : 41;
    private final StandbyCallOutput standby = new StandbyCallOutput();
    private Object standbyClient;
    private boolean standbyLocal;
    private volatile boolean standbyArmed;
    private AutoCloseable modeObservation;

    void standbyOwner(Object owner, boolean local) {
        verifyIdentity();
        synchronized (audioLock) {
            if (shuttingDown) return;
            standbyClient = owner;
            standbyLocal = local;
            if (modeObservation == null) {
                try {
                    AudioManager am = shellAudioManager();
                    AudioManager.OnModeChangedListener listener = mode -> {
                        synchronized (audioLock) {
                            if (standbyClient != null) refreshStandbyLocked();
                        }
                    };
                    am.addOnModeChangedListener(RADIO_POLL_EXEC, listener);
                    modeObservation = () -> am.removeOnModeChangedListener(listener);
                } catch (Exception | LinkageError unsupported) {
                    Log.w(TAG, "standby mode observation unavailable");
                }
            }
            refreshStandbyLocked();
        }
    }

    void standbyUpdate(Object owner, boolean local) {
        synchronized (audioLock) {
            if (owner != standbyClient) return;
            standbyLocal = local;
            refreshStandbyLocked();
        }
    }

    void standbyClosed(Object owner) {
        synchronized (audioLock) {
            if (owner != standbyClient || owner == null) return;
            standbyClient = null;
            if (modeObservation != null) {
                try { modeObservation.close(); } catch (Exception ignored) { }
                modeObservation = null;
            }
            // Tear down the inner per-call snapshot before restoring standby.
            if (outputMute != null) {
                try { setLocalOutputMuted(false); } catch (Exception ignored) { }
            }
            refreshStandbyLocked();
        }
    }

    private void refreshStandbyLocked() {
        if (Build.VERSION.SDK_INT < 33) return;
        final boolean connected = standbyClient != null && !shuttingDown;
        final boolean local = standbyLocal;
        // Never stack a new idle snapshot on top of a live call. A failed
        // per-call restore must still allow Android's local volume to return.
        if (connected && !local && outputMute != null) return;
        try {
            standbyArmed = audioOperations.run(() -> {
                if (!connected || local) {
                    standby.restore();
                    return false;
                }
                AudioManager audio = shellAudioManager();
                int mode = audio.getMode();
                boolean idle = mode == AudioManager.MODE_NORMAL || mode == AudioManager.MODE_RINGTONE;
                standby.refresh(idle,
                        audio.isStreamMute(AudioManager.STREAM_VOICE_CALL), new SystemCallOutputPolicy());
                return standby.armed();
            });
        } catch (Exception | LinkageError error) {
            standbyArmed = false;
            Log.w(TAG, "standby call output unavailable " + error.getClass().getSimpleName());
        }
    }
    private static final java.util.concurrent.ExecutorService RADIO_POLL_EXEC =
            java.util.concurrent.Executors.newFixedThreadPool(2, r -> {
                Thread t = new Thread(r, "itamas-radio-poll");
                t.setDaemon(true);
                return t;
            });
    private final java.util.concurrent.ConcurrentHashMap<Integer, Long> lastCellPollAtMs =
            new java.util.concurrent.ConcurrentHashMap<>();
    private final java.util.concurrent.ConcurrentHashMap<Integer, java.util.List<android.telephony.CellInfo>> lastCellPollResult =
            new java.util.concurrent.ConcurrentHashMap<>();
    private volatile boolean ussdWokeScreen = false;
    private volatile String lastUssdCode = "";
    private volatile int lastUssdSub = -1;
    private final Object uiAutoLock = new Object();
    private android.os.HandlerThread uiAutoThread;
    private android.app.UiAutomation uiAutomation;
    private volatile long uiAutoLastUsedMs = 0L;
    private static final String SAVED_HOTSPOT_CFG_PATH = "/data/local/tmp/itamas_hotspot_cfg.json";
    private static final String SAVED_WIFI_CREDS_PATH = "/data/local/tmp/itamas_wifi_creds.json";
    private static final String USSD_DUMP_PATH = "/data/local/tmp/itamas_ussd_ui.xml";
    private static final int DEVICE_OUT_WIRED_HEADSET = 0x4;
    private static final int DEVICE_OUT_WIRED_HEADPHONE = 0x8;
    private static final int DEVICE_IN_WIRED_HEADSET = 0x80000010;
    private static final int ROLE_INPUT = 1;
    private static final int ROLE_OUTPUT = 2;
    private static final String VIRTUAL_HEADPHONE_NAME = "iTamas";
    private volatile boolean micMutedByBridge;
    private volatile boolean virtualHeadphoneActive;
    private volatile boolean virtualHeadphoneUnsupported;
    private volatile int activeVirtualDeviceType = -1;
    private volatile int activeVirtualSysDevice = 0;
    private volatile String activeVirtualAddress = "";
    private volatile boolean activeVirtualViaAudioSystem;
    private volatile boolean activeVirtualInputConnected;
    private volatile boolean preferAudioSystemWired = Build.VERSION.SDK_INT >= 33;
    private volatile Boolean pstnRedirectSupportedCache;
    private volatile AudioManager cachedShellAudioManager;
    private final PCMHealthEvidence pcmEvidence = new PCMHealthEvidence();

    public ItamasBridgeUserService() {
        Log.i(TAG, ("created without context uid=" + Process.myUid()).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
    }

    public ItamasBridgeUserService(Context context) {
        serviceContext = context;
        sourceApk = context.getApplicationInfo().sourceDir;
        packageName = context.getPackageName();
        standalonePCM = RuntimeMode.isStandalone(context);
        try { shellContext(); } catch (Throwable ignored) { }
        cleanupOrphanVirtualHeadphone();
        Log.i(TAG, ("created uid=" + Process.myUid() + " rev=" + SERVICE_REVISION).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
    }

    @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags)
            throws RemoteException {
        if (code == IBinder.INTERFACE_TRANSACTION) {
            reply.writeString(PrivilegedBridgeProtocol.DESCRIPTOR);
            return true;
        }
        if (code == DESTROY_TRANSACTION || code == DESTROY_TRANSACTION_AIDL) {
            destroy();
            return true;
        }
        data.enforceInterface(PrivilegedBridgeProtocol.DESCRIPTOR);
        try {
            boolean radioOperation = code == PrivilegedBridgeProtocol.TRANSACTION_NETWORK_MODE
                    || code == PrivilegedBridgeProtocol.TRANSACTION_APN
                    || code == PrivilegedBridgeProtocol.TRANSACTION_HOTSPOT
                    || code == PrivilegedBridgeProtocol.TRANSACTION_HOTSPOT_STATUS;
            long token = radioOperation ? Binder.clearCallingIdentity() : 0;
            String result;
            try {
                result = switch (code) {
                case PrivilegedBridgeProtocol.TRANSACTION_START_BRIDGE -> ensureBridgeStarted();
                case PrivilegedBridgeProtocol.TRANSACTION_STATUS -> status();
                case PrivilegedBridgeProtocol.TRANSACTION_SET_LOCAL_OUTPUT_MUTED -> {
                    boolean target = data.readInt() != 0;
                    // New clients append the transport; older clients read as VoWLAN.
                    yield setLocalOutputMuted(target,
                            data.dataAvail() > 0 ? data.readString() : "vowlan");
                }
                case PrivilegedBridgeProtocol.TRANSACTION_SET_LOCAL_OUTPUT_POLICY ->
                        setLocalOutputMuted(data.readInt() != 0, data.readString(), data.readString());
                case PrivilegedBridgeProtocol.TRANSACTION_AIRPLANE_MODE -> setAirplaneMode(data.readInt() != 0);
                case PrivilegedBridgeProtocol.TRANSACTION_NETWORK_MODE -> setNetworkMode(data.readInt(), data.readString());
                case PrivilegedBridgeProtocol.TRANSACTION_APN -> apn(data.readInt(), data.readString());
                case PrivilegedBridgeProtocol.TRANSACTION_DATA_SIM -> setDataSIM(data.readInt());
                case PrivilegedBridgeProtocol.TRANSACTION_HOTSPOT -> setHotspot(data.readInt() != 0);
                case PrivilegedBridgeProtocol.TRANSACTION_HOTSPOT_STATUS -> hotspotStatus();
                case PrivilegedBridgeProtocol.TRANSACTION_MOBILE_DATA -> setMobileData(data.readInt() != 0);
                case PrivilegedBridgeProtocol.TRANSACTION_HOTSPOT_CONFIG_GET -> getHotspotConfig();
                case PrivilegedBridgeProtocol.TRANSACTION_HOTSPOT_CONFIG_SET -> setHotspotConfig(data.readString());
                case PrivilegedBridgeProtocol.TRANSACTION_ENSURE_DIALER_ROLE -> ensureDialerRole();
                case PrivilegedBridgeProtocol.TRANSACTION_SET_MIC_MUTED -> setLocalMicMuted(data.readInt() != 0);
                case PrivilegedBridgeProtocol.TRANSACTION_SLEEP_SCREEN -> sleepScreen();
                case PrivilegedBridgeProtocol.TRANSACTION_AUDIO_SNAPSHOT -> audioSnapshot();
                case PrivilegedBridgeProtocol.TRANSACTION_SEND_SMS ->
                        sendSms(data.readString(), data.readString(), data.readInt());
                case PrivilegedBridgeProtocol.TRANSACTION_SEND_SMS_CONFIRMED ->
                        sendSms(data.readString(), data.readString(), data.readInt(),
                                data.createTypedArrayList(android.app.PendingIntent.CREATOR));
                case PrivilegedBridgeProtocol.TRANSACTION_SMS_PREFLIGHT -> smsPreflight();
                case PrivilegedBridgeProtocol.TRANSACTION_RESOLVE_SMS_SUBSCRIPTION ->
                        resolveSmsSubscription(data.readString());
                default -> null;
            };
            } finally {
                if (radioOperation) Binder.restoreCallingIdentity(token);
            }
            if (result == null) return super.onTransact(code, data, reply, flags);
            reply.writeNoException();
            reply.writeString(result);
            return true;
        } catch (Throwable error) {
            if (code == PrivilegedBridgeProtocol.TRANSACTION_HOTSPOT
                    || code == PrivilegedBridgeProtocol.TRANSACTION_APN
                    || code == PrivilegedBridgeProtocol.TRANSACTION_NETWORK_MODE) {
                networkDiagnostic(code == PrivilegedBridgeProtocol.TRANSACTION_HOTSPOT ? "hotspot"
                        : code == PrivilegedBridgeProtocol.TRANSACTION_APN ? "apn" : "preferred_network",
                        "transaction_failed", error);
            }
            Log.e(TAG, ("transaction failed code=" + code + diagnosticStack(error)).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
            reply.writeException(new IllegalStateException(safeMessage(error)));
            return true;
        }
    }

    private static boolean requiresMainLooper(String op) {
        return "start_bridge".equals(op)
                || "muted".equals(op)
                || "output_policy".equals(op)
                || "audio_snapshot".equals(op)
                || "mic_muted".equals(op)
                || "send_sms".equals(op);
    }

    String dispatchLocal(org.json.JSONObject request) throws Exception {
        // Keep status and network/shell commands off MainLooper so they execute concurrently
        // on DirectBridgeMain's worker pool without ever blocking status() or hitting a 5s cap.
        String op = request.optString("op", "");
        if (requiresMainLooper(op) && android.os.Looper.getMainLooper() != null
                && android.os.Looper.myLooper() != android.os.Looper.getMainLooper()) {
            java.util.concurrent.FutureTask<String> task = new java.util.concurrent.FutureTask<>(() -> dispatchLocal(request));
            new android.os.Handler(android.os.Looper.getMainLooper()).post(task);
            try { return task.get(8, java.util.concurrent.TimeUnit.SECONDS); }
            catch (java.util.concurrent.ExecutionException error) {
                if (error.getCause() instanceof Exception cause) throw cause;
                throw new IllegalStateException("service dispatch failed", error.getCause());
            } catch (Exception error) { task.cancel(false); throw error; }
        }
        verifyIdentity();
        return switch (request.optString("op", "")) {
            case "start_bridge" -> ensureBridgeStarted();
            case "status" -> status();
            case "muted" -> setLocalOutputMuted(request.optBoolean("muted", false));
            case "output_policy" -> setLocalOutputMuted(request.optBoolean("muted", false),
                    request.optString("transport", "vowlan"), request.getString("policy"));
            case "audio_snapshot" -> audioSnapshot();
            case "airplane_set" -> setAirplaneMode(request.getBoolean("enabled"));
            case "network_set" -> setNetworkMode(request.getInt("subscription"), request.getString("mode"));
            case "apn" -> apn(request.getInt("subscription"), request.getString("value"));
            case "data_sim" -> setDataSIM(request.getInt("subscription"));
            case "hotspot_set" -> setHotspot(request.getBoolean("enabled"));
            case "hotspot_status" -> hotspotStatus();
            case "mobile_data_set" -> setMobileData(request.getBoolean("enabled"));
            case "hotspot_config_get" -> getHotspotConfig();
            case "hotspot_config_set" -> setHotspotConfig(request.getString("config"));
            case "wifi_set" -> setWifiEnabled(request.getBoolean("enabled"));
            case "wifi_status" -> wifiStatus();
            case "wifi_scan" -> wifiScanAndList();
            case "wifi_connect" -> wifiConnect(request.getString("config"));
            case "wifi_forget" -> wifiForget(request.getInt("network_id"));
            case "ussd" -> sendUssd(request.optInt("subscription", -1), request.optString("code", ""));
            case "ussd_reply" -> ussdReply(request.optString("input", ""));
            case "ussd_cancel" -> ussdCancel();
            case "ussd_wait_dialog" -> waitUssdDialog(request.optBoolean("force_dismiss", false));
            case "radio_snapshot" -> radioSnapshot();
            case "preferred_networks" -> preferredNetworksSnapshot();
            case "ensure_dialer_role" -> ensureDialerRole();
            case "mic_muted" -> setLocalMicMuted(request.optBoolean("muted", false));
            case "sleep_screen" -> sleepScreen();
            case "send_sms" -> sendSms(request.optString("destination", ""), request.optString("body", ""),
                    request.optInt("subscription_id", -1));
            case "recent_sms" -> recentSms(request.optLong("since_ms", 0L), request.optInt("limit", 20));
            default -> throw new IllegalArgumentException("unknown operation");
        };
    }

    /** Synthetic text division only; never calls a send API. */
    private String smsPreflight() {
        long identity = Binder.clearCallingIdentity();
        String stage = "manager";
        try {
            SmsManager manager = smsManagerForSubscription(-1);
            if (manager == null) return "error:no_service";
            stage = "divide";
            var parts = manager.divideMessage("iTamas preflight");
            return "ready:parts=" + (parts == null ? 0 : parts.size()) + " appops_attribution=true";
        } catch (Exception error) {
            StringBuilder result = new StringBuilder("error:" + stage + ":" + error.getClass().getSimpleName());
            for (int i = 0; i < Math.min(5, error.getStackTrace().length); i++) {
                var frame = error.getStackTrace()[i];
                result.append(" at ").append(frame.getClassName()).append('.').append(frame.getMethodName());
            }
            return result.toString();
        } finally { Binder.restoreCallingIdentity(identity); }
    }

    private String recentSms(long sinceMs, int limit) {
        long identity = Binder.clearCallingIdentity();
        try {
            Context ctx = shellContext();
            int safeLimit = Math.max(1, Math.min(50, limit));
            long cutoff = sinceMs > 0L ? sinceMs : (System.currentTimeMillis() - 10L * 60L * 1_000L);
            String[] projection = {
                    android.provider.BaseColumns._ID,
                    android.provider.Telephony.Sms.ADDRESS,
                    android.provider.Telephony.Sms.BODY,
                    android.provider.Telephony.Sms.DATE,
                    android.provider.Telephony.Sms.DATE_SENT,
                    "sub_id"
            };
            org.json.JSONArray items = new org.json.JSONArray();
            try (android.database.Cursor cursor = ctx.getContentResolver().query(
                    android.provider.Telephony.Sms.CONTENT_URI,
                    projection,
                    android.provider.Telephony.Sms.TYPE + " = 1 AND " + android.provider.Telephony.Sms.DATE + " >= ?",
                    new String[]{Long.toString(cutoff)},
                    android.provider.BaseColumns._ID + " DESC")) {
                if (cursor != null) {
                    int count = 0;
                    while (count < safeLimit && cursor.moveToNext()) {
                        String body = cursor.getString(2);
                        if (body == null || body.isEmpty()) continue;
                        items.put(new org.json.JSONObject()
                                .put("id", cursor.getLong(0))
                                .put("address", cursor.getString(1) == null ? "" : cursor.getString(1))
                                .put("body", body)
                                .put("date", cursor.getLong(3))
                                .put("date_sent", cursor.getLong(4))
                                .put("sub_id", cursor.getInt(5)));
                        count++;
                    }
                }
            }
            return items.toString();
        } catch (Throwable ignored) {
            return "[]";
        } finally {
            Binder.restoreCallingIdentity(identity);
        }
    }

    private String sendSms(String destination, String body, int subscriptionId) {
        return sendSms(destination, body, subscriptionId, null);
    }

    private String sendSms(String destination, String body, int subscriptionId,
            ArrayList<android.app.PendingIntent> sentIntents) {
        if (serviceContext == null) return "error:no_context";
        if (destination == null || destination.trim().isEmpty()
                || body == null || body.trim().isEmpty()) return "error:invalid";
        long identity = Binder.clearCallingIdentity();
        String stage = "manager";
        try {
            SmsManager manager = smsManagerForSubscription(subscriptionId);
            if (manager == null) return "error:no_service";
            stage = "divide";
            ArrayList<String> parts = manager.divideMessage(body);
            if (parts == null || parts.isEmpty()) return "error:divide";
            if (sentIntents != null && (sentIntents.size() != parts.size()
                    || sentIntents.contains(null))) return "error:prepare:callback_count";
            stage = "send";
            if (parts.size() == 1) {
                manager.sendTextMessage(destination, null, parts.get(0),
                        sentIntents == null ? null : sentIntents.get(0), null);
            } else {
                manager.sendMultipartTextMessage(destination, null, parts, sentIntents, null);
            }
            Log.i(TAG, ("itamas_sms_accepted segments=" + parts.size()).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
            return "ok:" + parts.size();
        } catch (SecurityException error) {
            Log.w(TAG, "itamas_sms_permission_denied");
            return "error:" + ("send".equals(stage) ? "send_unknown:" : "prepare:") + "SecurityException";
        } catch (Exception error) {
            StringBuilder frames = new StringBuilder();
            for (int i = 0; i < Math.min(6, error.getStackTrace().length); i++) {
                var frame = error.getStackTrace()[i];
                frames.append(" at ").append(frame.getClassName()).append('.').append(frame.getMethodName());
            }
            Log.w(TAG, ("itamas_sms_failed stage=" + stage + " type=" + error.getClass().getSimpleName() + frames).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
            return "error:" + ("send".equals(stage) ? "send_unknown:" : "prepare:") + error.getClass().getSimpleName();
        } finally {
            Binder.restoreCallingIdentity(identity);
        }
    }

    private SmsManager smsManagerForSubscription(int subscriptionId) throws Exception {
        return PrivilegedSmsRuntime.manager(serviceContext, subscriptionId);
    }

    private String resolveSmsSubscription(String key) {
        if (serviceContext == null || key == null || key.isEmpty() || key.length() > 8192) return "-1";
        long identity = Binder.clearCallingIdentity();
        try {
            // Initialize the telephony registry and obtain a correctly attributed
            // shell context, just as the existing authorized SMS sender does.
            smsManagerForSubscription(-1);
            Context context = serviceContext;
            if (Process.myUid() == 2000) {
                Class<?> activityThread = Class.forName("android.app.ActivityThread");
                Object thread = activityThread.getMethod("currentActivityThread").invoke(null);
                Context system = (Context) activityThread.getMethod("getSystemContext").invoke(thread);
                context = system.createPackageContext("com.android.shell", 0);
            }
            int subscription = DefaultCallAccount.smsSubscription(DefaultCallAccount.snapshot(context), key);
            var subscriptions = context.getSystemService(android.telephony.SubscriptionManager.class);
            if (subscriptions == null || subscriptions.getActiveSubscriptionInfo(subscription) == null) return "-1";
            return Integer.toString(subscription);
        } catch (Exception error) { return "-1"; }
        finally { Binder.restoreCallingIdentity(identity); }
    }

    private String ensureBridgeStarted() throws IOException {
        synchronized (lock) {
            verifyIdentity();
            if (shuttingDown) throw new IOException("privileged service is stopping");
            bridgeDesired = true;
            if (bridgeProcess != null && bridgeProcess.isAlive()) return statusLocked();
            if (sourceApk.isEmpty()) throw new IOException("application source path unavailable");
            // AVF mode must not spawn a bridge that can only exit and restart
            // forever when the AVF tap has not been created yet. Standalone uses
            // loopback and does not require this interface.
            if (!standalonePCM && NetworkInterface.getByName("avf_tap_fixed") == null) {
                throw new IOException("AVF interface unavailable: avf_tap_fixed");
            }
            // A supervisor must own the bridge before it can retire any PCM
            // process. Root and iTamas must never kill each other's live child.
            stopStaleAudioBridges();
            if (bridgeOwnership == null) {
                try {
                    bridgeOwnership = new android.net.LocalServerSocket("itamas-pcm-owner-v2-" + packageName);
                } catch (IOException busySocket) {
                    // Retry once after brief settle; if an orphaned socket lingers from an older APK
                    // before reboot, stale PCM children are already retired above so proceed safely.
                    try { Thread.sleep(250); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
                    try {
                        bridgeOwnership = new android.net.LocalServerSocket("itamas-pcm-owner-v2-" + packageName);
                    } catch (IOException stillBusy) {
                        Log.w(TAG, "ownership_socket_busy_proceeding");
                    }
                }
            }
            List<String> command = new ArrayList<>();
            command.add("/system/bin/app_process");
            command.add("/system/bin");
            command.add("com.airsim.bridge.PhoneAudioBridge");
            command.add(standalonePCM ? "--listen-host" : "--listen-interface");
            command.add(standalonePCM ? "127.0.0.1" : "avf_tap_fixed");
            command.add("--listen-port");
            command.add("17580");
            ProcessBuilder builder = new ProcessBuilder(command).redirectErrorStream(true);
            builder.environment().put("CLASSPATH", sourceApk);
            if (Boolean.getBoolean("itamas.direct.audio"))
                builder.environment().put("ITAMAS_DIRECT_AUDIO", "1");
            bridgeProcess = builder.start();
            bridgeLaunchCount++;
            pcmEvidence.reset();
            java.lang.Process launched = bridgeProcess;
            Thread monitor = new Thread(() -> monitorBridge(launched), "airsim-itamas-pcm-monitor");
            monitor.setDaemon(true);
            monitor.start();
            Log.i(TAG, ("Audio Bridge process started").replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
            return statusLocked();
        }
    }

    private void stopStaleAudioBridges() throws IOException {
        List<Integer> stalePids = findStaleAudioBridgePids();
        for (int pid : stalePids) {
            Log.w(TAG, ("stopping stale Audio Bridge pid=" + pid).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
            Process.killProcess(pid);
        }
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
        while (!stalePids.isEmpty() && System.nanoTime() < deadline) {
            stalePids.removeIf(pid -> !new File("/proc/" + pid).exists());
            if (!stalePids.isEmpty()) {
                try { Thread.sleep(50); }
                catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt();
                    throw new IOException("interrupted while stopping stale Audio Bridge", interrupted);
                }
            }
        }
        if (!stalePids.isEmpty()) {
            throw new IOException("stale Audio Bridge did not exit pid=" + stalePids.get(0));
        }
    }

    private List<Integer> findStaleAudioBridgePids() {
        List<Integer> result = new ArrayList<>();
        File[] entries = new File("/proc").listFiles();
        if (entries == null) return result;
        int ownerPid = Process.myPid();
        for (File entry : entries) {
            int candidatePid;
            try { candidatePid = Integer.parseInt(entry.getName()); }
            catch (NumberFormatException ignored) { continue; }
            try {
                String commandLine = new String(
                        Files.readAllBytes(new File(entry, "cmdline").toPath()),
                        StandardCharsets.UTF_8);
                String processEnvironment = new String(
                        Files.readAllBytes(new File(entry, "environ").toPath()),
                        StandardCharsets.UTF_8);
                if (PhoneAudioBridgeProcessPolicy.isStaleBridge(
                        candidatePid, ownerPid, commandLine, processEnvironment, packageName)) {
                    result.add(candidatePid);
                }
            } catch (IOException | SecurityException ignored) {
                // Android hides most unrelated /proc entries. Same-UID bridge processes remain readable.
            }
        }
        return result;
    }

    private void monitorBridge(java.lang.Process launched) {
        try (BufferedReader reader = new BufferedReader(new InputStreamReader(
                launched.getInputStream(), StandardCharsets.UTF_8))) {
            String line;
            while ((line = reader.readLine()) != null) {
                synchronized (lock) {
                    if (bridgeProcess == launched) {
                        pcmEvidence.observe(line);
                        // app_process runs as shell: its BridgeLog cannot write the app's
                        // private diagnostic file. Carry its last output over Binder instead.
                        String category = line.contains("\"event\":\"direct_audio_fallback\"") ? "direct_audio_fallback"
                                : line.contains("\"event\":\"session_error\"") ? "session_error"
                                : line.contains("\"event\":\"bridge_error\"") ? "bridge_error"
                                : line.contains("\"event\":\"listener_restarting\"") ? "listener_restarting"
                                : line.contains("\"event\":\"bridge_listening\"") ? "bridge_listening"
                                : "output";
                        String type = "unknown";
                        java.util.regex.Matcher match = java.util.regex.Pattern.compile(
                                "\\\"error_class\\\"\\s*:\\s*\\\"([A-Za-z0-9_.$]{1,80})\\\"").matcher(line);
                        if (match.find()) type = match.group(1);
                        if (!"output".equals(category)) {
                            // Preserve the first backend failure across the subsequent
                            // client_closed event, which otherwise hides the cause.
                            if (!bridgeLastOutput.startsWith("direct_audio_fallback")
                                    || category.equals("direct_audio_fallback"))
                                bridgeLastOutput = category + ":" + type;
                        }
                        else if (bridgeLastOutput.equals("none") || bridgeLastOutput.startsWith("output:"))
                            bridgeLastOutput = "output:" + line.replaceAll("[^A-Za-z0-9_.$:]", "_")
                                    .substring(0, Math.min(100, line.length()));
                    }
                }
                if (line.contains("\"event\":\"legacy_audio_probe\"")
                        || line.contains("\"event\":\"legacy_capture_selected\"")
                        || line.contains("\"event\":\"legacy_capture_exhausted\"")) {
                    String safeLine = line.replaceAll("[^A-Za-z0-9_.,:;={}\"/\\- ]", "_");
                    if (safeLine.length() > 360) safeLine = safeLine.substring(0, 360);
                    BridgeLog.info("pcm_legacy_diag " + safeLine);
                }
                if (line.contains("\"event\":\"incoming_tx_rebound\"")) {
                    java.util.regex.Matcher resM = java.util.regex.Pattern.compile(
                            "\\\"result\\\"\\s*:\\s*\\\"([A-Za-z0-9_.-]{1,32})\\\"").matcher(line);
                    java.util.regex.Matcher msM = java.util.regex.Pattern.compile(
                            "\\\"elapsed_ms\\\"\\s*:\\s*(-?\\d{1,9})").matcher(line);
                    BridgeLog.info("pcm_incoming_tx_rebound result="
                            + (resM.find() ? resM.group(1) : "unknown")
                            + " elapsed_ms=" + (msM.find() ? msM.group(1) : "-1"));
                }
                if (line.contains("\"event\":\"bridge_error\"")
                        || line.contains("\"event\":\"listener_restarting\"")) {
                    // Keep only the failure category in the app diagnostics;
                    // arbitrary shell output can contain private device data.
                    java.util.regex.Matcher type = java.util.regex.Pattern.compile(
                            "\\\"error_class\\\"\\s*:\\s*\\\"([A-Za-z0-9_.$]{1,80})\\\"").matcher(line);
                    BridgeLog.info("pcm_process_failure event="
                            + (line.contains("bridge_error") ? "bridge_error" : "listener_restarting")
                            + " type=" + (type.find() ? type.group(1) : "unknown"));
                }
                Log.i("iTamasPCM", (line).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
            }
        } catch (IOException error) {
            Log.w(TAG, ("Audio Bridge log stream ended" + diagnosticStack(error)).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
        }
        int exit = -1;
        try { exit = launched.waitFor(); }
        catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); }
        boolean restart;
        synchronized (lock) {
            if (bridgeProcess == launched) {
                bridgeLastExit = exit;
                bridgeProcess = null;
            }
            restart = bridgeDesired && !shuttingDown;
        }
        Log.w(TAG, ("Audio Bridge exited code=" + exit + " restart=" + restart).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
        BridgeLog.info("pcm_process_exit code=" + exit + " restart=" + restart);
        if (restart) {
            try {
                Thread.sleep(1_000);
                ensureBridgeStarted();
            } catch (Throwable error) {
                Log.e(TAG, ("Audio Bridge restart failed" + diagnosticStack(error)).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]"));
            }
        }
    }

    private String setLocalOutputMuted(boolean muted) throws Exception {
        return setLocalOutputMuted(muted, "vowlan");
    }

    private String setLocalOutputMuted(boolean muted, String transport) throws Exception {
        return setLocalOutputMuted(muted, transport, "mute");
    }

    private String setLocalOutputMuted(boolean muted, String transport, String policy) throws Exception {
        synchronized (audioLock) {
            verifyIdentity();
            boolean reserve = muted && "mute_answer".equals(policy);
            boolean passive = muted && "mute_ringing".equals(policy);
            if (reserve || passive) policy = "mute"; // Retain the original volume snapshot.
            LocalOutputMuteController.Strategy desired = LocalOutputMuteController.wireStrategy(policy);
            outputStrategy = "voble".equals(transport) ? "voble" : "vowlan";
            if (!muted) {
                String result = outputMute == null ? "local_output_unchanged" : outputMute.setMuted(false);
                outputMute = null;
                if (standbyClient != null) refreshStandbyLocked();
                return result;
            }
            if (outputMute != null && !outputMute.policyName().equals(policy)) {
                // Restore the previous reduction before preserving user volume.
                // Keep the old snapshot if restoration fails so cleanup can retry.
                outputMute.setMuted(false);
                outputMute = null;
            }
            if (outputMute == null) outputMute = new LocalOutputMuteController(audioBackend(), desired);
            // A transport change does not own a new volume snapshot: all modes
            // obey this separate, user-selected output/capture policy.
            if (reservedAnswerOutput && passive) {
                audioOperations.run(() -> setVirtualHeadphoneState(shellAudioManager(), false));
            }
            String result = outputMute.setMuted(true);
            if (reserve && Build.VERSION.SDK_INT >= 33 && (!virtualHeadphoneActive || reservedAnswerOutput)) {
                try {
                    String route = audioOperations.run(() -> reserveAnswerOutput(shellAudioManager()));
                    return result + " answer_output=" + route;
                } catch (Exception unavailable) {
                    return result + " answer_output=deferred";
                }
            }
            return result;
        }
    }

    private String setLocalMicMuted(boolean muted) throws Exception {
        verifyIdentity();
        AudioManager audio = shellAudioManager();
        return audioOperations.run(() -> {
            audio.setMicrophoneMute(muted);
            micMutedByBridge = muted;
            return "mic_muted=" + audio.isMicrophoneMute();
        });
    }

    private String sleepScreen() throws Exception {
        verifyIdentity();
        try {
            Context ctx = serviceContext;
            if (ctx != null) {
                android.os.PowerManager pm = ctx.getSystemService(android.os.PowerManager.class);
                if (pm != null && !pm.isInteractive()) return "already_asleep";
            }
        } catch (Throwable ignored) { }
        java.lang.Process proc = new ProcessBuilder("/system/bin/input", "keyevent", "223")
                .redirectErrorStream(true).start();
        try {
            boolean finished = proc.waitFor(2, TimeUnit.SECONDS);
            if (!finished) proc.destroyForcibly();
            return finished ? "ok" : "timeout";
        } catch (InterruptedException error) {
            Thread.currentThread().interrupt();
            proc.destroyForcibly();
            return "interrupted";
        }
    }

    private LocalOutputMuteController.Backend audioBackend() throws Exception {
        AudioManager audio = shellAudioManager();
        return new LocalOutputMuteController.Backend() {
            public boolean isMuted() throws Exception {
                return audioOperations.run(() -> audio.isStreamMute(AudioManager.STREAM_VOICE_CALL));
            }
            public int volume() throws Exception {
                return audioOperations.run(() -> audibleCallVolume(audio));
            }
            public int minimumVolume() throws Exception {
                return audioOperations.run(() -> audio.getStreamMinVolume(AudioManager.STREAM_VOICE_CALL));
            }
            public int maxVolume() throws Exception {
                return audioOperations.run(() -> audio.getStreamMaxVolume(AudioManager.STREAM_VOICE_CALL));
            }
            public void setVolume(int volume) throws Exception {
                audioOperations.run(() -> {
                    try {
                        audio.setStreamVolume(AudioManager.STREAM_VOICE_CALL, volume, 0);
                    } catch (IllegalArgumentException clamped) {
                        if (volume == 0) {
                            int minV = audio.getStreamMinVolume(AudioManager.STREAM_VOICE_CALL);
                            audio.setStreamVolume(AudioManager.STREAM_VOICE_CALL, Math.max(0, minV), 0);
                        } else {
                            throw clamped;
                        }
                    }
                    return null;
                });
            }
            public void setMuted(boolean muted) throws Exception {
                audioOperations.run(() -> {
                    try {
                        audio.adjustStreamVolume(AudioManager.STREAM_VOICE_CALL,
                                muted ? AudioManager.ADJUST_MUTE : AudioManager.ADJUST_UNMUTE, 0);
                    } catch (Throwable ignored) { }
                    if (muted) {
                        zeroVoiceOutputsViaAudioService(audio);
                    }
                    return null;
                });
            }
            public void setSpeakerphoneOff() throws Exception {
                audioOperations.run(() -> {
                    if (virtualHeadphoneActive) {
                        routeToVirtualHeadphone(audio);
                        if (audio.isSpeakerphoneOn()) audio.setSpeakerphoneOn(false);
                        return null;
                    }
                    if (Build.VERSION.SDK_INT >= 31) {
                        try {
                            android.media.AudioDeviceInfo current = audio.getCommunicationDevice();
                            if (current != null && current.getType() == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) {
                                audio.clearCommunicationDevice();
                            }
                            if (audio.isSpeakerphoneOn()
                                    || (current != null && current.getType() == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)) {
                                for (android.media.AudioDeviceInfo candidate : audio.getAvailableCommunicationDevices()) {
                                    if (candidate.getType() == android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) {
                                        audio.setCommunicationDevice(candidate);
                                        break;
                                    }
                                }
                            }
                        } catch (Throwable ignored) { }
                    }
                    if (audio.isSpeakerphoneOn()) audio.setSpeakerphoneOn(false);
                    return null;
                });
            }
            public void restoreSpeakerphone() throws Exception {
                if (Build.VERSION.SDK_INT < 31) return;
                audioOperations.run(() -> {
                    try { audio.clearCommunicationDevice(); }
                    catch (Throwable ignored) { }
                    return null;
                });
            }
            public String enableVirtualHeadphone() throws Exception {
                return audioOperations.run(() -> setVirtualHeadphoneState(audio, true));
            }
            public void disableVirtualHeadphone() throws Exception {
                audioOperations.run(() -> { setVirtualHeadphoneState(audio, false); return null; });
            }
            public void prepareOutputMute(boolean originalMuted) throws Exception {
                try {
                    callOutputPolicyMute = CallOutputPolicyMute.prepareWithin(
                            audioOperations, new SystemCallOutputPolicy(), originalMuted);
                } catch (Throwable ignored) {
                    callOutputPolicyMute = null;
                }
            }
            public void applyOutputMute() throws Exception {
                audioOperations.run(() -> {
                    boolean policyZeroed = false;
                    if (callOutputPolicyMute != null) {
                        try {
                            callOutputPolicyMute.apply();
                            policyZeroed = callOutputPolicyMute.applied();
                        } catch (Throwable ignored) { }
                    }
                    if (!policyZeroed) {
                        zeroVoiceOutputsViaAudioService(audio);
                    }
                    if (virtualHeadphoneActive) {
                        routeToVirtualHeadphone(audio);
                    }
                    return null;
                });
            }
            public void restoreOutputMute() throws Exception {
                if (callOutputPolicyMute == null) return;
                audioOperations.run(() -> {
                    try { callOutputPolicyMute.restore(); }
                    finally { callOutputPolicyMute = null; }
                    return null;
                });
            }
            public boolean isOutputPolicyApplied() {
                return callOutputPolicyMute != null && callOutputPolicyMute.applied();
            }
        };
    }

    private static final int DEVICE_OUT_USB_HEADSET = 0x4000000;
    private static final int FOR_COMMUNICATION = 0;
    private static final int FORCE_NONE = 0;
    private static final int FORCE_HEADPHONES = 2;

    private void cleanupOrphanVirtualHeadphone() {
        try {
            AudioManager audio = shellAudioManager();
            for (android.media.AudioDeviceInfo device : audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
                int type = device.getType();
                if (type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES
                        || type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET
                        || type == android.media.AudioDeviceInfo.TYPE_USB_HEADSET) {
                    CharSequence product = device.getProductName();
                    if (product != null && VIRTUAL_HEADPHONE_NAME.contentEquals(product)) {
                        int sysDev = sysDeviceForInfoType(type);
                        String addr = "";
                        try { String a = device.getAddress(); if (a != null) addr = a; } catch (Throwable ignored) { }
                        try { invokeAudioServiceWiredState(type, sysDev, addr, 0); } catch (Throwable ignored) { }
                        try { invokeAudioSystemDeviceState(type, sysDev, addr, 0); } catch (Throwable ignored) { }
                        try { invokeAudioManagerWiredState(audio, type, sysDev, addr, 0); } catch (Throwable ignored) { }
                    }
                }
            }
            // Also disconnect any orphan virtual wired headset mic input left from a prior crash.
            for (android.media.AudioDeviceInfo inDev : audio.getDevices(AudioManager.GET_DEVICES_INPUTS)) {
                if (inDev.getType() == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET) {
                    CharSequence product = inDev.getProductName();
                    if (product != null && VIRTUAL_HEADPHONE_NAME.contentEquals(product)) {
                        String addr = "";
                        try { String a = inDev.getAddress(); if (a != null) addr = a; } catch (Throwable ignored) { }
                        setVirtualHeadsetMicInput(audio, addr, false);
                    }
                }
            }
            setAudioForceUse(FOR_COMMUNICATION, FORCE_NONE);
        } catch (Throwable ignored) { }
    }

    private static int sysDeviceForInfoType(int infoType) {
        if (infoType == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET) return DEVICE_OUT_WIRED_HEADSET;
        if (infoType == android.media.AudioDeviceInfo.TYPE_USB_HEADSET) return DEVICE_OUT_USB_HEADSET;
        return DEVICE_OUT_WIRED_HEADPHONE;
    }

    private static void zeroVoiceOutputsViaAudioService(AudioManager audio) {
        int[] devices = {1 /* OUT_EARPIECE */, 2 /* OUT_SPEAKER */, 0x400000 /* OUT_SPEAKER_SAFE */};
        // 1. Direct AudioSystem per-device index zero (best-effort)
        try {
            Class<?> audioSystem = Class.forName("android.media.AudioSystem");
            android.media.AudioAttributes voiceAttrs = new android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build();
            for (int dev : devices) {
                try {
                    audioSystem.getMethod("setStreamVolumeIndexAS", int.class, int.class, boolean.class, int.class)
                            .invoke(null, AudioManager.STREAM_VOICE_CALL, 0, true, dev);
                } catch (Throwable ignored) {
                    try {
                        audioSystem.getMethod("setStreamVolumeIndexAS", int.class, int.class, int.class)
                                .invoke(null, AudioManager.STREAM_VOICE_CALL, 0, dev);
                    } catch (Throwable ignored2) { }
                }
                try {
                    audioSystem.getMethod("setVolumeIndexForAttributes",
                                    android.media.AudioAttributes.class, int.class, int.class)
                            .invoke(null, voiceAttrs, 0, dev);
                } catch (Throwable ignored) { }
            }
        } catch (Throwable ignored) { }

        // Never call global IAudioService.setStreamVolume(0) / setVolumeIndexForAttributes(0),
        // because they zero the active virtual headphone sink and kill MediaTek VOICE_DOWNLINK capture!
        // Telecom handles speaker routing. Do not query the pending communication
        // device here while the virtual headset is being connected.
    }

    private static void setAudioForceUse(int usage, int config) {
        try {
            Class<?> audioSystem = Class.forName("android.media.AudioSystem");
            audioSystem.getMethod("setForceUse", int.class, int.class).invoke(null, usage, config);
        } catch (Throwable ignored) { }
    }

    private boolean isPstnRedirectionSupported(AudioManager audio) {
        if (Build.VERSION.SDK_INT < 33 || audio == null) return false;
        Boolean cached = pstnRedirectSupportedCache;
        if (cached != null) return cached;
        boolean supported = false;
        try {
            Object rc = AudioManager.class.getMethod("isPstnCallAudioInterceptable").invoke(audio);
            supported = Boolean.TRUE.equals(rc);
        } catch (Throwable ignored) { }
        pstnRedirectSupportedCache = supported;
        return supported;
    }

    private volatile boolean reservedAnswerOutput;

    // Run on the serialized output worker during the modem answer handshake. Do not
    // change MODE, open capture, or simulate a headset microphone while ringing.
    private String reserveAnswerOutput(AudioManager audio) throws Exception {
        if (!isPstnRedirectionSupported(audio)) return "unsupported";
        if (reservedAnswerOutput) return checkAnswerRoute(audio);
        for (android.media.AudioDeviceInfo device : audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
            int type = device.getType();
            if (type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES
                    || type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET
                    || type == android.media.AudioDeviceInfo.TYPE_USB_HEADSET) return "wired";
        }
        // Some dialers silence the ringtone before Telecom receives answer().
        // MODE_NORMAL is then expected. Never inject an input or change call mode.
        int type = android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES;
        // Let AudioService publish the route to Telecom first. The native
        // alternative can register a sink without a framework routing callback.
        for (boolean nativePath : new boolean[]{false, true}) {
            int mode = audio.getMode();
            if (mode != AudioManager.MODE_RINGTONE && mode != AudioManager.MODE_NORMAL)
                return "deferred";
            try {
                if (nativePath) invokeAudioSystemDeviceState(type, DEVICE_OUT_WIRED_HEADPHONE, "", 1);
                else invokeAudioServiceWiredState(type, DEVICE_OUT_WIRED_HEADPHONE, "", 1);
            } catch (Exception | LinkageError unavailable) { continue; }
            activeVirtualDeviceType = type;
            activeVirtualSysDevice = DEVICE_OUT_WIRED_HEADPHONE;
            activeVirtualAddress = "";
            activeVirtualViaAudioSystem = nativePath;
            reservedAnswerOutput = true;
            virtualHeadphoneActive = true;
            if (awaitWiredOutputDevice(audio, type, 55L) != null)
                return checkAnswerRoute(audio);
            // Undo an unobserved registration before trying the other API.
            setVirtualHeadphoneState(audio, false);
        }
        return "deferred";
    }

    private String checkAnswerRoute(AudioManager audio) {
        // Routing prediction is diagnostic only. A vendor may change it at ACTIVE.
        try {
            android.media.AudioAttributes voice = new android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH).build();
            java.util.List<android.media.AudioDeviceInfo> devices = audio.getAudioDevicesForAttributes(voice);
            if (devices.isEmpty()) return "registered_unknown";
            for (android.media.AudioDeviceInfo device : devices) {
                if (device.getType() != activeVirtualDeviceType) return "registered_pending";
            }
            return "wired_predicted";
        } catch (RuntimeException | LinkageError unavailable) { return "registered_unknown"; }
    }

    private String setVirtualHeadphoneState(AudioManager audio, boolean connect) {
        try {
            boolean pstnRedirectDevice = isPstnRedirectionSupported(audio);
            if (connect) {
                if (reservedAnswerOutput) {
                    int mode = audio.getMode();
                    if (mode != 5 || !pcmEvidence.isInitialized()) return "deferred_until_redirect";
                    reservedAnswerOutput = false;
                    if (awaitWiredOutputDevice(audio, activeVirtualDeviceType, 0L) == null)
                        setVirtualHeadphoneState(audio, false);
                }
                if (virtualHeadphoneActive) {
                    routeToVirtualHeadphone(audio);
                    return "ok_reassert_" + activeVirtualDeviceType;
                }
                if (pstnRedirectDevice && (audio.getMode() != 5 /* MODE_CALL_REDIRECT */
                        || !pcmEvidence.isInitialized())) {
                    // Stage 1: defer virtual headset hot-plug until PhoneAudioBridge has
                    // ALREADY finished opening AudioRecord+AudioTrack (client_ready) in
                    // MODE_CALL_REDIRECT (5). Hot-plugging before or during open() deadlocks
                    // AudioPolicyService for 2+ seconds on Android 13-16 MediaTek HALs.
                    return "deferred_until_redirect";
                }

                if (virtualHeadphoneUnsupported) {
                    return "err_cached_unsupported";
                }
                for (android.media.AudioDeviceInfo device : audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
                    int type = device.getType();
                    if (type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES
                            || type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET) {
                        CharSequence product = device.getProductName();
                        if (product != null && VIRTUAL_HEADPHONE_NAME.contentEquals(product)) {
                            activeVirtualDeviceType = type;
                            activeVirtualSysDevice = sysDeviceForInfoType(type);
                            virtualHeadphoneActive = true;
                            routeToVirtualHeadphone(audio);
                            return "ok_existing_" + type;
                        }
                        return "already_wired";
                    }
                }
                // On Android 13+ PSTN redirection devices, MODE_CALL_REDIRECT already decouples
                // the built-in mic; prefer output-only TYPE_WIRED_HEADPHONES (4) so AudioPolicyManager
                // never re-patches the active capture/TX input stream mid-answer (eliminates dropout).
                // On legacy Android 10-12, prefer TYPE_WIRED_HEADSET (3) + virtual mic jack.
                Object[][] candidates = pstnRedirectDevice
                        ? new Object[][] {
                            {android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES, DEVICE_OUT_WIRED_HEADPHONE, ""},
                            {android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET, DEVICE_OUT_WIRED_HEADSET, ""},
                            {android.media.AudioDeviceInfo.TYPE_USB_HEADSET, DEVICE_OUT_USB_HEADSET, "card=99;device=0"},
                            {android.media.AudioDeviceInfo.TYPE_USB_HEADSET, DEVICE_OUT_USB_HEADSET, ""}
                        }
                        : new Object[][] {
                            {android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET, DEVICE_OUT_WIRED_HEADSET, ""},
                            {android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES, DEVICE_OUT_WIRED_HEADPHONE, ""},
                            {android.media.AudioDeviceInfo.TYPE_USB_HEADSET, DEVICE_OUT_USB_HEADSET, "card=99;device=0"},
                            {android.media.AudioDeviceInfo.TYPE_USB_HEADSET, DEVICE_OUT_USB_HEADSET, ""}
                        };
                StringBuilder errs = new StringBuilder();
                for (Object[] cand : candidates) {
                    int devType = (Integer) cand[0];
                    int sysDev = (Integer) cand[1];
                    String addr = (String) cand[2];
                    // Fast path when Path B (AudioSystem) already succeeded on this ROM:
                    // avoids burning 120ms + AudioService Binder lock on every incoming answer.
                    if (preferAudioSystemWired) {
                        try {
                            invokeAudioSystemDeviceState(devType, sysDev, addr, 1);
                            if (awaitWiredOutputDevice(audio, devType, 120L) != null) {
                                activeVirtualDeviceType = devType;
                                activeVirtualSysDevice = sysDev;
                                activeVirtualAddress = addr;
                                activeVirtualViaAudioSystem = true;
                                virtualHeadphoneActive = true;
                                if (!pstnRedirectDevice && devType == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET) {
                                    activeVirtualInputConnected = setVirtualHeadsetMicInput(audio, addr, true);
                                }
                                routeToVirtualHeadphone(audio);
                                return "ok_as_" + devType + (activeVirtualInputConnected ? "_mic" : "");
                            }
                            preferAudioSystemWired = false;
                        } catch (Throwable err) {
                            preferAudioSystemWired = false;
                        }
                    }
                    // Path A (preferred on Android 12-16): IAudioService.setWiredDeviceConnectionState
                    // notifies AudioService, Telecom CallAudioRouteStateMachine, AND native AudioPolicyService!
                    try {
                        invokeAudioServiceWiredState(devType, sysDev, addr, 1);
                        if (awaitWiredOutputDevice(audio, devType, 120L) != null) {
                            activeVirtualDeviceType = devType;
                            activeVirtualSysDevice = sysDev;
                            activeVirtualAddress = addr;
                            activeVirtualViaAudioSystem = false;
                            virtualHeadphoneActive = true;
                            if (!pstnRedirectDevice && devType == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET) {
                                activeVirtualInputConnected = setVirtualHeadsetMicInput(audio, addr, true);
                            }
                            routeToVirtualHeadphone(audio);
                            return "ok_ias_" + devType + (activeVirtualInputConnected ? "_mic" : "");
                        }
                        if (errs.length() < 160) errs.append("ias").append(devType).append("=unobs;");
                    } catch (Throwable err) {
                        Throwable cause = (err instanceof java.lang.reflect.InvocationTargetException ite && ite.getCause() != null)
                                ? ite.getCause() : err;
                        if (errs.length() < 160) errs.append("ias").append(devType).append('=').append(cause.getClass().getSimpleName()).append(';');
                    }
                    // Path B: AudioSystem.setDeviceConnectionState (direct native AudioPolicyService;
                    // searches both getDeclaredMethods() & getMethods() for Android 10-16 SDK 29-36).
                    try {
                        invokeAudioSystemDeviceState(devType, sysDev, addr, 1);
                        if (awaitWiredOutputDevice(audio, devType, 120L) != null) {
                            activeVirtualDeviceType = devType;
                            activeVirtualSysDevice = sysDev;
                            activeVirtualAddress = addr;
                            activeVirtualViaAudioSystem = true;
                            preferAudioSystemWired = true;
                            virtualHeadphoneActive = true;
                            if (!pstnRedirectDevice && devType == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET) {
                                activeVirtualInputConnected = setVirtualHeadsetMicInput(audio, addr, true);
                            }
                            routeToVirtualHeadphone(audio);
                            return "ok_as_" + devType + (activeVirtualInputConnected ? "_mic" : "");
                        }
                        if (errs.length() < 160) errs.append("as").append(devType).append("=unobs;");
                    } catch (Throwable err) {
                        Throwable cause = (err instanceof java.lang.reflect.InvocationTargetException ite && ite.getCause() != null)
                                ? ite.getCause() : err;
                        if (errs.length() < 160) errs.append("as").append(devType).append('=').append(cause.getClass().getSimpleName()).append(';');
                    }
                    // Path C: AudioManager hidden API fallback (setWiredDeviceConnectionState / setDeviceConnectionStateForTest).
                    try {
                        invokeAudioManagerWiredState(audio, devType, sysDev, addr, 1);
                        if (awaitWiredOutputDevice(audio, devType, 120L) != null) {
                            activeVirtualDeviceType = devType;
                            activeVirtualSysDevice = sysDev;
                            activeVirtualAddress = addr;
                            activeVirtualViaAudioSystem = false;
                            virtualHeadphoneActive = true;
                            if (!pstnRedirectDevice && devType == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET) {
                                activeVirtualInputConnected = setVirtualHeadsetMicInput(audio, addr, true);
                            }
                            routeToVirtualHeadphone(audio);
                            return "ok_am_" + devType + (activeVirtualInputConnected ? "_mic" : "");
                        }
                    } catch (Throwable ignored) { }
                }
                virtualHeadphoneUnsupported = true;
                return "err_" + (errs.length() == 0 ? "no_device" : errs.toString());
            } else {
                if (!virtualHeadphoneActive) return "inactive";
                int devType = activeVirtualDeviceType > 0
                        ? activeVirtualDeviceType : android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES;
                int sysDev = activeVirtualSysDevice != 0 ? activeVirtualSysDevice : sysDeviceForInfoType(devType);
                String addr = activeVirtualAddress == null ? "" : activeVirtualAddress;
                if (!pstnRedirectDevice) {
                    setAudioForceUse(FOR_COMMUNICATION, FORCE_NONE);
                    if (Build.VERSION.SDK_INT >= 31) {
                        try { audio.clearCommunicationDevice(); } catch (Throwable ignored) { }
                    }
                }
                if (activeVirtualInputConnected) {
                    setVirtualHeadsetMicInput(audio, addr, false);
                }
                try {
                    if (activeVirtualViaAudioSystem) {
                        invokeAudioSystemDeviceState(devType, sysDev, addr, 0);
                    } else {
                        invokeAudioServiceWiredState(devType, sysDev, addr, 0);
                    }
                } catch (Throwable ignored) {
                    try { invokeAudioServiceWiredState(devType, sysDev, addr, 0); } catch (Throwable ignored2) { }
                    try { invokeAudioSystemDeviceState(devType, sysDev, addr, 0); } catch (Throwable ignored3) { }
                    try { invokeAudioManagerWiredState(audio, devType, sysDev, addr, 0); } catch (Throwable ignored4) { }
                }
                reservedAnswerOutput = false; virtualHeadphoneActive = false;
                activeVirtualDeviceType = -1;
                activeVirtualSysDevice = 0;
                activeVirtualAddress = "";
                activeVirtualViaAudioSystem = false;
                activeVirtualInputConnected = false;
                return "disconnected";
            }
        } catch (Throwable error) {
            Throwable cause = (error instanceof java.lang.reflect.InvocationTargetException ite && ite.getCause() != null)
                    ? ite.getCause() : error;
            if (!connect) {
                reservedAnswerOutput = false; virtualHeadphoneActive = false;
                activeVirtualDeviceType = -1;
                activeVirtualSysDevice = 0;
                setAudioForceUse(FOR_COMMUNICATION, FORCE_NONE);
            }
            return "err_" + cause.getClass().getSimpleName();
        }
    }

    private static android.media.AudioDeviceInfo awaitWiredOutputDevice(
            AudioManager audio, int targetType, long waitMs) {
        long deadline = android.os.SystemClock.elapsedRealtime() + waitMs;
        while (true) {
            for (android.media.AudioDeviceInfo dev : audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
                if (dev.getType() == targetType) return dev;
            }
            if (android.os.SystemClock.elapsedRealtime() >= deadline) return null;
            try { Thread.sleep(5L); }
            catch (InterruptedException ie) { Thread.currentThread().interrupt(); return null; }
        }
    }

    private void routeToVirtualHeadphone(AudioManager audio) {
        // On Android 13+ PSTN call-redirection devices, NEVER call setAudioForceUse or
        // setCommunicationDevice: wired-headset auto-routing + CallOutputPolicyMute already
        // silence earpiece/speaker in <100ms, while setCommunicationDevice stalls
        // AudioDeviceBroker for 2-3s and locks a client route override over MODE_CALL_REDIRECT TX!
        if (isPstnRedirectionSupported(audio)) {
            return;
        }
        try {
            if (Build.VERSION.SDK_INT >= 33 && audio.getMode() == 5 /* MODE_CALL_REDIRECT */) {
                return;
            }
        } catch (Throwable ignored) { }
        if (Build.VERSION.SDK_INT >= 31) {
            try {
                android.media.AudioDeviceInfo current = audio.getCommunicationDevice();
                if (current != null) {
                    int ct = current.getType();
                    if (ct == android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES
                            || ct == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET
                            || ct == android.media.AudioDeviceInfo.TYPE_USB_HEADSET) {
                        return;
                    }
                }
            } catch (Throwable ignored) { }
        }
        setAudioForceUse(FOR_COMMUNICATION, FORCE_HEADPHONES);
        if (Build.VERSION.SDK_INT < 31) return;
        int targetType = activeVirtualDeviceType > 0
                ? activeVirtualDeviceType : android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES;
        try {
            for (android.media.AudioDeviceInfo candidate : audio.getAvailableCommunicationDevices()) {
                int t = candidate.getType();
                if (t == targetType
                        || t == android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES
                        || t == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET
                        || t == android.media.AudioDeviceInfo.TYPE_USB_HEADSET) {
                    audio.setCommunicationDevice(candidate);
                    break;
                }
            }
        } catch (Throwable ignored) { }
    }

    /**
     * Calls IAudioService.setWiredDeviceConnectionState directly with explicit caller="com.android.shell"
     * across Android 10-16 (3-arg, 4-arg, and legacy 5-arg signatures).
     */
    private static java.util.List<java.lang.reflect.Method> allMethods(Class<?> cls) {
        java.util.ArrayList<java.lang.reflect.Method> list = new java.util.ArrayList<>();
        java.util.Collections.addAll(list, cls.getDeclaredMethods());
        java.util.Collections.addAll(list, cls.getMethods());
        return list;
    }

    private void invokeAudioServiceWiredState(int deviceInfoType, int audioSystemDevice, String address, int state) throws Exception {
        Class<?> sm = Class.forName("android.os.ServiceManager");
        IBinder binder = (IBinder) sm.getMethod("getService", String.class).invoke(null, "audio");
        if (binder == null) throw new IOException("no_audio_binder");
        Class<?> stubClass = Class.forName("android.media.IAudioService$Stub");
        Object service = stubClass.getMethod("asInterface", IBinder.class).invoke(null, binder);
        if (service == null) throw new IOException("no_audio_service");
        String caller = Process.myUid() == 0 ? "android" : "com.android.shell";

        for (java.lang.reflect.Method method : allMethods(service.getClass())) {
            if (!"setWiredDeviceConnectionState".equals(method.getName())) continue;
            method.setAccessible(true);
            Class<?>[] pts = method.getParameterTypes();
            if (pts.length >= 2 && "android.media.AudioDeviceAttributes".equals(pts[0].getName()) && pts[1] == int.class) {
                Object attrs = createWiredHeadphoneAttributes(pts[0], deviceInfoType, address);
                Object[] args = new Object[pts.length];
                args[0] = attrs;
                args[1] = state;
                boolean matched = true;
                for (int i = 2; i < pts.length; i++) {
                    if (pts[i] == String.class) args[i] = caller;
                    else if (pts[i] == boolean.class) args[i] = Boolean.TRUE; // suppressNoisyIntent = true
                    else if (pts[i] == int.class) args[i] = 0;
                    else { matched = false; break; }
                }
                if (matched) {
                    method.invoke(service, args);
                    return;
                }
            }
            if (pts.length == 5 && pts[0] == int.class && pts[1] == int.class
                    && pts[2] == String.class && pts[3] == String.class && pts[4] == String.class) {
                method.invoke(service, audioSystemDevice, state, address, VIRTUAL_HEADPHONE_NAME, caller);
                return;
            }
        }
        throw new NoSuchMethodException("IAudioService.setWiredDeviceConnectionState");
    }

    private static Object createWiredHeadphoneAttributes(Class<?> attrsClass, int deviceInfoType, String address) throws Exception {
        return createWiredDeviceAttributes(attrsClass, ROLE_OUTPUT, deviceInfoType, address);
    }

    private static Object createWiredDeviceAttributes(Class<?> attrsClass, int role, int deviceInfoType, String address) throws Exception {
        String safeAddr = address == null ? "" : address;
        // Try named constructor first so getProductName() returns "iTamas".
        try {
            var ctor = attrsClass.getDeclaredConstructor(int.class, int.class, String.class, String.class,
                    java.util.List.class, java.util.List.class);
            ctor.setAccessible(true);
            return ctor.newInstance(role, deviceInfoType, safeAddr,
                    VIRTUAL_HEADPHONE_NAME, java.util.Collections.emptyList(), java.util.Collections.emptyList());
        } catch (NoSuchMethodException ignored) { }
        try {
            var ctor = attrsClass.getDeclaredConstructor(int.class, int.class, String.class, String.class);
            ctor.setAccessible(true);
            return ctor.newInstance(role, deviceInfoType, safeAddr, VIRTUAL_HEADPHONE_NAME);
        } catch (NoSuchMethodException ignored) { }
        var ctor = attrsClass.getConstructor(int.class, int.class, String.class);
        return ctor.newInstance(role, deviceInfoType, safeAddr);
    }

    /**
     * Connects/disconnects virtual DEVICE_IN_WIRED_HEADSET (ROLE_INPUT=1, TYPE_WIRED_HEADSET=3)
     * so Android switches cellular TX hardware mic off the built-in mic onto the empty headset jack.
     */
    private boolean setVirtualHeadsetMicInput(AudioManager audio, String address, boolean connect) {
        int state = connect ? 1 : 0;
        String safeAddr = address == null ? "" : address;
        boolean ok = false;
        try {
            Class<?> audioSystem = Class.forName("android.media.AudioSystem");
            for (java.lang.reflect.Method m : allMethods(audioSystem)) {
                if (!"setDeviceConnectionState".equals(m.getName())) continue;
                m.setAccessible(true);
                Class<?>[] pts = m.getParameterTypes();
                if (pts.length >= 2 && "android.media.AudioDeviceAttributes".equals(pts[0].getName()) && pts[1] == int.class) {
                    Object attrs = createWiredDeviceAttributes(pts[0], ROLE_INPUT, android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET, safeAddr);
                    Object[] args = new Object[pts.length];
                    args[0] = attrs;
                    args[1] = state;
                    boolean matched = true;
                    for (int i = 2; i < pts.length; i++) {
                        if (pts[i] == int.class) args[i] = 0;
                        else if (pts[i] == boolean.class) args[i] = Boolean.FALSE;
                        else if (pts[i] == String.class) args[i] = VIRTUAL_HEADPHONE_NAME;
                        else { matched = false; break; }
                    }
                    if (matched) {
                        Object rc = m.invoke(null, args);
                        if (!(rc instanceof Number n) || n.intValue() == 0) {
                            ok = true;
                            break;
                        }
                    }
                }
            }
            if (!ok) {
                try {
                    var m5 = audioSystem.getDeclaredMethod("setDeviceConnectionState",
                            int.class, int.class, String.class, String.class, int.class);
                    m5.setAccessible(true);
                    Object rc = m5.invoke(null, DEVICE_IN_WIRED_HEADSET, state, safeAddr, VIRTUAL_HEADPHONE_NAME, 0);
                    if (!(rc instanceof Number n) || n.intValue() == 0) ok = true;
                } catch (Throwable ignored) { }
            }
        } catch (Throwable ignored) { }
        if (!ok) {
            try {
                Class<?> sm = Class.forName("android.os.ServiceManager");
                IBinder binder = (IBinder) sm.getMethod("getService", String.class).invoke(null, "audio");
                if (binder != null) {
                    Class<?> stubClass = Class.forName("android.media.IAudioService$Stub");
                    Object service = stubClass.getMethod("asInterface", IBinder.class).invoke(null, binder);
                    String caller = Process.myUid() == 0 ? "android" : "com.android.shell";
                    if (service != null) {
                        for (java.lang.reflect.Method method : allMethods(service.getClass())) {
                            if (!"setWiredDeviceConnectionState".equals(method.getName())) continue;
                            method.setAccessible(true);
                            Class<?>[] pts = method.getParameterTypes();
                            if (pts.length >= 2 && "android.media.AudioDeviceAttributes".equals(pts[0].getName()) && pts[1] == int.class) {
                                Object attrs = createWiredDeviceAttributes(pts[0], ROLE_INPUT, android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET, safeAddr);
                                Object[] args = new Object[pts.length];
                                args[0] = attrs;
                                args[1] = state;
                                boolean matched = true;
                                for (int i = 2; i < pts.length; i++) {
                                    if (pts[i] == String.class) args[i] = caller;
                                    else if (pts[i] == boolean.class) args[i] = Boolean.TRUE;
                                    else if (pts[i] == int.class) args[i] = 0;
                                    else { matched = false; break; }
                                }
                                if (matched) {
                                    method.invoke(service, args);
                                    ok = true;
                                    break;
                                }
                            }
                        }
                    }
                }
            } catch (Throwable ignored) { }
        }
        return ok;
    }

    /**
     * Calls AudioSystem.setDeviceConnectionState across Android 10-16 (SDK 29-36):
     * dynamically matches any AudioDeviceAttributes overload AND legacy int overloads.
     */
    private static void invokeAudioSystemDeviceState(int deviceInfoType, int audioSystemDevice, String address, int state) throws Exception {
        Class<?> audioSystem = Class.forName("android.media.AudioSystem");
        String safeAddr = address == null ? "" : address;
        for (java.lang.reflect.Method m : allMethods(audioSystem)) {
            if (!"setDeviceConnectionState".equals(m.getName())) continue;
            m.setAccessible(true);
            Class<?>[] pts = m.getParameterTypes();
            if (pts.length >= 2 && "android.media.AudioDeviceAttributes".equals(pts[0].getName()) && pts[1] == int.class) {
                Object attrs = createWiredHeadphoneAttributes(pts[0], deviceInfoType, safeAddr);
                Object[] args = new Object[pts.length];
                args[0] = attrs;
                args[1] = state;
                boolean matched = true;
                for (int i = 2; i < pts.length; i++) {
                    if (pts[i] == int.class) args[i] = 0; // AUDIO_FORMAT_DEFAULT
                    else if (pts[i] == boolean.class) args[i] = Boolean.FALSE;
                    else if (pts[i] == String.class) args[i] = VIRTUAL_HEADPHONE_NAME;
                    else { matched = false; break; }
                }
                if (matched) {
                    Object rc = m.invoke(null, args);
                    if (rc instanceof Number n && n.intValue() != 0) {
                        throw new IOException("AudioSystem.setDeviceConnectionState rc=" + n.intValue());
                    }
                    return;
                }
            }
        }
        try {
            java.lang.reflect.Method m = audioSystem.getDeclaredMethod("setDeviceConnectionState",
                    int.class, int.class, String.class, String.class, int.class);
            m.setAccessible(true);
            Object rc = m.invoke(null, audioSystemDevice, state, safeAddr, VIRTUAL_HEADPHONE_NAME, 0);
            if (rc instanceof Number n && n.intValue() != 0) {
                throw new IOException("AudioSystem.setDeviceConnectionState rc=" + n.intValue());
            }
            return;
        } catch (NoSuchMethodException ignored) { }
        java.lang.reflect.Method m4 = audioSystem.getDeclaredMethod("setDeviceConnectionState",
                int.class, int.class, String.class, String.class);
        m4.setAccessible(true);
        Object rc = m4.invoke(null, audioSystemDevice, state, safeAddr, VIRTUAL_HEADPHONE_NAME);
        if (rc instanceof Number n && n.intValue() != 0) {
            throw new IOException("AudioSystem.setDeviceConnectionState rc=" + n.intValue());
        }
    }

    private static void invokeAudioManagerWiredState(AudioManager audio, int deviceInfoType, int audioSystemDevice, String address, int state) throws Exception {
        String safeAddr = address == null ? "" : address;
        for (java.lang.reflect.Method m : allMethods(audio.getClass())) {
            String name = m.getName();
            if (!"setWiredDeviceConnectionState".equals(name) && !"setDeviceConnectionStateForTest".equals(name)) continue;
            m.setAccessible(true);
            Class<?>[] pts = m.getParameterTypes();
            if (pts.length == 4 && pts[0] == int.class && pts[1] == int.class
                    && pts[2] == String.class && pts[3] == String.class) {
                m.invoke(audio, audioSystemDevice, state, safeAddr, VIRTUAL_HEADPHONE_NAME);
                return;
            }
            if (pts.length >= 2 && "android.media.AudioDeviceAttributes".equals(pts[0].getName()) && pts[1] == int.class) {
                Object attrs = createWiredHeadphoneAttributes(pts[0], deviceInfoType, safeAddr);
                Object[] args = new Object[pts.length];
                args[0] = attrs;
                args[1] = state;
                boolean matched = true;
                for (int i = 2; i < pts.length; i++) {
                    if (pts[i] == String.class) args[i] = VIRTUAL_HEADPHONE_NAME;
                    else if (pts[i] == boolean.class) args[i] = Boolean.TRUE;
                    else if (pts[i] == int.class) args[i] = 0;
                    else { matched = false; break; }
                }
                if (matched) {
                    m.invoke(audio, args);
                    return;
                }
            }
        }
        throw new NoSuchMethodException("AudioManager.setWiredDeviceConnectionState");
    }

    private static boolean isSpeakerOutputActive(AudioManager audio) {
        if (Build.VERSION.SDK_INT >= 31) {
            try {
                android.media.AudioDeviceInfo current = audio.getCommunicationDevice();
                if (current != null) {
                    return current.getType() == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER;
                }
            } catch (Throwable ignored) { }
        }
        return audio.isSpeakerphoneOn();
    }

    private static int audibleCallVolume(AudioManager audio) throws Exception {
        if (!audio.isStreamMute(AudioManager.STREAM_VOICE_CALL))
            return audio.getStreamVolume(AudioManager.STREAM_VOICE_CALL);
        // The zero reported while muted is not the stored audible volume index.
        return ((Number) AudioManager.class.getMethod("getLastAudibleStreamVolume", int.class)
                .invoke(audio, AudioManager.STREAM_VOICE_CALL)).intValue();
    }

    private String audioSnapshot() throws Exception {
        boolean pcmRunning;
        synchronized (lock) {
            verifyIdentity();
            pcmRunning = bridgeProcess != null && bridgeProcess.isAlive();
        }
        // Read-only OEM queries must not monopolize the lock needed to restore local audio.
        AudioManager audio = shellAudioManager();
        return audioOperations.run(() -> "muted="
                + (audio.isStreamMute(AudioManager.STREAM_VOICE_CALL)
                    || (callOutputPolicyMute != null && callOutputPolicyMute.applied())
                    || virtualHeadphoneActive)
                + " volume=" + (outputMute != null && outputMute.usesMinimumVolume()
                    ? audibleCallVolume(audio) : audio.getStreamVolume(AudioManager.STREAM_VOICE_CALL))
                + " mode=" + audio.getMode() + " speaker=" + isSpeakerOutputActive(audio)
                + " mic_muted=" + audio.isMicrophoneMute()
                + " virtual_hp=" + virtualHeadphoneActive
                + " pcm=" + pcmRunning + " output_transport=" + outputStrategy + " output_policy="
                + outputPolicyDiagnostic()
                + " " + pcmEvidence.snapshot());
    }

    private String outputPolicyDiagnostic() {
        LocalOutputMuteController current = outputMute;
        if (current != null)
            return current.policyName() + (current.usesMinimumVolume()
                    ? " minimum_volume=" + current.targetMinimumVolume() : " independent_output_control=false");
        return callOutputPolicyMute != null && callOutputPolicyMute.applied() ? "zero_readback" : "not_applied";
    }

    private AudioManager shellAudioManager() throws Exception {
        AudioManager existing = cachedShellAudioManager;
        if (existing != null) return existing;
        Context context = serviceContext;
        if (context == null) {
            // iTamas can instantiate a UserService without passing a Context.
            Class<?> activityThread = Class.forName("android.app.ActivityThread");
            Object thread = activityThread.getMethod("currentActivityThread").invoke(null);
            if (thread == null) thread = activityThread.getMethod("systemMain").invoke(null);
            context = (Context) activityThread.getMethod("getSystemContext").invoke(thread);
        }
        // Attribute public AudioManager operations to the actual shell UID, not the APK UID.
        Context shell = context.createPackageContext("com.android.shell", 0);
        AudioManager audio = shell.getSystemService(AudioManager.class);
        if (audio == null) throw new IOException("System call audio service not available");
        cachedShellAudioManager = audio;
        return audio;
    }

    private String setMobileData(boolean enabled) throws Exception {
        verifyIdentity();
        boolean applied = false;
        Exception firstFailure = null;
        try {
            int dataSub = android.telephony.SubscriptionManager.getDefaultDataSubscriptionId();
            android.telephony.TelephonyManager tm = android.telephony.SubscriptionManager.isValidSubscriptionId(dataSub)
                    ? shellTelephony(dataSub)
                    : shellContext().getSystemService(android.telephony.TelephonyManager.class);
            if (tm != null) {
                if (Build.VERSION.SDK_INT >= 31) {
                    tm.setDataEnabledForReason(android.telephony.TelephonyManager.DATA_ENABLED_REASON_USER, enabled);
                } else {
                    tm.getClass().getMethod("setDataEnabled", boolean.class).invoke(tm, enabled);
                }
                applied = true;
            }
        } catch (Exception error) {
            firstFailure = error;
        }
        try {
            runCommand(new String[]{"svc", "data", enabled ? "enable" : "disable"}, 3_500L);
            applied = true;
        } catch (Exception error) {
            if (firstFailure == null) firstFailure = error;
            if (!applied) {
                try {
                    runCommand(new String[]{"cmd", "phone", "data", enabled ? "enable" : "disable"}, 3_500L);
                    applied = true;
                } catch (Exception ignored) { }
            }
        }
        try {
            runCommand(new String[]{"settings", "put", "global", "mobile_data", enabled ? "1" : "0"}, 2_000L);
            int dataSub = android.telephony.SubscriptionManager.getDefaultDataSubscriptionId();
            if (android.telephony.SubscriptionManager.isValidSubscriptionId(dataSub)) {
                runCommand(new String[]{"settings", "put", "global", "mobile_data" + dataSub, enabled ? "1" : "0"}, 2_000L);
            }
        } catch (Exception ignored) { }
        if (!applied) {
            throw firstFailure != null ? firstFailure : new IOException("Android mobile data command failed");
        }
        return "ok";
    }

    private String setAirplaneMode(boolean enabled) throws Exception {
        verifyIdentity();
        // Record whether Wi-Fi and Bluetooth were ON before enabling Airplane Mode so OEM ROMs
        // never drop our Bluetooth (VoBLE) or Wi-Fi (Remote Server) bridge.
        boolean wifiWasOn = false;
        boolean btWasOn = false;
        if (enabled) {
            try { wifiWasOn = "1".equals(runCommand(new String[]{"settings", "get", "global", "wifi_on"}, 1_500L).trim()); }
            catch (Exception ignored) { }
            try { btWasOn = "1".equals(runCommand(new String[]{"settings", "get", "global", "bluetooth_on"}, 1_500L).trim()); }
            catch (Exception ignored) { }
        }
        // Exclude BOTH Wi-Fi and Bluetooth from airplane_mode_radios so neither VoBLE nor Remote Server disconnects.
        try { runCommand(new String[]{"settings", "put", "global", "airplane_mode_radios", "cell,nfc,wimax"}, 2_000L); }
        catch (Exception ignored) { }
        try { runCommand(new String[]{"settings", "put", "global", "airplane_mode_toggleable_radios", "bluetooth,wifi,nfc"}, 2_000L); }
        catch (Exception ignored) { }
        String expected = enabled ? "1" : "0";
        Exception cmdError = null;
        try {
            runCommand(new String[]{"cmd", "connectivity", "airplane-mode", enabled ? "enable" : "disable"}, 4_500L);
        } catch (Exception error) {
            cmdError = error;
        }
        String actual = "";
        try { actual = runCommand(new String[]{"settings", "get", "global", "airplane_mode_on"}, 2_000L).trim(); }
        catch (Exception ignored) { }
        if (!expected.equals(actual)) {
            try {
                runCommand(new String[]{"settings", "put", "global", "airplane_mode_on", expected}, 2_000L);
                runCommand(new String[]{"am", "broadcast", "-a", "android.intent.action.AIRPLANE_MODE",
                        "--ez", "state", enabled ? "true" : "false"}, 2_500L);
                actual = runCommand(new String[]{"settings", "get", "global", "airplane_mode_on"}, 2_000L).trim();
            } catch (Exception fallbackErr) {
                if (cmdError == null) cmdError = fallbackErr;
            }
        }
        if (!expected.equals(actual)) {
            throw new IOException("Android did not apply airplane mode"
                    + (cmdError == null ? "" : " (" + rootCauseSummary(cmdError) + ")"), cmdError);
        }
        // Best-effort guard: if an OEM ROM ignored airplane_mode_radios and turned Wi-Fi or Bluetooth off, restore them immediately.
        if (enabled) {
            if (wifiWasOn) {
                try {
                    if (!"1".equals(runCommand(new String[]{"settings", "get", "global", "wifi_on"}, 1_500L).trim())) {
                        runCommand(new String[]{"svc", "wifi", "enable"}, 2_500L);
                    }
                } catch (Exception ignored) {
                    try { runCommand(new String[]{"cmd", "wifi", "set-wifi-enabled", "enabled"}, 2_500L); } catch (Exception ignored2) { }
                }
            }
            if (btWasOn) {
                try {
                    if (!"1".equals(runCommand(new String[]{"settings", "get", "global", "bluetooth_on"}, 1_500L).trim())) {
                        runCommand(new String[]{"svc", "bluetooth", "enable"}, 2_500L);
                    }
                } catch (Exception ignored) {
                    try { runCommand(new String[]{"cmd", "bluetooth_manager", "enable"}, 2_500L); } catch (Exception ignored2) { }
                }
            }
        }
        return "ok";
    }

    private static long remainingMs(long deadlineElapsed) {
        return Math.max(0L, deadlineElapsed - android.os.SystemClock.elapsedRealtime());
    }

    private String setHotspot(boolean enabled) throws Exception {
        verifyIdentity();
        networkDiagnostic("hotspot", "begin", null);
        long deadline = android.os.SystemClock.elapsedRealtime() + (enabled ? 17_000L : 10_000L);
        if (waitForHotspotUntil(enabled, deadline, 0L)) return hotspotPayload(enabled);

        StringBuilder trace = new StringBuilder();
        Exception firstFailure = null;

        // 1. Primary path: TetheringManager with shell ContextWrapper.
        if (remainingMs(deadline) > 1_500L) {
            try {
                invokeTetheringManager(enabled, false, Math.min(4_500L, remainingMs(deadline)));
                if (waitForHotspotUntil(enabled, deadline, enabled ? 2_500L : 1_800L)) return hotspotPayload(enabled);
                trace.append("tm0=unconfirmed;");
            } catch (Exception failure) {
                if (firstFailure == null) firstFailure = failure;
                trace.append("tm0=").append(rootCauseSummary(failure)).append(';');
                networkDiagnostic("hotspot", "tethering_manager_failed", failure);
                if (enabled && remainingMs(deadline) > 2_500L) {
                    try {
                        invokeTetheringManager(true, true, Math.min(4_000L, remainingMs(deadline)));
                        if (waitForHotspotUntil(true, deadline, 2_000L)) return hotspotPayload(true);
                        trace.append("tm1=unconfirmed;");
                    } catch (Exception exemptFailure) {
                        trace.append("tm1=").append(rootCauseSummary(exemptFailure)).append(';');
                        networkDiagnostic("hotspot", "tethering_exempt_failed", exemptFailure);
                    }
                }
            }
        }

        // 2. Direct ITetheringConnector binder fallback with explicit callerPkg="com.android.shell"
        if (remainingMs(deadline) > 1_500L) {
            try {
                invokeTetheringConnectorDirect(enabled, Math.min(4_000L, remainingMs(deadline)));
                if (waitForHotspotUntil(enabled, deadline, enabled ? 2_000L : 1_500L)) return hotspotPayload(enabled);
                trace.append("itc=unconfirmed;");
            } catch (Exception failure) {
                if (firstFailure == null) firstFailure = failure;
                trace.append("itc=").append(rootCauseSummary(failure)).append(';');
                networkDiagnostic("hotspot", "tethering_connector_failed", failure);
            }
        }

        // 3. WifiManager.startTetheredHotspot (API 30+)
        if (enabled && Build.VERSION.SDK_INT >= 30 && remainingMs(deadline) > 1_800L) {
            try {
                var wifi = shellContext().getSystemService(android.net.wifi.WifiManager.class);
                if (wifi != null) {
                    Object config = wifi.getClass().getMethod("getSoftApConfiguration").invoke(wifi);
                    Object accepted = wifi.getClass().getMethod("startTetheredHotspot",
                            Class.forName("android.net.wifi.SoftApConfiguration")).invoke(wifi, config);
                    if (!Boolean.FALSE.equals(accepted) && waitForHotspotUntil(true, deadline, 2_000L))
                        return hotspotPayload(true);
                }
            } catch (Exception failure) {
                if (firstFailure == null) firstFailure = failure;
                trace.append("wifi=").append(rootCauseSummary(failure)).append(';');
                networkDiagnostic("hotspot", "wifi_manager_failed", failure);
            }
        }

        // 4. Shell cmd fallbacks (connectivity tethering / wifi start-softap)
        for (String variant : new String[]{"tethering", "tether"}) {
            long rem = remainingMs(deadline);
            if (rem < 1_200L) break;
            try {
                runCommand(new String[]{"cmd", "connectivity", variant, enabled ? "start" : "stop"}, Math.min(3_500L, rem));
                if (waitForHotspotUntil(enabled, deadline, 1_500L)) return hotspotPayload(enabled);
            } catch (Exception failure) {
                trace.append(variant).append('=').append(rootCauseSummary(failure)).append(';');
                networkDiagnostic("hotspot", "connectivity_" + variant + "_failed", failure);
            }
        }

        if (enabled) {
            if (remainingMs(deadline) >= 1_500L) {
                String[] creds = readHotspotCredentials();
                String ssid = creds[0].isEmpty() ? "AndroidAP" : creds[0];
                String pass = creds[1];
                String[][] softApCmds = pass.isEmpty()
                        ? new String[][]{
                            {"cmd", "wifi", "start-softap", ssid, "open"},
                            {"cmd", "wifi", "start-softap", ssid, "open", "-b", "2"}
                        }
                        : new String[][]{
                            {"cmd", "wifi", "start-softap", ssid, "wpa2", pass},
                            {"cmd", "wifi", "start-softap", ssid, "wpa2", pass, "-b", "2"}
                        };
                for (String[] cmd : softApCmds) {
                    long rem = remainingMs(deadline);
                    if (rem < 1_200L) break;
                    try {
                        runCommand(cmd, Math.min(3_500L, rem));
                        if (waitForHotspotUntil(true, deadline, 1_500L)) return hotspotPayload(true);
                    } catch (Exception failure) {
                        trace.append("softap=").append(rootCauseSummary(failure)).append(';');
                        networkDiagnostic("hotspot", "cmd_wifi_softap_failed", failure);
                    }
                }
            }
        } else if (remainingMs(deadline) >= 1_000L) {
            try { runCommand(new String[]{"cmd", "wifi", "stop-softap"}, Math.min(3_000L, remainingMs(deadline))); }
            catch (Exception ignored) { }
            if (waitForHotspotUntil(false, deadline, 1_500L)) return hotspotPayload(false);
        }

        throw new IOException("Hotspot failed [" + trace + "]", firstFailure);
    }

    private static String rootCauseSummary(Throwable error) {
        Throwable cur = error;
        while (cur.getCause() != null && cur.getCause() != cur) cur = cur.getCause();
        String msg = cur.getMessage();
        if (msg != null && msg.length() > 90) msg = msg.substring(0, 90);
        return cur.getClass().getSimpleName() + (msg == null || msg.isEmpty() ? "" : ":" + msg);
    }

    private JSONObject readSavedHotspotOverride() {
        try {
            java.io.File file = new java.io.File(SAVED_HOTSPOT_CFG_PATH);
            if (file.isFile() && file.canRead() && file.length() > 2 && file.length() < 4096) {
                String raw = new String(java.nio.file.Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8);
                JSONObject obj = new JSONObject(raw);
                if (!obj.optString("ssid", "").trim().isEmpty()) return obj;
            }
        } catch (Exception ignored) { }
        return null;
    }

    private void writeSavedHotspotOverride(String ssid, String password, int band) {
        try {
            JSONObject obj = new JSONObject()
                    .put("ssid", ssid)
                    .put("password", password)
                    .put("band", band == 2 ? 2 : 1);
            java.nio.file.Files.write(
                    java.nio.file.Paths.get(SAVED_HOTSPOT_CFG_PATH),
                    obj.toString().getBytes(StandardCharsets.UTF_8));
        } catch (Exception ignored) { }
    }

    private String getHotspotConfig() throws Exception {
        verifyIdentity();
        JSONObject saved = readSavedHotspotOverride();
        if (saved != null) {
            return new JSONObject()
                    .put("ssid", saved.optString("ssid", ""))
                    .put("password", saved.optString("password", ""))
                    .put("band", saved.optInt("band", 1))
                    .toString();
        }
        String[] creds = readHotspotCredentials();
        int band = 1;
        try {
            android.net.wifi.WifiManager wifi = shellContext().getSystemService(android.net.wifi.WifiManager.class);
            if (wifi != null && Build.VERSION.SDK_INT >= 30) {
                Object config = wifi.getClass().getMethod("getSoftApConfiguration").invoke(wifi);
                if (config != null) {
                    Object rawBand = config.getClass().getMethod("getBand").invoke(config);
                    if (rawBand instanceof Integer b) band = b;
                }
            }
        } catch (Exception ignored) { }
        return new JSONObject()
                .put("ssid", creds[0])
                .put("password", creds[1])
                .put("band", band)
                .toString();
    }

    private String setHotspotConfig(String json) throws Exception {
        verifyIdentity();
        if (Build.VERSION.SDK_INT < 30) throw new IOException("Requires Android 11 or newer");
        JSONObject req = new JSONObject(json);
        String ssid = req.optString("ssid", "").trim();
        String password = req.optString("password", "");
        int band = req.optInt("band", 1) == 2 ? 2 : 1;
        if (ssid.isEmpty()) throw new IllegalArgumentException("Hotspot name cannot be empty");
        if (!password.isEmpty() && password.length() < 8)
            throw new IllegalArgumentException("Hotspot password must be at least 8 characters");

        android.net.wifi.WifiManager wifi = shellContext().getSystemService(android.net.wifi.WifiManager.class);
        Class<?> softApClass = Class.forName("android.net.wifi.SoftApConfiguration");
        Class<?> builderClass = Class.forName("android.net.wifi.SoftApConfiguration$Builder");
        Object existing = null;
        if (wifi != null) {
            try { existing = wifi.getClass().getMethod("getSoftApConfiguration").invoke(wifi); } catch (Exception ignored) { }
        }
        Object builder = existing != null
                ? builderClass.getConstructor(softApClass).newInstance(existing)
                : builderClass.getConstructor().newInstance();
        builderClass.getMethod("setSsid", String.class).invoke(builder, ssid);
        if (password.isEmpty()) {
            builderClass.getMethod("setPassphrase", String.class, int.class).invoke(builder, null, 0);
        } else {
            builderClass.getMethod("setPassphrase", String.class, int.class).invoke(builder, password, 1);
        }
        try {
            builderClass.getMethod("setBand", int.class).invoke(builder, band);
        } catch (Exception ignored) { }
        Object updated = builderClass.getMethod("build").invoke(builder);

        boolean appliedOk = false;
        if (wifi != null) {
            try {
                Object applied = wifi.getClass().getMethod("setSoftApConfiguration", softApClass).invoke(wifi, updated);
                appliedOk = !Boolean.FALSE.equals(applied);
            } catch (Exception ignored) { }
        }
        if (!appliedOk) {
            try {
                Class<?> sm = Class.forName("android.os.ServiceManager");
                Object binder = sm.getMethod("getService", String.class).invoke(null, "wifi");
                if (binder != null) {
                    Class<?> stub = Class.forName("android.net.wifi.IWifiManager$Stub");
                    Object iwifi = stub.getMethod("asInterface", android.os.IBinder.class).invoke(null, binder);
                    for (java.lang.reflect.Method m : iwifi.getClass().getMethods()) {
                        if (!"setSoftApConfiguration".equals(m.getName())) continue;
                        Class<?>[] pts = m.getParameterTypes();
                        if (pts.length == 2 && pts[0].isAssignableFrom(softApClass) && pts[1] == String.class) {
                            Object r = m.invoke(iwifi, updated, "com.android.shell");
                            if (!Boolean.FALSE.equals(r)) { appliedOk = true; break; }
                        }
                    }
                }
            } catch (Exception ignored) { }
        }

        boolean wasOn = false;
        try { wasOn = "true".equals(hotspotStatus()); } catch (Exception ignored) { }

        writeSavedHotspotOverride(ssid, password, band);

        if (!appliedOk) {
            if (wasOn) {
                try { invokeTetheringManager(false, true, 2_500L); } catch (Exception ignored) { }
                try { runCommand(new String[]{"cmd", "wifi", "stop-softap"}, 3_000L); } catch (Exception ignored) { }
                try { Thread.sleep(450L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
            }
            java.util.List<String[]> candidates = new java.util.ArrayList<>();
            if (password.isEmpty()) {
                candidates.add(new String[]{"cmd", "wifi", "start-softap", ssid, "open", "-b", band == 2 ? "5" : "2"});
                candidates.add(new String[]{"cmd", "wifi", "start-softap", ssid, "open", "-b", band == 2 ? "5g" : "2g"});
                candidates.add(new String[]{"cmd", "wifi", "start-softap", ssid, "open"});
            } else {
                candidates.add(new String[]{"cmd", "wifi", "start-softap", ssid, "wpa2", password, "-b", band == 2 ? "5" : "2"});
                candidates.add(new String[]{"cmd", "wifi", "start-softap", ssid, "wpa2", password, "-b", band == 2 ? "5g" : "2g"});
                candidates.add(new String[]{"cmd", "wifi", "start-softap", ssid, "wpa2", password});
                candidates.add(new String[]{"cmd", "wifi", "start-softap", ssid, "wpa3_transition", password});
            }
            for (String[] cmd : candidates) {
                try {
                    String out = runCommand(cmd, 5_000L);
                    String low = out == null ? "" : out.toLowerCase(java.util.Locale.ROOT);
                    if (!low.contains("error") && !low.contains("invalid") && !low.contains("usage") && !low.contains("unknown")) {
                        appliedOk = true;
                        break;
                    }
                } catch (Exception ignored) { }
            }
            if (appliedOk && !wasOn) {
                try { Thread.sleep(450L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
                try { runCommand(new String[]{"cmd", "wifi", "stop-softap"}, 3_000L); } catch (Exception ignored) { }
            }
            if (!appliedOk && wasOn) {
                try { setHotspot(true); } catch (Exception ignored) { }
            }
        } else if (wasOn) {
            try {
                invokeTetheringManager(false, true, 2_500L);
                Thread.sleep(400L);
                setHotspot(true);
            } catch (Exception ignored) { }
        }

        return new JSONObject()
                .put("ssid", ssid)
                .put("password", password)
                .put("band", band)
                .put("applied_live", appliedOk)
                .toString();
    }

    private String hotspotPayload(boolean enabled) throws Exception {
        String[] creds = enabled ? readHotspotCredentials() : new String[]{"", ""};
        return new JSONObject()
                .put("enabled", enabled)
                .put("ssid", creds[0])
                .put("password", creds[1])
                .toString();
    }

    private String[] readHotspotCredentials() {
        JSONObject saved = readSavedHotspotOverride();
        if (saved != null) {
            String s = saved.optString("ssid", "").trim();
            if (!s.isEmpty()) return new String[]{s, saved.optString("password", "")};
        }
        try {
            android.net.wifi.WifiManager wifi = shellContext().getSystemService(android.net.wifi.WifiManager.class);
            if (wifi != null && Build.VERSION.SDK_INT >= 30) {
                Object config = wifi.getClass().getMethod("getSoftApConfiguration").invoke(wifi);
                if (config != null) {
                    Object rawSsid = config.getClass().getMethod("getSsid").invoke(config);
                    Object rawPass = config.getClass().getMethod("getPassphrase").invoke(config);
                    String ssid = rawSsid == null ? "" : rawSsid.toString();
                    String pass = rawPass == null ? "" : rawPass.toString();
                    if (!ssid.isEmpty()) return new String[]{ssid, pass};
                }
            }
        } catch (Exception ignored) { }
        try {
            String xml = runCommand(new String[]{"sh", "-c",
                    "for f in /data/misc/apexdata/com.android.wifi/WifiConfigStoreSoftAp.xml /data/misc/wifi/WifiConfigStoreSoftAp.xml; do [ -r \"$f\" ] && cat \"$f\" && break; done"});
            if (!xml.isEmpty()) {
                var ssidMatch = java.util.regex.Pattern.compile("<string name=\"SSID\">(.*?)</string>").matcher(xml);
                var passMatch = java.util.regex.Pattern.compile("<string name=\"Passphrase\">(.*?)</string>").matcher(xml);
                String ssid = ssidMatch.find() ? ssidMatch.group(1) : "";
                String pass = passMatch.find() ? passMatch.group(1) : "";
                if (!ssid.isEmpty()) return new String[]{ssid, pass};
            }
        } catch (Exception ignored) { }
        return new String[]{"", ""};
    }

    private boolean waitForHotspotUntil(boolean enabled, long overallDeadline, long maxStepWaitMs) throws Exception {
        String expected = Boolean.toString(enabled);
        if (hotspotStatus().equals(expected)) {
            networkDiagnostic("hotspot", "verified", null);
            return true;
        }
        long stepEnd = Math.min(overallDeadline, android.os.SystemClock.elapsedRealtime() + maxStepWaitMs);
        while (android.os.SystemClock.elapsedRealtime() < stepEnd) {
            Thread.sleep(Math.min(250L, Math.max(50L, stepEnd - android.os.SystemClock.elapsedRealtime())));
            if (hotspotStatus().equals(expected)) {
                networkDiagnostic("hotspot", "verified", null);
                return true;
            }
        }
        return hotspotStatus().equals(expected);
    }

    /** Exact match to SimBridge/CellularGateway HotspotTool: always construct TetheringManager
     * with our shell-attributed ContextWrapper and ServiceManager.getService("tethering") so
     * TetheringManager passes "com.android.shell" (matching uid=2000) to the tethering service. */
    private Object createShellTetheringManager(Context context) throws Exception {
        Class<?> managerClass = Class.forName("android.net.TetheringManager");
        try {
            Class<?> sm = Class.forName("android.os.ServiceManager");
            Object binder = sm.getMethod("getService", String.class).invoke(null, "tethering");
            if (binder != null) {
                var ctor = managerClass.getDeclaredConstructor(Context.class, java.util.function.Supplier.class);
                ctor.setAccessible(true);
                return ctor.newInstance(context, (java.util.function.Supplier<Object>) () -> binder);
            }
        } catch (Exception ignored) { }
        Object fallback = context.getSystemService("tethering");
        if (fallback == null) throw new IOException("Android tethering service unavailable");
        return fallback;
    }

    private void invokeTetheringManager(boolean enabled, boolean exemptFromEntitlement, long timeoutMs) throws Exception {
        if (Build.VERSION.SDK_INT < 30) throw new IOException("Android tethering control requires Android 11 or newer");
        Context context = shellContext();
        Object tethering = createShellTetheringManager(context);
        Class<?> managerClass = Class.forName("android.net.TetheringManager");
        if (!enabled) {
            try {
                managerClass.getMethod("stopTethering", int.class).invoke(tethering, 0);
                return;
            } catch (NoSuchMethodException ignored) { }
            throw new IOException("Android tethering service cannot stop Wi-Fi hotspot");
        }

        Class<?> requestClass = Class.forName("android.net.TetheringManager$TetheringRequest");
        Class<?> builderClass = Class.forName("android.net.TetheringManager$TetheringRequest$Builder");
        Object builder = builderClass.getConstructor(int.class).newInstance(0);
        // Match HotspotTool: only set exempt & entitlement UI flags on the retry attempt;
        // on Android 12+ calling setShouldShowEntitlementUi(false) on the first try can be rejected for uid=2000.
        if (exemptFromEntitlement) {
            try {
                builderClass.getMethod("setExemptFromEntitlementCheck", boolean.class).invoke(builder, true);
            } catch (NoSuchMethodException ignored) { }
            try {
                builderClass.getMethod("setShouldShowEntitlementUi", boolean.class).invoke(builder, false);
            } catch (NoSuchMethodException ignored) { }
        }
        Object request = builderClass.getMethod("build").invoke(builder);
        Class<?> callbackClass = Class.forName("android.net.TetheringManager$StartTetheringCallback");
        CountDownLatch completed = new CountDownLatch(1);
        AtomicBoolean started = new AtomicBoolean(false);
        AtomicInteger failure = new AtomicInteger(-1);
        Object callback = java.lang.reflect.Proxy.newProxyInstance(callbackClass.getClassLoader(),
                new Class<?>[]{callbackClass}, (proxy, method, args) -> {
                    if ("onTetheringStarted".equals(method.getName())) {
                        started.set(true);
                        completed.countDown();
                    } else if ("onTetheringFailed".equals(method.getName())) {
                        if (args != null && args.length > 0 && args[0] instanceof Integer code) failure.set(code);
                        completed.countDown();
                    }
                    return null;
                });
        managerClass.getMethod("startTethering", requestClass, java.util.concurrent.Executor.class,
                callbackClass).invoke(tethering, request, (java.util.concurrent.Executor) Runnable::run, callback);
        long deadline = System.currentTimeMillis() + Math.max(1_000L, timeoutMs);
        while (System.currentTimeMillis() < deadline) {
            if (completed.await(250, TimeUnit.MILLISECONDS)) break;
            if ("true".equals(hotspotStatus())) {
                started.set(true);
                break;
            }
        }
        if (!started.get()) {
            if ("true".equals(hotspotStatus())) return;
            if (completed.getCount() > 0) throw new IOException("Android hotspot start timed out");
            throw new IOException("hotspot_start_failed(" + failure.get() + ")");
        }
    }

    /** Direct ITetheringConnector AIDL call with explicit callerPkg="com.android.shell". */
    private void invokeTetheringConnectorDirect(boolean enabled, long timeoutMs) throws Exception {
        Class<?> sm = Class.forName("android.os.ServiceManager");
        IBinder binder = (IBinder) sm.getMethod("getService", String.class).invoke(null, "tethering");
        if (binder == null) throw new IOException("no_tethering_binder");
        Class<?> stubClass = Class.forName("android.net.ITetheringConnector$Stub");
        Object connector = stubClass.getMethod("asInterface", IBinder.class).invoke(null, binder);
        Class<?> listenerStub = Class.forName("android.net.IIntResultListener$Stub");
        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicInteger resultCode = new AtomicInteger(-1);
        // Build a minimal IIntResultListener via Binder transaction override
        IBinder listenerBinder = new Binder() {
            @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
                if (code == IBinder.FIRST_CALL_TRANSACTION) {
                    data.enforceInterface("android.net.IIntResultListener");
                    resultCode.set(data.readInt());
                    latch.countDown();
                    return true;
                }
                return super.onTransact(code, data, reply, flags);
            }
        };
        Object listener = listenerStub.getMethod("asInterface", IBinder.class).invoke(null, listenerBinder);
        String callerPkg = Process.myUid() == 0 ? "android" : "com.android.shell";
        if (!enabled) {
            for (var m : connector.getClass().getMethods()) {
                if ("stopTethering".equals(m.getName())) {
                    Class<?>[] pts = m.getParameterTypes();
                    if (pts.length == 4) {
                        m.invoke(connector, 0, callerPkg, null, listener);
                    } else if (pts.length == 3) {
                        m.invoke(connector, 0, callerPkg, listener);
                    } else continue;
                    latch.await(Math.max(1_000L, timeoutMs), TimeUnit.MILLISECONDS);
                    return;
                }
            }
            throw new IOException("stopTethering_method_not_found");
        }
        Class<?> builderClass = Class.forName("android.net.TetheringManager$TetheringRequest$Builder");
        Object builder = builderClass.getConstructor(int.class).newInstance(0);
        Object request = builderClass.getMethod("build").invoke(builder);
        Object parcel = request.getClass().getMethod("getParcel").invoke(request);
        for (var m : connector.getClass().getMethods()) {
            if ("startTethering".equals(m.getName())) {
                Class<?>[] pts = m.getParameterTypes();
                if (pts.length == 4) {
                    m.invoke(connector, parcel, callerPkg, null, listener);
                } else if (pts.length == 3) {
                    m.invoke(connector, parcel, callerPkg, listener);
                } else continue;
                if (!latch.await(Math.max(1_000L, timeoutMs), TimeUnit.MILLISECONDS) && !"true".equals(hotspotStatus())) {
                    throw new IOException("itc_timeout");
                }
                if (resultCode.get() > 0 && !"true".equals(hotspotStatus())) {
                    throw new IOException("itc_code_" + resultCode.get());
                }
                return;
            }
        }
        throw new IOException("startTethering_method_not_found");
    }

    private volatile Context cachedShellContext;

    private Context shellContext() throws Exception {
        Context existing = cachedShellContext;
        if (existing != null) return existing;
        Context base = serviceContext;
        try {
            Class<?> activityThread = Class.forName("android.app.ActivityThread");
            Object thread = activityThread.getMethod("currentActivityThread").invoke(null);
            if (thread == null) thread = activityThread.getMethod("systemMain").invoke(null);
            Context sys = (Context) activityThread.getMethod("getSystemContext").invoke(thread);
            if (sys != null) base = sys;
        } catch (Exception ignored) { }
        if (base == null) throw new IOException("Android system context unavailable");
        final String shellPkg = Process.myUid() == 0 ? "android" : "com.android.shell";
        Context pkgCtx;
        try {
            pkgCtx = base.createPackageContext(shellPkg, 0);
        } catch (Exception ignored) {
            pkgCtx = base;
        }
        Context wrapped = new android.content.ContextWrapper(pkgCtx) {
            @Override public Context getApplicationContext() { return this; }
            @Override public String getPackageName() { return shellPkg; }
            @Override public String getOpPackageName() { return shellPkg; }
            @Override public android.content.AttributionSource getAttributionSource() {
                if (Build.VERSION.SDK_INT >= 31) {
                    return new android.content.AttributionSource.Builder(Process.myUid())
                            .setPackageName(shellPkg)
                            .build();
                }
                return super.getAttributionSource();
            }
        };
        cachedShellContext = wrapped;
        return wrapped;
    }

    private String setWifiEnabled(boolean enabled) throws Exception {
        verifyIdentity();
        try {
            runCommand(new String[]{"cmd", "wifi", "set-wifi-enabled", enabled ? "enabled" : "disabled"}, 5_000L);
            return "ok";
        } catch (Exception cmdErr) {
            try {
                android.net.wifi.WifiManager wifi = shellContext().getSystemService(android.net.wifi.WifiManager.class);
                if (wifi != null) {
                    @SuppressWarnings("deprecation")
                    boolean ok = wifi.setWifiEnabled(enabled);
                    if (ok) return "ok";
                }
            } catch (Exception ignored) { }
            throw cmdErr;
        }
    }

    private String wifiStatus() throws Exception {
        verifyIdentity();
        try {
            String out = runCommand(new String[]{"cmd", "wifi", "status"}, 3_500L);
            if (out != null) {
                String low = out.toLowerCase(java.util.Locale.ROOT);
                if (low.contains("wifi is enabled")) return "true";
                if (low.contains("wifi is disabled")) return "false";
            }
        } catch (Exception ignored) { }
        try {
            android.net.wifi.WifiManager wifi = shellContext().getSystemService(android.net.wifi.WifiManager.class);
            if (wifi != null) return Boolean.toString(wifi.isWifiEnabled());
        } catch (Exception ignored) { }
        return "false";
    }

    private String wifiScanAndList() throws Exception {
        verifyIdentity();
        boolean enabled = "true".equals(wifiStatus());
        String connectedSsid = "";
        try {
            String st = runCommand(new String[]{"cmd", "wifi", "status"}, 3_500L);
            if (st != null) {
                var m = java.util.regex.Pattern.compile("SSID:\\s*\"?([^\",\\r\\n]+)\"?").matcher(st);
                if (m.find()) {
                    String candidate = m.group(1).trim();
                    if (!"<unknown ssid>".equalsIgnoreCase(candidate) && !"none".equalsIgnoreCase(candidate)) {
                        connectedSsid = candidate;
                    }
                }
            }
        } catch (Exception ignored) { }

        java.util.Map<String, Integer> savedMap = new java.util.LinkedHashMap<>();
        try {
            String savedOut = runCommand(new String[]{"cmd", "wifi", "list-networks"}, 4_000L);
            if (savedOut != null) {
                for (String line : savedOut.split("\\r?\\n")) {
                    String trimmed = line.trim();
                    if (trimmed.isEmpty() || trimmed.toLowerCase(java.util.Locale.ROOT).startsWith("network id")) continue;
                    var lm = java.util.regex.Pattern.compile("^(\\d+)\\s+(.+?)\\s+(?:wpa\\S*|open|owe|sae|eap|wep|none|psk).*$",
                            java.util.regex.Pattern.CASE_INSENSITIVE).matcher(trimmed);
                    if (lm.find()) {
                        int nid = Integer.parseInt(lm.group(1));
                        String s = lm.group(2).trim();
                        if (s.startsWith("\"") && s.endsWith("\"") && s.length() >= 2) s = s.substring(1, s.length() - 1);
                        if (!s.isEmpty()) savedMap.put(s, nid);
                    } else {
                        String[] parts = trimmed.split("\\s+");
                        if (parts.length >= 2 && parts[0].matches("\\d+")) {
                            int nid = Integer.parseInt(parts[0]);
                            String s = parts[1].replace("\"", "").trim();
                            if (!s.isEmpty()) savedMap.put(s, nid);
                        }
                    }
                }
            }
        } catch (Exception ignored) { }

        java.util.Map<String, JSONObject> bySsid = new java.util.LinkedHashMap<>();
        if (enabled) {
            try { runCommand(new String[]{"cmd", "wifi", "start-scan"}, 3_000L); } catch (Exception ignored) { }
            try { Thread.sleep(850L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
            try {
                String scanOut = runCommand(new String[]{"cmd", "wifi", "list-scan-results"}, 5_000L);
                if (scanOut != null) {
                    var rowPattern = java.util.regex.Pattern.compile(
                            "^([0-9a-fA-F:]{17})\\s+(\\d+)\\s+(-?\\d+)\\s+\\S+\\s+(.*?)\\s*(\\[.*\\])\\s*$");
                    for (String line : scanOut.split("\\r?\\n")) {
                        String trimmed = line.trim();
                        if (trimmed.isEmpty() || trimmed.startsWith("BSSID")) continue;
                        var m = rowPattern.matcher(trimmed);
                        if (!m.find()) continue;
                        int rssi = -80;
                        try { rssi = Integer.parseInt(m.group(3)); } catch (Exception ignored) { }
                        String ssid = m.group(4).trim();
                        if (ssid.startsWith("\"") && ssid.endsWith("\"") && ssid.length() >= 2) {
                            ssid = ssid.substring(1, ssid.length() - 1).trim();
                        }
                        String flags = m.group(5) == null ? "" : m.group(5).toUpperCase(java.util.Locale.ROOT);
                        if (ssid.isEmpty() || "<unknown ssid>".equalsIgnoreCase(ssid)) continue;
                        boolean secured = flags.contains("WPA") || flags.contains("WEP") || flags.contains("SAE") || flags.contains("EAP") || flags.contains("PSK");
                        String security;
                        if (!secured) {
                            security = "open";
                        } else if (flags.contains("WPA2") || flags.contains("WPA-") || flags.contains("PSK")) {
                            security = "wpa2";
                        } else if (flags.contains("SAE") || flags.contains("WPA3")) {
                            security = "wpa3";
                        } else {
                            security = "wpa2";
                        }
                        int level = rssi >= -55 ? 4 : (rssi >= -67 ? 3 : (rssi >= -78 ? 2 : 1));
                        JSONObject prev = bySsid.get(ssid);
                        if (prev != null && prev.optInt("rssi", -120) >= rssi) continue;
                        Integer savedId = savedMap.get(ssid);
                        bySsid.put(ssid, new JSONObject()
                                .put("ssid", ssid)
                                .put("rssi", rssi)
                                .put("level", level)
                                .put("secured", secured)
                                .put("security", security)
                                .put("connected", ssid.equals(connectedSsid))
                                .put("saved", savedId != null)
                                .put("network_id", savedId == null ? -1 : savedId));
                    }
                }
            } catch (Exception ignored) { }
        }

        if (!connectedSsid.isEmpty() && !bySsid.containsKey(connectedSsid)) {
            Integer savedId = savedMap.get(connectedSsid);
            bySsid.put(connectedSsid, new JSONObject()
                    .put("ssid", connectedSsid).put("rssi", -50).put("level", 4)
                    .put("secured", true).put("security", "wpa2")
                    .put("connected", true).put("saved", savedId != null)
                    .put("network_id", savedId == null ? -1 : savedId));
        }

        java.util.List<JSONObject> list = new java.util.ArrayList<>(bySsid.values());
        list.sort((a, b) -> {
            boolean ca = a.optBoolean("connected", false), cb = b.optBoolean("connected", false);
            if (ca != cb) return ca ? -1 : 1;
            boolean sa = a.optBoolean("saved", false), sb = b.optBoolean("saved", false);
            if (sa != sb) return sa ? -1 : 1;
            return Integer.compare(b.optInt("rssi", -120), a.optInt("rssi", -120));
        });
        JSONArray arr = new JSONArray();
        for (int i = 0; i < Math.min(25, list.size()); i++) arr.put(list.get(i));
        return new JSONObject()
                .put("enabled", enabled)
                .put("connected_ssid", connectedSsid)
                .put("networks", arr)
                .toString();
    }

    private JSONObject readSavedWifiCreds() {
        try {
            java.io.File file = new java.io.File(SAVED_WIFI_CREDS_PATH);
            if (file.isFile() && file.canRead() && file.length() > 1 && file.length() < 32_768) {
                return new JSONObject(new String(java.nio.file.Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8));
            }
        } catch (Exception ignored) { }
        return new JSONObject();
    }

    private void saveWifiCred(String ssid, String password, String security) {
        if (ssid == null || ssid.isEmpty() || password == null || password.isEmpty()) return;
        try {
            JSONObject all = readSavedWifiCreds();
            all.put(ssid, new JSONObject().put("password", password).put("security", security));
            java.nio.file.Files.write(
                    java.nio.file.Paths.get(SAVED_WIFI_CREDS_PATH),
                    all.toString().getBytes(StandardCharsets.UTF_8));
        } catch (Exception ignored) { }
    }

    private String wifiConnect(String json) throws Exception {
        verifyIdentity();
        JSONObject req = new JSONObject(json);
        String ssid = req.optString("ssid", "").trim();
        String password = req.optString("password", "");
        String security = req.optString("security", "wpa2").trim().toLowerCase(java.util.Locale.ROOT);
        boolean secured = req.has("secured") ? req.optBoolean("secured", !"open".equals(security)) : !"open".equals(security);
        int networkId = req.optInt("network_id", -1);
        if (ssid.isEmpty()) throw new IllegalArgumentException("Wi-Fi SSID cannot be empty");

        try { runCommand(new String[]{"cmd", "wifi", "set-wifi-enabled", "enabled"}, 4_000L); } catch (Exception ignored) { }

        // If user tapped a saved network without typing a password, check our cached Wi-Fi store first.
        if (password.isEmpty() && secured) {
            JSONObject cached = readSavedWifiCreds().optJSONObject(ssid);
            if (cached != null) {
                String cachedPass = cached.optString("password", "");
                if (!cachedPass.isEmpty()) {
                    password = cachedPass;
                    String cachedSec = cached.optString("security", "");
                    if (!cachedSec.isEmpty()) security = cachedSec;
                }
            }
        }

        boolean issued = false;
        boolean confirmedConnected = false;

        // 1. Saved Android network with no password available: test real ActionListener result!
        if (password.isEmpty() && secured && networkId >= 0) {
            boolean savedConnectAccepted = false;
            try {
                android.net.wifi.WifiManager wifi = shellContext().getSystemService(android.net.wifi.WifiManager.class);
                if (wifi != null) {
                    try {
                        Class<?> listenerCls = Class.forName("android.net.wifi.WifiManager$ActionListener");
                        final CountDownLatch latch = new CountDownLatch(1);
                        final AtomicBoolean okFlag = new AtomicBoolean(false);
                        Object proxy = java.lang.reflect.Proxy.newProxyInstance(
                                listenerCls.getClassLoader(), new Class<?>[]{listenerCls},
                                (p, method, args) -> {
                                    if ("onSuccess".equals(method.getName())) okFlag.set(true);
                                    latch.countDown();
                                    return null;
                                });
                        java.lang.reflect.Method connectM = wifi.getClass().getMethod("connect", int.class, listenerCls);
                        long ident = Binder.clearCallingIdentity();
                        try { connectM.invoke(wifi, networkId, proxy); }
                        finally { Binder.restoreCallingIdentity(ident); }
                        if (latch.await(4, TimeUnit.SECONDS) && okFlag.get()) {
                            savedConnectAccepted = true;
                        }
                    } catch (Throwable ignored) { }
                }
            } catch (Exception ignored) { }

            if (savedConnectAccepted) {
                long checkEnd = android.os.SystemClock.elapsedRealtime() + 5_500L;
                while (android.os.SystemClock.elapsedRealtime() < checkEnd) {
                    if (isWifiAssociatedTo(ssid)) return "connected";
                    try { Thread.sleep(650L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
                }
            }
            // Android shell could not directly trigger the saved profile without credentials:
            // ask iPhone for the password once (which will then be cached & applied via cmd wifi).
            return "need_password";
        }

        // 2. Open network or secured network with password: use `cmd wifi connect-network` (+ add-network fallback)
        if (!issued) {
            if (secured && password.isEmpty()) {
                return "need_password";
            }
            String secArg = (!secured || "open".equals(security)) ? "open"
                    : ("wpa3".equals(security) ? "wpa3" : "wpa2");
            java.util.List<String[]> cmds = new java.util.ArrayList<>();
            if ("open".equals(secArg)) {
                cmds.add(new String[]{"cmd", "wifi", "connect-network", ssid, "open"});
                cmds.add(new String[]{"cmd", "wifi", "connect-network", ssid, "owe"});
            } else if ("wpa3".equals(secArg)) {
                cmds.add(new String[]{"cmd", "wifi", "connect-network", ssid, "wpa3", password});
                cmds.add(new String[]{"cmd", "wifi", "connect-network", ssid, "wpa2", password});
            } else {
                cmds.add(new String[]{"cmd", "wifi", "connect-network", ssid, "wpa2", password});
                cmds.add(new String[]{"cmd", "wifi", "connect-network", ssid, "wpa3", password});
            }
            String lastOutput = "";
            Exception lastErr = null;
            for (int pass = 0; pass < 2 && !issued; pass++) {
                if (pass == 1 && networkId >= 0) {
                    // Remove stale saved profile on retry so Android cleanly re-adds & associates
                    try { runCommand(new String[]{"cmd", "wifi", "forget-network", Integer.toString(networkId)}, 3_500L); } catch (Exception ignored) { }
                    try { Thread.sleep(300L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
                }
                for (String[] cmd : cmds) {
                    try {
                        String out = runCommand(cmd, 16_000L);
                        lastOutput = out == null ? "" : out.trim();
                        String low = lastOutput.toLowerCase(java.util.Locale.ROOT);
                        if (low.contains("connection succeeded")) {
                            issued = true;
                            confirmedConnected = true;
                            break;
                        }
                        if (!low.contains("failed") && !low.contains("error") && !low.contains("invalid") && !low.contains("usage")) {
                            issued = true;
                            break;
                        }
                        lastErr = new IOException(lastOutput);
                    } catch (Exception e) {
                        lastErr = e;
                    }
                }
            }
            // Extra fallback: add-network then connect-network
            if (!issued && !"open".equals(secArg)) {
                try {
                    runCommand(new String[]{"cmd", "wifi", "add-network", ssid, secArg, password}, 6_000L);
                    String out = runCommand(new String[]{"cmd", "wifi", "connect-network", ssid, secArg, password}, 14_000L);
                    lastOutput = out == null ? "" : out.trim();
                    String low = lastOutput.toLowerCase(java.util.Locale.ROOT);
                    if (!low.contains("failed") && !low.contains("error") && !low.contains("invalid")) {
                        issued = true;
                        if (low.contains("connection succeeded")) confirmedConnected = true;
                    }
                } catch (Exception e) {
                    lastErr = e;
                }
            }
            if (!issued) {
                if (lastErr != null) throw lastErr;
                throw new IOException(lastOutput.isEmpty() ? ("Android rejected Wi-Fi connection to " + ssid) : lastOutput);
            }
            if (!password.isEmpty()) {
                saveWifiCred(ssid, password, secArg);
            }
        }

        if (confirmedConnected) return "connected";

        long deadline = android.os.SystemClock.elapsedRealtime() + 8_000L;
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            if (isWifiAssociatedTo(ssid)) return "connected";
            try { Thread.sleep(650L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
        }
        return "connecting";
    }

    private boolean isWifiAssociatedTo(String ssid) {
        try {
            String st = runCommand(new String[]{"cmd", "wifi", "status"}, 2_500L);
            if (st != null && st.contains(ssid) && st.toLowerCase(java.util.Locale.ROOT).contains("connected")) {
                return true;
            }
        } catch (Exception ignored) { }
        try {
            android.net.wifi.WifiManager wifi = shellContext().getSystemService(android.net.wifi.WifiManager.class);
            if (wifi != null && wifi.isWifiEnabled()) {
                @SuppressWarnings("deprecation")
                android.net.wifi.WifiInfo info = wifi.getConnectionInfo();
                if (info != null && info.getSSID() != null) {
                    String cur = info.getSSID().trim();
                    if (cur.startsWith("\"") && cur.endsWith("\"") && cur.length() >= 2) cur = cur.substring(1, cur.length() - 1);
                    if (ssid.equals(cur)) return true;
                }
            }
        } catch (Exception ignored) { }
        return false;
    }

    private String wifiForget(int networkId) throws Exception {
        verifyIdentity();
        if (networkId < 0) throw new IllegalArgumentException("Invalid network_id");
        runCommand(new String[]{"cmd", "wifi", "forget-network", Integer.toString(networkId)}, 4_000L);
        return "ok";
    }

    private static final class UssdDialogSnapshot {
        final String text;
        final boolean interactive;
        final int[] editCenter;
        final int[] okCenter;
        final int[] cancelCenter;
        UssdDialogSnapshot(String text, boolean interactive, int[] editCenter, int[] okCenter, int[] cancelCenter) {
            this.text = text;
            this.interactive = interactive;
            this.editCenter = editCenter;
            this.okCenter = okCenter;
            this.cancelCenter = cancelCenter;
        }
    }

    private static int[] parseBoundsCenter(String bounds) {
        if (bounds == null) return null;
        var m = java.util.regex.Pattern.compile("\\[(\\d+),(\\d+)\\]\\[(\\d+),(\\d+)\\]").matcher(bounds);
        if (!m.find()) return null;
        int x1 = Integer.parseInt(m.group(1)), y1 = Integer.parseInt(m.group(2));
        int x2 = Integer.parseInt(m.group(3)), y2 = Integer.parseInt(m.group(4));
        return new int[]{(x1 + x2) / 2, (y1 + y2) / 2};
    }

    private static String unescapeXml(String s) {
        if (s == null) return "";
        return s.replace("&#10;", "\n").replace("&#13;", "\r")
                .replace("&amp;", "&").replace("&lt;", "<")
                .replace("&gt;", ">").replace("&quot;", "\"").replace("&apos;", "'");
    }

    private static String xmlAttr(String tag, String name) {
        var m = java.util.regex.Pattern.compile("\\b" + name + "=\"([^\"]*)\"").matcher(tag);
        return m.find() ? unescapeXml(m.group(1)) : "";
    }

    private android.app.UiAutomation ensureUiAutomation() {
        synchronized (uiAutoLock) {
            uiAutoLastUsedMs = android.os.SystemClock.elapsedRealtime();
            if (uiAutomation != null) return uiAutomation;
            try {
                if (uiAutoThread == null || !uiAutoThread.isAlive()) {
                    uiAutoThread = new android.os.HandlerThread("itamas-uiauto");
                    uiAutoThread.start();
                }
                Class<?> connCls = Class.forName("android.app.UiAutomationConnection");
                Class<?> iConnCls = Class.forName("android.app.IUiAutomationConnection");
                Object conn = connCls.getDeclaredConstructor().newInstance();
                java.lang.reflect.Constructor<android.app.UiAutomation> ctor =
                        android.app.UiAutomation.class.getDeclaredConstructor(android.os.Looper.class, iConnCls);
                ctor.setAccessible(true);
                android.app.UiAutomation ua = ctor.newInstance(uiAutoThread.getLooper(), conn);
                boolean connected = false;
                try {
                    // FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES = 1
                    java.lang.reflect.Method connectFlags = android.app.UiAutomation.class.getDeclaredMethod("connect", int.class);
                    connectFlags.setAccessible(true);
                    connectFlags.invoke(ua, 1);
                    connected = true;
                } catch (Throwable ignored) { }
                if (!connected) {
                    java.lang.reflect.Method connectNoArg = android.app.UiAutomation.class.getDeclaredMethod("connect");
                    connectNoArg.setAccessible(true);
                    connectNoArg.invoke(ua);
                }
                try {
                    android.accessibilityservice.AccessibilityServiceInfo info = ua.getServiceInfo();
                    if (info != null) {
                        info.flags |= android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
                                | android.accessibilityservice.AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS;
                        ua.setServiceInfo(info);
                    }
                } catch (Throwable ignored) { }
                uiAutomation = ua;
                return ua;
            } catch (Throwable ignored) {
                return null;
            }
        }
    }

    private void releaseUiAutomation() {
        synchronized (uiAutoLock) {
            android.app.UiAutomation ua = uiAutomation;
            uiAutomation = null;
            if (ua != null) {
                try {
                    java.lang.reflect.Method disc = android.app.UiAutomation.class.getDeclaredMethod("disconnect");
                    disc.setAccessible(true);
                    disc.invoke(ua);
                } catch (Throwable ignored) { }
            }
        }
    }

    private static boolean isUssdPackage(String pkg) {
        if (pkg == null || pkg.isEmpty()) return false;
        return "com.android.phone".equals(pkg)
                || "com.android.server.telecom".equals(pkg)
                || "com.android.incallui".equals(pkg)
                || "android".equals(pkg)
                || pkg.contains("telephony")
                || pkg.contains("telecom");
    }

    private static boolean isTransientUssdProgress(String msg) {
        if (msg == null) return true;
        String trimmed = msg.trim();
        if (trimmed.isEmpty() || "...".equals(trimmed)) return true;
        String low = trimmed.toLowerCase(java.util.Locale.ROOT);
        return low.contains("ussd code running")
                || low.contains("mmi code started")
                || low.contains("running ussd")
                || trimmed.contains("در حال اجرا")
                || trimmed.contains("در حال بررسی")
                || trimmed.contains("کد ussd");
    }

    private static boolean isPositiveButtonNode(String rid, String txt, boolean clickable) {
        String low = txt == null ? "" : txt.trim().toLowerCase(java.util.Locale.ROOT);
        if ("android:id/button1".equals(rid) || rid.endsWith(":id/button1")
                || rid.endsWith(":id/positive_button") || rid.endsWith(":id/send")
                || rid.endsWith(":id/btn_send") || rid.endsWith(":id/ok")) {
            return true;
        }
        return clickable && ("send".equals(low) || "ok".equals(low) || "yes".equals(low)
                || "ارسال".equals(txt) || "تأیید".equals(txt) || "تایید".equals(txt) || "بله".equals(txt));
    }

    private static boolean isNegativeButtonNode(String rid, String txt, boolean clickable) {
        String low = txt == null ? "" : txt.trim().toLowerCase(java.util.Locale.ROOT);
        if ("android:id/button2".equals(rid) || rid.endsWith(":id/button2")
                || rid.endsWith(":id/negative_button") || rid.endsWith(":id/cancel")
                || rid.endsWith(":id/btn_cancel") || rid.endsWith(":id/dismiss")) {
            return true;
        }
        return clickable && ("cancel".equals(low) || "dismiss".equals(low) || "close".equals(low)
                || "انصراف".equals(txt) || "لغو".equals(txt) || "بستن".equals(txt));
    }

    private static final class LiveUssdWindow {
        final String text;
        final boolean interactive;
        final android.view.accessibility.AccessibilityNodeInfo root;
        final android.view.accessibility.AccessibilityNodeInfo editNode;
        final android.view.accessibility.AccessibilityNodeInfo okNode;
        final android.view.accessibility.AccessibilityNodeInfo cancelNode;
        final int[] editCenter;
        final int[] okCenter;
        final int[] cancelCenter;
        LiveUssdWindow(String text, boolean interactive,
                       android.view.accessibility.AccessibilityNodeInfo root,
                       android.view.accessibility.AccessibilityNodeInfo editNode,
                       android.view.accessibility.AccessibilityNodeInfo okNode,
                       android.view.accessibility.AccessibilityNodeInfo cancelNode,
                       int[] editCenter, int[] okCenter, int[] cancelCenter) {
            this.text = text;
            this.interactive = interactive;
            this.root = root;
            this.editNode = editNode;
            this.okNode = okNode;
            this.cancelNode = cancelNode;
            this.editCenter = editCenter;
            this.okCenter = okCenter;
            this.cancelCenter = cancelCenter;
        }
        UssdDialogSnapshot toSnapshot() {
            return new UssdDialogSnapshot(text, interactive, editCenter, okCenter, cancelCenter);
        }
    }

    private static int[] nodeCenter(android.view.accessibility.AccessibilityNodeInfo node) {
        if (node == null) return null;
        android.graphics.Rect r = new android.graphics.Rect();
        node.getBoundsInScreen(r);
        if (r.width() <= 0 || r.height() <= 0) return null;
        return new int[]{r.centerX(), r.centerY()};
    }

    private LiveUssdWindow findLiveUssdWindow() {
        android.app.UiAutomation ua = ensureUiAutomation();
        if (ua == null) return null;
        java.util.List<android.view.accessibility.AccessibilityNodeInfo> roots = new java.util.ArrayList<>();
        try {
            java.util.List<android.view.accessibility.AccessibilityWindowInfo> windows = ua.getWindows();
            if (windows != null) {
                // Scan all windows (including com.android.phone AlertDialog behind Keyguard!)
                for (int i = windows.size() - 1; i >= 0; i--) {
                    try {
                        android.view.accessibility.AccessibilityNodeInfo r = windows.get(i).getRoot();
                        if (r != null) roots.add(r);
                    } catch (Throwable ignored) { }
                }
            }
        } catch (Throwable ignored) { }
        try {
            android.view.accessibility.AccessibilityNodeInfo active = ua.getRootInActiveWindow();
            if (active != null) roots.add(active);
        } catch (Throwable ignored) { }

        for (android.view.accessibility.AccessibilityNodeInfo root : roots) {
            String rootPkg = root.getPackageName() == null ? "" : root.getPackageName().toString();
            if ("com.android.systemui".equals(rootPkg)) continue;
            if (!isUssdPackage(rootPkg)) {
                // Check if any descendant belongs to com.android.phone / telecom
                boolean hasTelChild = false;
                java.util.ArrayDeque<android.view.accessibility.AccessibilityNodeInfo> probe = new java.util.ArrayDeque<>();
                probe.add(root);
                int visited = 0;
                while (!probe.isEmpty() && visited < 40) {
                    android.view.accessibility.AccessibilityNodeInfo cur = probe.poll();
                    visited++;
                    String p = cur.getPackageName() == null ? "" : cur.getPackageName().toString();
                    if ("com.android.phone".equals(p) || "com.android.server.telecom".equals(p) || p.contains("telephony")) {
                        hasTelChild = true;
                        break;
                    }
                    int cc = cur.getChildCount();
                    for (int k = 0; k < cc; k++) {
                        android.view.accessibility.AccessibilityNodeInfo ch = cur.getChild(k);
                        if (ch != null) probe.add(ch);
                    }
                }
                if (!hasTelChild) continue;
            }

            String messageText = "";
            String bestFallback = "";
            android.view.accessibility.AccessibilityNodeInfo editNode = null;
            android.view.accessibility.AccessibilityNodeInfo okNode = null;
            android.view.accessibility.AccessibilityNodeInfo cancelNode = null;

            java.util.ArrayDeque<android.view.accessibility.AccessibilityNodeInfo> q = new java.util.ArrayDeque<>();
            q.add(root);
            int visited = 0;
            while (!q.isEmpty() && visited < 120) {
                android.view.accessibility.AccessibilityNodeInfo node = q.poll();
                visited++;
                String cls = node.getClassName() == null ? "" : node.getClassName().toString();
                String rid = node.getViewIdResourceName() == null ? "" : node.getViewIdResourceName();
                String txt = node.getText() == null ? "" : node.getText().toString().trim();
                boolean clickable = node.isClickable() || cls.endsWith("Button");

                if (editNode == null && (node.isEditable() || cls.endsWith("EditText"))) {
                    editNode = node;
                }
                if (okNode == null && isPositiveButtonNode(rid, txt, clickable)) {
                    okNode = node;
                } else if (cancelNode == null && isNegativeButtonNode(rid, txt, clickable)) {
                    cancelNode = node;
                }
                if ("android:id/message".equals(rid) || rid.endsWith(":id/message")
                        || rid.endsWith(":id/dialog_message") || rid.endsWith(":id/ussd_message")) {
                    if (!txt.isEmpty()) messageText = txt;
                } else if (!txt.isEmpty() && cls.endsWith("TextView")
                        && !rid.endsWith("alertTitle") && !rid.endsWith("title")
                        && !isPositiveButtonNode(rid, txt, true) && !isNegativeButtonNode(rid, txt, true)
                        && txt.length() > bestFallback.length()) {
                    bestFallback = txt;
                }
                int cc = node.getChildCount();
                for (int k = 0; k < cc; k++) {
                    android.view.accessibility.AccessibilityNodeInfo ch = node.getChild(k);
                    if (ch != null) q.add(ch);
                }
            }

            String finalMsg = !messageText.isEmpty() ? messageText : bestFallback;
            if (isTransientUssdProgress(finalMsg)) continue;
            // Require at least one dialog button or EditText so we never accidentally match a random system banner
            if (editNode == null && okNode == null && cancelNode == null && messageText.isEmpty()) continue;
            return new LiveUssdWindow(
                    finalMsg, editNode != null, root, editNode, okNode, cancelNode,
                    nodeCenter(editNode), nodeCenter(okNode), nodeCenter(cancelNode));
        }
        return null;
    }

    private static boolean clickAccessibilityNode(android.view.accessibility.AccessibilityNodeInfo node) {
        android.view.accessibility.AccessibilityNodeInfo cur = node;
        for (int depth = 0; depth < 4 && cur != null; depth++) {
            try {
                if (cur.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK)) {
                    return true;
                }
            } catch (Throwable ignored) { }
            try { cur = cur.getParent(); } catch (Throwable ignored) { break; }
        }
        return false;
    }

    private UssdDialogSnapshot inspectUssdDialog() {
        // 1. Primary: in-process UiAutomation (reads ALL windows even behind Lock Screen, 5ms, never stalls on cursor!)
        LiveUssdWindow live = findLiveUssdWindow();
        if (live != null) {
            return live.toSnapshot();
        }
        // 2. Fallback: uiautomator dump XML (only if UiAutomation unavailable on exotic ROM)
        try {
            runCommand(new String[]{"uiautomator", "dump", USSD_DUMP_PATH}, 4_000L);
            java.io.File dumpFile = new java.io.File(USSD_DUMP_PATH);
            if (!dumpFile.isFile() || dumpFile.length() == 0) return null;
            String xml = new String(java.nio.file.Files.readAllBytes(dumpFile.toPath()), StandardCharsets.UTF_8);
            var nodeMatcher = java.util.regex.Pattern.compile("<node\\s+[^>]+>").matcher(xml);
            boolean hasPhoneOrTelecom = false;
            String messageText = "";
            String bestFallbackText = "";
            int[] editCenter = null;
            int[] okCenter = null;
            int[] cancelCenter = null;
            while (nodeMatcher.find()) {
                String tag = nodeMatcher.group(0);
                String pkg = xmlAttr(tag, "package");
                String cls = xmlAttr(tag, "class");
                String rid = xmlAttr(tag, "resource-id");
                String txt = xmlAttr(tag, "text").trim();
                String bounds = xmlAttr(tag, "bounds");
                if (isUssdPackage(pkg)) hasPhoneOrTelecom = true;
                if (cls.endsWith("EditText")) editCenter = parseBoundsCenter(bounds);
                boolean isButtonCls = cls.endsWith("Button") || "true".equals(xmlAttr(tag, "clickable"));
                if (isPositiveButtonNode(rid, txt, isButtonCls)) {
                    okCenter = parseBoundsCenter(bounds);
                } else if (isNegativeButtonNode(rid, txt, isButtonCls)) {
                    cancelCenter = parseBoundsCenter(bounds);
                }
                if ("android:id/message".equals(rid) || rid.endsWith(":id/message") || rid.endsWith(":id/dialog_message")) {
                    if (!txt.isEmpty()) messageText = txt;
                } else if (!txt.isEmpty() && cls.endsWith("TextView")
                        && !rid.endsWith("alertTitle") && !rid.endsWith("title")
                        && txt.length() > bestFallbackText.length()
                        && isUssdPackage(pkg)) {
                    bestFallbackText = txt;
                }
            }
            String finalMsg = !messageText.isEmpty() ? messageText : (hasPhoneOrTelecom ? bestFallbackText : "");
            if (isTransientUssdProgress(finalMsg)) return null;
            return new UssdDialogSnapshot(finalMsg, editCenter != null, editCenter, okCenter, cancelCenter);
        } catch (Exception ignored) {
            return null;
        }
    }

    private void dismissUssdDialog(UssdDialogSnapshot snap) {
        try {
            LiveUssdWindow live = findLiveUssdWindow();
            if (live != null) {
                android.view.accessibility.AccessibilityNodeInfo target = live.cancelNode != null ? live.cancelNode : live.okNode;
                if (target != null && clickAccessibilityNode(target)) {
                    releaseUiAutomation();
                    return;
                }
            }
            int[] btn = (snap != null && snap.cancelCenter != null) ? snap.cancelCenter
                    : (snap != null && snap.okCenter != null ? snap.okCenter : null);
            if (btn != null) {
                runCommand(new String[]{"input", "tap", Integer.toString(btn[0]), Integer.toString(btn[1])}, 2_000L);
            } else {
                runCommand(new String[]{"input", "keyevent", "KEYCODE_BACK"}, 2_000L);
            }
        } catch (Exception ignored) { }
        releaseUiAutomation();
    }

    private android.telecom.PhoneAccountHandle phoneAccountForSubscription(int subscription) {
        try {
            Context ctx = shellContext();
            android.telecom.TelecomManager telecom = ctx.getSystemService(android.telecom.TelecomManager.class);
            android.telephony.SubscriptionManager sm = ctx.getSystemService(android.telephony.SubscriptionManager.class);
            if (telecom == null) return null;
            java.util.List<android.telecom.PhoneAccountHandle> accounts = telecom.getCallCapablePhoneAccounts();
            if (accounts == null || accounts.isEmpty()) return null;
            if (subscription < 0) return accounts.get(0);
            String targetSub = Integer.toString(subscription);
            int targetSlot = -1;
            String targetIcc = "";
            if (sm != null) {
                try {
                    android.telephony.SubscriptionInfo info = sm.getActiveSubscriptionInfo(subscription);
                    if (info != null) {
                        targetSlot = info.getSimSlotIndex();
                        targetIcc = info.getIccId() == null ? "" : info.getIccId();
                    }
                } catch (Exception ignored) { }
            }
            for (android.telecom.PhoneAccountHandle h : accounts) {
                String id = h.getId() == null ? "" : h.getId();
                if (id.equals(targetSub) || (!targetIcc.isEmpty() && id.contains(targetIcc))) return h;
            }
            if (targetSlot >= 0 && targetSlot < accounts.size()) return accounts.get(targetSlot);
            return accounts.get(0);
        } catch (Exception ignored) {
            return null;
        }
    }

    private void wakeAndDismissKeyguardIfNeeded() {
        try {
            Context ctx = shellContext();
            android.os.PowerManager pm = ctx.getSystemService(android.os.PowerManager.class);
            if (pm != null && !pm.isInteractive()) {
                runCommand(new String[]{"input", "keyevent", "KEYCODE_WAKEUP"}, 2_000L);
                Thread.sleep(220L);
            }
            android.app.KeyguardManager km = ctx.getSystemService(android.app.KeyguardManager.class);
            // Only dismiss non-secure swipe lock; never trigger PIN pad over the USSD/MMI dialog!
            if (km != null && km.isKeyguardLocked() && !km.isKeyguardSecure()) {
                runCommand(new String[]{"wm", "dismiss-keyguard"}, 2_000L);
                Thread.sleep(180L);
            }
        } catch (Exception ignored) { }
    }

    private void wakeDisplayForUssdIfOff() {
        try {
            Context ctx = shellContext();
            android.os.PowerManager pm = ctx.getSystemService(android.os.PowerManager.class);
            if (pm != null && !pm.isInteractive()) {
                // Wake display ONLY so WindowManager lays out com.android.phone's TYPE_SYSTEM_DIALOG
                // over the Lock Screen; NEVER trigger PIN/unlock prompt!
                runCommand(new String[]{"input", "keyevent", "KEYCODE_WAKEUP"}, 2_000L);
                ussdWokeScreen = true;
                Thread.sleep(220L);
            }
        } catch (Exception ignored) { }
    }

    private void sleepScreenIfUssdWokeIt() {
        if (ussdWokeScreen) {
            ussdWokeScreen = false;
            try { Thread.sleep(200L); sleepScreen(); } catch (Exception ignored) { }
        }
    }

    private String tryHeadlessSendUssd(int subscription, String code, long timeoutMs) {
        if (code == null || code.isEmpty()) return null;
        try {
            android.telephony.TelephonyManager tm = shellTelephony(subscription);
            if (tm == null) return null;
            final java.util.concurrent.CountDownLatch latch = new java.util.concurrent.CountDownLatch(1);
            final java.util.concurrent.atomic.AtomicReference<String> replyRef = new java.util.concurrent.atomic.AtomicReference<>("");
            final java.util.concurrent.atomic.AtomicReference<Integer> errCodeRef = new java.util.concurrent.atomic.AtomicReference<>(null);
            android.os.HandlerThread ht = new android.os.HandlerThread("itamas-ussd-shell");
            ht.start();
            try {
                android.os.Handler handler = new android.os.Handler(ht.getLooper());
                long ident = Binder.clearCallingIdentity();
                try {
                    tm.sendUssdRequest(code, new android.telephony.TelephonyManager.UssdResponseCallback() {
                        @Override public void onReceiveUssdResponse(android.telephony.TelephonyManager telephonyManager, String request, CharSequence response) {
                            replyRef.set(response == null ? "" : response.toString());
                            latch.countDown();
                        }
                        @Override public void onReceiveUssdResponseFailed(android.telephony.TelephonyManager telephonyManager, String request, int failureCode) {
                            errCodeRef.set(failureCode);
                            latch.countDown();
                        }
                    }, handler);
                } finally {
                    Binder.restoreCallingIdentity(ident);
                }
                if (latch.await(timeoutMs, TimeUnit.MILLISECONDS) && errCodeRef.get() == null) {
                    String fastReply = replyRef.get();
                    if (fastReply != null && !fastReply.trim().isEmpty()) {
                        return fastReply.trim();
                    }
                }
            } finally {
                ht.quitSafely();
            }
        } catch (Throwable ignored) { }
        return null;
    }

    private String waitUssdDialog(boolean forceDismiss) throws Exception {
        verifyIdentity();
        wakeDisplayForUssdIfOff();
        ensureUiAutomation();

        long deadline = android.os.SystemClock.elapsedRealtime() + 14_000L;
        UssdDialogSnapshot captured = null;
        try { Thread.sleep(700L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            captured = inspectUssdDialog();
            if (captured != null) break;
            try { Thread.sleep(250L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
        }
        if (captured == null) {
            releaseUiAutomation();
            sleepScreenIfUssdWokeIt();
            throw new IOException("No USSD response received from carrier");
        }
        boolean stayOpen = captured.interactive && !forceDismiss;
        if (!stayOpen) {
            dismissUssdDialog(captured);
            sleepScreenIfUssdWokeIt();
        }
        return new JSONObject()
                .put("text", captured.text)
                .put("interactive", stayOpen)
                .toString();
    }

    private boolean invokeDirectMmi(int subscription, String code) {
        // 1. ITelephony.handlePinMmiForSubscriber (supports 2-arg, 3-arg, 4-arg Android 11-16 signatures)
        try {
            Class<?> sm = Class.forName("android.os.ServiceManager");
            IBinder binder = (IBinder) sm.getMethod("getService", String.class).invoke(null, "phone");
            if (binder != null) {
                Class<?> stub = Class.forName("com.android.internal.telephony.ITelephony$Stub");
                Object itel = stub.getMethod("asInterface", IBinder.class).invoke(null, binder);
                int effectiveSub = subscription >= 0 ? subscription
                        : android.telephony.SubscriptionManager.getDefaultVoiceSubscriptionId();
                long ident = Binder.clearCallingIdentity();
                try {
                    for (java.lang.reflect.Method m : itel.getClass().getMethods()) {
                        String name = m.getName();
                        Class<?>[] pts = m.getParameterTypes();
                        if ("handlePinMmiForSubscriber".equals(name)) {
                            if (pts.length == 2 && pts[0] == int.class && pts[1] == String.class) {
                                Object ok = m.invoke(itel, effectiveSub, code);
                                if (Boolean.TRUE.equals(ok)) return true;
                            } else if (pts.length == 3 && pts[0] == int.class && pts[1] == String.class && pts[2] == String.class) {
                                Object ok = m.invoke(itel, effectiveSub, code, "com.android.shell");
                                if (Boolean.TRUE.equals(ok)) return true;
                            } else if (pts.length == 4 && pts[0] == int.class && pts[1] == String.class) {
                                Object ok = m.invoke(itel, effectiveSub, code, "com.android.shell", null);
                                if (Boolean.TRUE.equals(ok)) return true;
                            }
                        } else if ("handlePinMmi".equals(name)) {
                            if (pts.length == 1 && pts[0] == String.class) {
                                Object ok = m.invoke(itel, code);
                                if (Boolean.TRUE.equals(ok)) return true;
                            } else if (pts.length == 2 && pts[0] == String.class && pts[1] == String.class) {
                                Object ok = m.invoke(itel, code, "com.android.shell");
                                if (Boolean.TRUE.equals(ok)) return true;
                            }
                        }
                    }
                } finally {
                    Binder.restoreCallingIdentity(ident);
                }
            }
        } catch (Throwable ignored) { }

        // 2. TelecomManager.handleMmi(String, PhoneAccountHandle)
        try {
            Context ctx = shellContext();
            android.telecom.TelecomManager telecom = ctx.getSystemService(android.telecom.TelecomManager.class);
            if (telecom != null) {
                android.telecom.PhoneAccountHandle handle = phoneAccountForSubscription(subscription);
                long ident = Binder.clearCallingIdentity();
                try {
                    boolean handled = handle != null
                            ? telecom.handleMmi(code, handle)
                            : telecom.handleMmi(code);
                    if (handled) return true;
                } finally {
                    Binder.restoreCallingIdentity(ident);
                }
            }
        } catch (Throwable ignored) { }
        return false;
    }

    private String executeNativeMmiOrUssd(int subscription, String code, boolean forceDismiss) throws Exception {
        // Wake display ONLY (no unlock/PIN!) so WindowManager lays out com.android.phone's AlertDialog
        // over the Lock Screen; we automatically sleepScreen() as soon as the session ends or cancels!
        wakeDisplayForUssdIfOff();
        ensureUiAutomation();

        // Dismiss any stale USSD dialog left over from an earlier session
        LiveUssdWindow stale = findLiveUssdWindow();
        if (stale != null) {
            dismissUssdDialog(stale.toSnapshot());
            ensureUiAutomation();
            try { Thread.sleep(200L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
        }

        boolean placed = invokeDirectMmi(subscription, code);
        if (!placed) {
            try {
                Context ctx = shellContext();
                android.telecom.TelecomManager telecom = ctx.getSystemService(android.telecom.TelecomManager.class);
                if (telecom != null) {
                    android.os.Bundle extras = new android.os.Bundle();
                    android.telecom.PhoneAccountHandle handle = phoneAccountForSubscription(subscription);
                    if (handle != null) {
                        extras.putParcelable(android.telecom.TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, handle);
                    }
                    Uri uri = Uri.fromParts("tel", code, null);
                    long ident = Binder.clearCallingIdentity();
                    try {
                        telecom.placeCall(uri, extras);
                        placed = true;
                    } finally {
                        Binder.restoreCallingIdentity(ident);
                    }
                }
            } catch (Exception ignored) { }
        }

        if (!placed) {
            String encoded = Uri.encode(code);
            runCommand(new String[]{"am", "start", "-a", "android.intent.action.CALL", "-d", "tel:" + encoded}, 4_000L);
        }

        long deadline = android.os.SystemClock.elapsedRealtime() + 13_000L;
        UssdDialogSnapshot captured = null;
        try { Thread.sleep(650L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            captured = inspectUssdDialog();
            if (captured != null) break;
            try { Thread.sleep(250L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
        }
        if (captured == null) {
            releaseUiAutomation();
            sleepScreenIfUssdWokeIt();
            throw new IOException("No USSD response received from carrier");
        }
        boolean stayOpen = captured.interactive && !forceDismiss;
        if (!stayOpen) {
            dismissUssdDialog(captured);
            sleepScreenIfUssdWokeIt();
        }
        return new JSONObject()
                .put("text", captured.text)
                .put("interactive", stayOpen)
                .toString();
    }

    private String sendUssd(int subscription, String rawCode) throws Exception {
        verifyIdentity();
        String code = rawCode == null ? "" : rawCode.trim();
        if (code.isEmpty()) throw new IllegalArgumentException("Empty USSD code");
        lastUssdCode = code;
        lastUssdSub = subscription;

        // 1. Fast headless TelephonyManager.sendUssdRequest — works 100% with screen OFF & LOCKED
        //    for both single-step USSD (*141*1#) AND MMI codes (*#21#, **21*...#, ##21#, ##002#)!
        String fastReply = tryHeadlessSendUssd(subscription, code, 4_500L);
        if (fastReply != null) {
            return new JSONObject().put("text", fastReply).put("interactive", false).toString();
        }

        // 2. Interactive / MMI path via Binder handleMmi + UiAutomation over Lock Screen (no unlock needed!)
        return executeNativeMmiOrUssd(subscription, code, false);
    }

    private String ussdReply(String rawInput) throws Exception {
        verifyIdentity();
        String input = rawInput == null ? "" : rawInput.trim();
        if (input.isEmpty()) throw new IllegalArgumentException("Empty USSD reply");

        wakeDisplayForUssdIfOff();
        ensureUiAutomation();

        LiveUssdWindow live = findLiveUssdWindow();
        String prevText = null;
        boolean submittedViaA11y = false;
        if (live != null) {
            prevText = live.text;
            if (live.editNode != null) {
                try {
                    live.editNode.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_FOCUS);
                    android.os.Bundle args = new android.os.Bundle();
                    args.putCharSequence(
                            android.view.accessibility.AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                            input);
                    boolean setOk = live.editNode.performAction(
                            android.view.accessibility.AccessibilityNodeInfo.ACTION_SET_TEXT, args);
                    if (setOk && live.okNode != null) {
                        Thread.sleep(100L);
                        submittedViaA11y = clickAccessibilityNode(live.okNode);
                    }
                } catch (Throwable ignored) { }
            }
        } else {
            UssdDialogSnapshot before = inspectUssdDialog();
            if (before != null) {
                prevText = before.text;
            } else {
                // Chained USSD fallback (e.g. *141# + reply "2" -> *141*2#) if dialog timed out or ROM hid it!
                String base = lastUssdCode;
                if (base != null && base.endsWith("#") && base.length() >= 3) {
                    String chained = base.substring(0, base.length() - 1) + "*" + input + "#";
                    lastUssdCode = chained;
                    String chainedFast = tryHeadlessSendUssd(lastUssdSub, chained, 6_000L);
                    if (chainedFast != null) {
                        releaseUiAutomation();
                        sleepScreenIfUssdWokeIt();
                        return new JSONObject().put("text", chainedFast).put("interactive", false).toString();
                    }
                    return executeNativeMmiOrUssd(lastUssdSub, chained, false);
                }
                releaseUiAutomation();
                sleepScreenIfUssdWokeIt();
                throw new IOException("USSD session is no longer open on Android");
            }
        }

        if (!submittedViaA11y) {
            UssdDialogSnapshot before = live != null ? live.toSnapshot() : inspectUssdDialog();
            if (before == null) {
                releaseUiAutomation();
                sleepScreenIfUssdWokeIt();
                throw new IOException("USSD session is no longer open on Android");
            }
            if (before.editCenter != null) {
                runCommand(new String[]{"input", "tap", Integer.toString(before.editCenter[0]), Integer.toString(before.editCenter[1])}, 2_000L);
                Thread.sleep(280L);
            }
            runCommand(new String[]{"input", "text", input}, 3_000L);
            Thread.sleep(220L);
            LiveUssdWindow afterLive = findLiveUssdWindow();
            if (afterLive != null && afterLive.okNode != null && clickAccessibilityNode(afterLive.okNode)) {
                submittedViaA11y = true;
            } else {
                UssdDialogSnapshot afterTyping = afterLive != null ? afterLive.toSnapshot() : inspectUssdDialog();
                int[] sendBtn = (afterTyping != null && afterTyping.okCenter != null)
                        ? afterTyping.okCenter : before.okCenter;
                if (sendBtn != null) {
                    runCommand(new String[]{"input", "tap", Integer.toString(sendBtn[0]), Integer.toString(sendBtn[1])}, 2_000L);
                } else {
                    runCommand(new String[]{"input", "keyevent", "KEYCODE_ENTER"}, 2_000L);
                }
            }
        }

        if (lastUssdCode != null && lastUssdCode.endsWith("#")) {
            lastUssdCode = lastUssdCode.substring(0, lastUssdCode.length() - 1) + "*" + input + "#";
        }

        long deadline = android.os.SystemClock.elapsedRealtime() + 12_000L;
        try { Thread.sleep(650L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); }
        UssdDialogSnapshot next = null;
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            UssdDialogSnapshot cur = inspectUssdDialog();
            if (cur != null && !cur.text.equals(prevText)) {
                next = cur;
                break;
            }
            try { Thread.sleep(250L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
        }
        if (next == null) {
            UssdDialogSnapshot cur = inspectUssdDialog();
            if (cur == null) {
                releaseUiAutomation();
                sleepScreenIfUssdWokeIt();
                return new JSONObject().put("text", "USSD session completed").put("interactive", false).toString();
            }
            next = cur;
        }
        if (!next.interactive) {
            dismissUssdDialog(next);
            sleepScreenIfUssdWokeIt();
        }
        return new JSONObject().put("text", next.text).put("interactive", next.interactive).toString();
    }

    private String ussdCancel() throws Exception {
        verifyIdentity();
        lastUssdCode = "";
        ensureUiAutomation();
        // Repeatedly dismiss until the USSD dialog is guaranteed closed on Android
        for (int attempt = 0; attempt < 3; attempt++) {
            LiveUssdWindow live = findLiveUssdWindow();
            if (live == null) {
                UssdDialogSnapshot snap = inspectUssdDialog();
                if (snap == null) break;
                int[] btn = snap.cancelCenter != null ? snap.cancelCenter : snap.okCenter;
                if (btn != null) {
                    try { runCommand(new String[]{"input", "tap", Integer.toString(btn[0]), Integer.toString(btn[1])}, 2_000L); } catch (Exception ignored) { }
                } else {
                    try { runCommand(new String[]{"input", "keyevent", "KEYCODE_BACK"}, 2_000L); } catch (Exception ignored) { }
                }
            } else {
                android.view.accessibility.AccessibilityNodeInfo target = live.cancelNode != null ? live.cancelNode : live.okNode;
                boolean clicked = target != null && clickAccessibilityNode(target);
                if (!clicked) {
                    int[] btn = live.cancelCenter != null ? live.cancelCenter : live.okCenter;
                    if (btn != null) {
                        try { runCommand(new String[]{"input", "tap", Integer.toString(btn[0]), Integer.toString(btn[1])}, 2_000L); } catch (Exception ignored) { }
                    } else {
                        try { runCommand(new String[]{"input", "keyevent", "KEYCODE_BACK"}, 2_000L); } catch (Exception ignored) { }
                    }
                }
            }
            try { Thread.sleep(220L); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
        }
        releaseUiAutomation();
        sleepScreenIfUssdWokeIt();
        return "ok";
    }

    private java.util.List<android.telephony.CellInfo> pollLiveCellInfo(
            android.telephony.TelephonyManager scoped, int sub) {
        if (scoped == null || Build.VERSION.SDK_INT < 29) return null;
        long now = android.os.SystemClock.elapsedRealtime();
        Long prevAt = lastCellPollAtMs.get(sub);
        if (prevAt != null && (now - prevAt) < 2_800L) {
            return lastCellPollResult.get(sub);
        }
        lastCellPollAtMs.put(sub, now);
        final CountDownLatch latch = new CountDownLatch(1);
        final java.util.concurrent.atomic.AtomicReference<java.util.List<android.telephony.CellInfo>> ref =
                new java.util.concurrent.atomic.AtomicReference<>(null);
        try {
            long ident = Binder.clearCallingIdentity();
            try {
                scoped.requestCellInfoUpdate(RADIO_POLL_EXEC, new android.telephony.TelephonyManager.CellInfoCallback() {
                    @Override public void onCellInfo(java.util.List<android.telephony.CellInfo> cellInfo) {
                        ref.set(cellInfo);
                        latch.countDown();
                    }
                    @Override public void onError(int errorCode, Throwable detail) {
                        latch.countDown();
                    }
                });
            } finally {
                Binder.restoreCallingIdentity(ident);
            }
            latch.await(750L, TimeUnit.MILLISECONDS);
        } catch (Throwable ignored) { }
        java.util.List<android.telephony.CellInfo> fresh = ref.get();
        if (fresh != null && !fresh.isEmpty()) {
            lastCellPollResult.put(sub, fresh);
            return fresh;
        }
        try {
            long ident = Binder.clearCallingIdentity();
            try {
                java.util.List<android.telephony.CellInfo> fallback = scoped.getAllCellInfo();
                if (fallback != null && !fallback.isEmpty()) {
                    lastCellPollResult.put(sub, fallback);
                    return fallback;
                }
            } finally {
                Binder.restoreCallingIdentity(ident);
            }
        } catch (Throwable ignored) { }
        return lastCellPollResult.get(sub);
    }

    private String radioSnapshot() throws Exception {
        verifyIdentity();
        JSONArray values = new JSONArray();
        Context shell = shellContext();
        android.telephony.SubscriptionManager sm = shell.getSystemService(android.telephony.SubscriptionManager.class);
        android.telephony.TelephonyManager rootTm = shell.getSystemService(android.telephony.TelephonyManager.class);
        if (sm == null || rootTm == null) return values.toString();
        java.util.List<android.telephony.SubscriptionInfo> active = null;
        long ident = Binder.clearCallingIdentity();
        try { active = sm.getActiveSubscriptionInfoList(); }
        catch (Throwable ignored) { }
        finally { Binder.restoreCallingIdentity(ident); }
        if (active == null) return values.toString();
        int defaultDataSub = android.telephony.SubscriptionManager.getDefaultDataSubscriptionId();
        for (android.telephony.SubscriptionInfo info : active) {
            int sub = info.getSubscriptionId();
            if (sub < 0) continue;
            android.telephony.TelephonyManager scoped = rootTm.createForSubscriptionId(sub);
            Integer level = null;
            Integer dbm = null;
            String mode = "";

            // Actively query the cellular baseband via RIL_REQUEST_GET_CELL_INFO_LIST!
            // This bypasses Android's screen-off unsolicited indication filter so live dBm,
            // signal bars, and radio technology update even while Android's display is OFF!
            java.util.List<android.telephony.CellInfo> liveCells = pollLiveCellInfo(scoped, sub);
            boolean hasLiveNrCell = false;
            String cellMode = "";
            Integer cellLevel = null;
            Integer cellDbm = null;
            if (liveCells != null) {
                for (android.telephony.CellInfo ci : liveCells) {
                    if (ci == null) continue;
                    boolean isNr = Build.VERSION.SDK_INT >= 29 && ci instanceof android.telephony.CellInfoNr;
                    if (isNr) hasLiveNrCell = true;
                    if (!ci.isRegistered()) continue;
                    android.telephony.CellSignalStrength css = null;
                    String tech = "";
                    if (isNr) {
                        tech = "5G";
                        css = ci.getCellSignalStrength();
                    } else if (ci instanceof android.telephony.CellInfoLte) {
                        tech = "LTE";
                        css = ((android.telephony.CellInfoLte) ci).getCellSignalStrength();
                    } else if (ci instanceof android.telephony.CellInfoWcdma) {
                        tech = "3G";
                        css = ((android.telephony.CellInfoWcdma) ci).getCellSignalStrength();
                    } else if (Build.VERSION.SDK_INT >= 29 && ci instanceof android.telephony.CellInfoTdscdma) {
                        tech = "3G";
                        css = ci.getCellSignalStrength();
                    } else if (ci instanceof android.telephony.CellInfoGsm) {
                        tech = "2G";
                        css = ((android.telephony.CellInfoGsm) ci).getCellSignalStrength();
                    } else if (ci instanceof android.telephony.CellInfoCdma) {
                        tech = "3G";
                        css = ((android.telephony.CellInfoCdma) ci).getCellSignalStrength();
                    }
                    if (!tech.isEmpty()) {
                        if ("5G".equals(tech) || cellMode.isEmpty()) cellMode = tech;
                    }
                    if (css != null) {
                        int d = css.getDbm();
                        int l = css.getLevel();
                        if (d < -1 && d > -150 && (cellDbm == null || "5G".equals(tech))) cellDbm = d;
                        if (l >= 0 && l <= 4 && (cellLevel == null || "5G".equals(tech))) cellLevel = l;
                    }
                }
            }

            long id2 = Binder.clearCallingIdentity();
            try {
                if (cellLevel != null) level = cellLevel;
                if (cellDbm != null) dbm = cellDbm;
                try {
                    android.telephony.SignalStrength sig = scoped.getSignalStrength();
                    if (sig != null) {
                        if (level == null) level = sig.getLevel();
                        if (dbm == null && Build.VERSION.SDK_INT >= 29) {
                            for (android.telephony.CellSignalStrength cell : sig.getCellSignalStrengths()) {
                                int d = cell.getDbm();
                                if (d < -1) { dbm = d; break; }
                            }
                        }
                    }
                } catch (Throwable ignored) { }

                String pref = "";
                if (Build.VERSION.SDK_INT >= 31) {
                    try {
                        long mask = scoped.getAllowedNetworkTypesForReason(
                                android.telephony.TelephonyManager.ALLOWED_NETWORK_TYPES_REASON_USER);
                        if (mask > 0) {
                            if ((mask & android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_NR) != 0) pref = "NR";
                            else if ((mask & android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_LTE) != 0) pref = "LTE";
                            else if ((mask & android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_UMTS) != 0) pref = "3G";
                        }
                    } catch (Throwable ignored) { }
                }
                boolean nrDisabled = "LTE".equals(pref) || "3G".equals(pref) || "2G".equals(pref);
                boolean airplaneOn = false;
                try {
                    airplaneOn = android.provider.Settings.Global.getInt(
                            shell.getContentResolver(),
                            android.provider.Settings.Global.AIRPLANE_MODE_ON, 0) != 0;
                } catch (Throwable ignored) { }
                boolean inService = !airplaneOn;
                String serviceState = airplaneOn ? "airplane" : "in_service";

                if (!airplaneOn) {
                    try {
                        android.telephony.ServiceState ss = scoped.getServiceState();
                        if (ss != null) {
                            int voiceState = ss.getState();
                            boolean wwanRegistered = (voiceState == android.telephony.ServiceState.STATE_IN_SERVICE);
                            if (Build.VERSION.SDK_INT >= 30) {
                                for (android.telephony.NetworkRegistrationInfo nri : ss.getNetworkRegistrationInfoList()) {
                                    if (nri == null) continue;
                                    if (nri.getTransportType() == android.telephony.AccessNetworkConstants.TRANSPORT_TYPE_WWAN
                                            && nri.isRegistered()) {
                                        wwanRegistered = true;
                                    }
                                    String s = nri.toString();
                                    if (!nrDisabled && (s.contains("nrState=CONNECTED") || s.contains("nrState=NOT_RESTRICTED"))) {
                                        mode = "5G";
                                        break;
                                    }
                                    if (nri.isRegistered()) {
                                        int tech = nri.getAccessNetworkTechnology();
                                        String t = switch (tech) {
                                            case 20 -> "5G";
                                            case 13, 19 -> "LTE";
                                            case 3, 5, 6, 8, 9, 10, 12, 14, 15, 17 -> "3G";
                                            case 1, 2, 4, 7, 11, 16 -> "2G";
                                            case 18 -> "Wi-Fi";
                                            default -> "";
                                        };
                                        if ("5G".equals(t) && !nrDisabled) { mode = "5G"; break; }
                                        if ("LTE".equals(t) && s.contains("isUsingCarrierAggregation=true")) mode = "LTE+";
                                        else if (mode.isEmpty() && !t.isEmpty()) mode = t;
                                    }
                                }
                            }
                            if (!wwanRegistered) {
                                inService = false;
                                if (voiceState == android.telephony.ServiceState.STATE_POWER_OFF) serviceState = "power_off";
                                else if (voiceState == android.telephony.ServiceState.STATE_EMERGENCY_ONLY) serviceState = "emergency_only";
                                else serviceState = "no_service";
                            }
                        }
                    } catch (Throwable ignored) { }
                }
                if (mode.isEmpty() && !cellMode.isEmpty()) {
                    mode = ("LTE".equals(cellMode) && hasLiveNrCell && !nrDisabled) ? "5G" : cellMode;
                } else if ("LTE".equals(mode) && hasLiveNrCell && !nrDisabled) {
                    mode = "5G";
                }
                if (mode.isEmpty()) {
                    try {
                        int dt = scoped.getDataNetworkType();
                        mode = switch (dt) {
                            case 20 -> "5G";
                            case 13, 19 -> "LTE";
                            case 3, 5, 6, 8, 9, 10, 12, 14, 15, 17 -> "3G";
                            case 1, 2, 4, 7, 11, 16 -> "2G";
                            default -> "";
                        };
                    } catch (Throwable ignored) { }
                }
                if (mode.isEmpty()) {
                    try {
                        int vt = scoped.getVoiceNetworkType();
                        mode = switch (vt) {
                            case 20 -> "5G";
                            case 13, 19 -> "LTE";
                            case 3, 5, 6, 8, 9, 10, 12, 14, 15, 17 -> "3G";
                            case 1, 2, 4, 7, 11, 16 -> "2G";
                            default -> "";
                        };
                    } catch (Throwable ignored) { }
                }
                if (!inService) {
                    level = 0;
                    dbm = null;
                    mode = "";
                } else if (mode.isEmpty()) {
                    if ("NR".equals(pref)) mode = "5G";
                    else if (!pref.isEmpty()) mode = pref;
                }
                values.put(new JSONObject()
                        .put("id", "radio:" + sub)
                        .put("label", "SIM " + (info.getSimSlotIndex() + 1))
                        .put("carrier_name", DefaultCallAccount.cleanCarrierName(shell, info, sub, ""))
                        .put("slot_index", info.getSimSlotIndex())
                        .put("sub_id", sub)
                        .put("in_service", inService)
                        .put("service_state", serviceState)
                        .put("signal_level", level)
                        .put("signal_dbm", dbm == null ? JSONObject.NULL : dbm)
                        .put("network_mode", mode)
                        .put("default_data", sub == defaultDataSub));
            } finally {
                Binder.restoreCallingIdentity(id2);
            }
        }
        return values.toString();
    }


    private static String mapPreferredNetworkModeInt(int mode) {
        if (mode < 0) return "";
        if (mode >= 23 && mode <= 33) return "5G";
        return switch (mode) {
            case 8, 9, 10, 11, 12, 15, 17, 19, 20, 22 -> "LTE";
            case 0, 2, 3, 4, 5, 6, 7, 13, 14, 16, 18, 21 -> "3G";
            case 1 -> "2G";
            default -> "";
        };
    }

    private String preferredNetworksSnapshot() throws Exception {
        verifyIdentity();
        JSONObject result = new JSONObject();
        Context shell = shellContext();
        android.telephony.SubscriptionManager sm = shell.getSystemService(android.telephony.SubscriptionManager.class);
        android.telephony.TelephonyManager rootTm = shell.getSystemService(android.telephony.TelephonyManager.class);
        if (sm == null || rootTm == null) return result.toString();
        java.util.List<android.telephony.SubscriptionInfo> active = null;
        long ident = Binder.clearCallingIdentity();
        try { active = sm.getActiveSubscriptionInfoList(); }
        catch (Throwable ignored) { }
        finally { Binder.restoreCallingIdentity(ident); }
        if (active == null) return result.toString();

        for (android.telephony.SubscriptionInfo info : active) {
            int sub = info.getSubscriptionId();
            int slot = info.getSimSlotIndex();
            if (sub < 0) continue;
            String label = "";

            // 1. Android 13+ cmd phone get-allowed-network-types-for-users (reads exact user setting)
            if (Build.VERSION.SDK_INT >= 33 && slot >= 0) {
                try {
                    String out = runCommand(new String[]{
                            "cmd", "phone", "get-allowed-network-types-for-users", "-s", Integer.toString(slot)
                    }, 1_800L);
                    String norm = out == null ? "" : out.toUpperCase(java.util.Locale.ROOT);
                    if (norm.contains("NR")) label = "5G";
                    else if (norm.contains("LTE")) label = "LTE";
                    else if (norm.contains("UMTS") || norm.contains("HSPA") || norm.contains("TDSCDMA") || norm.contains("EVDO")) label = "3G";
                    else if (norm.contains("GSM")) label = "2G";
                } catch (Throwable ignored) { }
            }

            // 2. Android 12+ TelephonyManager.getAllowedNetworkTypesForReason(USER)
            if (label.isEmpty() && Build.VERSION.SDK_INT >= 31) {
                long id2 = Binder.clearCallingIdentity();
                try {
                    long mask = rootTm.createForSubscriptionId(sub).getAllowedNetworkTypesForReason(
                            android.telephony.TelephonyManager.ALLOWED_NETWORK_TYPES_REASON_USER);
                    if (mask > 0) {
                        if ((mask & android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_NR) != 0) label = "5G";
                        else if ((mask & (android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_LTE
                                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_LTE_CA)) != 0) label = "LTE";
                        else if ((mask & (android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_UMTS
                                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSDPA
                                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSUPA
                                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSPA
                                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSPAP)) != 0) label = "3G";
                        else if ((mask & (android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_GSM
                                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_GPRS
                                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_EDGE)) != 0) label = "2G";
                    }
                } catch (Throwable ignored) {
                } finally {
                    Binder.restoreCallingIdentity(id2);
                }
            }

            // 3. Settings.Global preferred_network_mode<subId> / preferred_network_mode
            if (label.isEmpty()) {
                try {
                    int m = android.provider.Settings.Global.getInt(
                            shell.getContentResolver(), "preferred_network_mode" + sub, -1);
                    label = mapPreferredNetworkModeInt(m);
                } catch (Throwable ignored) { }
            }
            if (label.isEmpty()) {
                try {
                    String raw = android.provider.Settings.Global.getString(
                            shell.getContentResolver(), "preferred_network_mode");
                    if (raw != null && !raw.isEmpty()) {
                        String[] parts = raw.split(",");
                        String token = (slot >= 0 && slot < parts.length) ? parts[slot].trim() : parts[0].trim();
                        label = mapPreferredNetworkModeInt(Integer.parseInt(token));
                    }
                } catch (Throwable ignored) { }
            }
            if (!label.isEmpty()) {
                result.put(Integer.toString(sub), label);
            }
        }
        return result.toString();
    }

    private String hotspotStatus() throws Exception {
        try {
            Context shell = shellContext();
            android.net.wifi.WifiManager wifi = shell.getSystemService(android.net.wifi.WifiManager.class);
            if (wifi != null) {
                try {
                    Object state = wifi.getClass().getMethod("getWifiApState").invoke(wifi);
                    if (state instanceof Integer code) {
                        return Boolean.toString(code == 13);
                    }
                } catch (Exception ignored) { }
                try {
                    Object enabled = wifi.getClass().getMethod("isWifiApEnabled").invoke(wifi);
                    if (enabled instanceof Boolean flag) {
                        return Boolean.toString(flag);
                    }
                } catch (Exception ignored) { }
            }
            android.net.ConnectivityManager cm = shell.getSystemService(android.net.ConnectivityManager.class);
            if (cm != null) {
                try {
                    Object ifaces = cm.getClass().getMethod("getTetheredIfaces").invoke(cm);
                    if (ifaces instanceof String[] list) {
                        for (String name : list) {
                            if (isTetheredWifiInterfaceName(name)) return "true";
                        }
                        return "false";
                    }
                } catch (Exception ignored) { }
            }
        } catch (Exception ignored) { }
        return Boolean.toString(hasActiveSoftApInterface());
    }

    private static boolean isTetheredWifiInterfaceName(String name) {
        if (name == null || name.isEmpty()) return false;
        String lower = name.toLowerCase(java.util.Locale.ROOT);
        return lower.startsWith("ap")
                || lower.startsWith("swlan")
                || lower.startsWith("softap")
                || lower.startsWith("wifi-ap")
                || lower.startsWith("wlan");
    }

    private static boolean isSoftApInterfaceName(String name) {
        if (name == null || name.isEmpty()) return false;
        String lower = name.toLowerCase(java.util.Locale.ROOT);
        return lower.startsWith("ap")
                || lower.startsWith("swlan")
                || lower.startsWith("softap")
                || lower.startsWith("wifi-ap")
                || (lower.startsWith("wlan") && !"wlan0".equals(lower));
    }

    private static boolean hasActiveSoftApInterface() {
        try {
            java.util.Enumeration<java.net.NetworkInterface> ifaces = java.net.NetworkInterface.getNetworkInterfaces();
            while (ifaces != null && ifaces.hasMoreElements()) {
                java.net.NetworkInterface nif = ifaces.nextElement();
                if (!nif.isUp() || nif.isLoopback()) continue;
                if (!isSoftApInterfaceName(nif.getName())) continue;
                java.util.Enumeration<java.net.InetAddress> addrs = nif.getInetAddresses();
                while (addrs.hasMoreElements()) {
                    java.net.InetAddress addr = addrs.nextElement();
                    if (addr instanceof java.net.Inet4Address && !addr.isLoopbackAddress()) {
                        return true;
                    }
                }
            }
        } catch (Exception ignored) { }
        return false;
    }

    private String setNetworkMode(int subscription, String mode) throws Exception {
        verifyIdentity();

        long gsm = android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_GSM
                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_GPRS
                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_EDGE;
        long umts = android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_UMTS
                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSDPA
                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSUPA
                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSPA
                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSPAP;
        long lte = android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_LTE
                | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_LTE_CA;
        long nr = android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_NR;
        long mask = switch (mode) {
            case "auto", "5g" -> nr | lte | umts | gsm;
            case "lte" -> lte | umts | gsm;
            case "3g" -> umts | gsm;
            case "2g" -> gsm;
            default -> throw new IllegalArgumentException("Unknown network mode");
        };
        // The shell command runs under the ADB identity and addresses the SIM
        // slot, whereas the iPhone sends an Android subscription ID.
        if (Build.VERSION.SDK_INT >= 33) {
            int slot = android.telephony.SubscriptionManager.getSlotIndex(subscription);
            if (slot >= 0) {
                try {
                    runCommand(new String[]{"cmd", "phone",
                            "set-allowed-network-types-for-users", "-s", Integer.toString(slot),
                            Long.toBinaryString(mask)});
                    String actual = runCommand(new String[]{"cmd", "phone",
                            "get-allowed-network-types-for-users", "-s", Integer.toString(slot)});
                    String normalized = actual.toUpperCase(java.util.Locale.ROOT);
                    boolean confirmed = switch (mode) {
                        case "5g" -> normalized.contains("NR") && normalized.contains("LTE");
                        case "lte" -> normalized.contains("LTE") && !normalized.contains("NR");
                        case "3g" -> normalized.contains("UMTS") && !normalized.contains("LTE") && !normalized.contains("NR");
                        case "2g" -> normalized.contains("GSM") && !normalized.contains("LTE") && !normalized.contains("NR");
                        default -> normalized.contains("NR") && normalized.contains("LTE");
                    };
                    if (!confirmed)
                        throw new IOException("Android phone service did not confirm network mode");
                    networkDiagnostic("preferred_network", "adb_verified", null);
                    return "ok";
                } catch (Exception commandFailure) {
                    networkDiagnostic("preferred_network", "adb_command_failed", commandFailure);
                }
            } else networkDiagnostic("preferred_network", "sim_slot_unavailable", null);
        }
        android.telephony.TelephonyManager manager = shellTelephony(subscription);
        if (Build.VERSION.SDK_INT < 33) {
            int preferred = switch (mode) {
                case "3g" -> 2;
                case "2g" -> 1;
                case "lte" -> 11;
                case "5g" -> 24;
                case "auto" -> 26;
                default -> throw new IllegalArgumentException("Unknown network mode");
            };
            Object ok = manager.getClass().getMethod("setPreferredNetworkType", int.class)
                    .invoke(manager, preferred);
            if (Boolean.FALSE.equals(ok)) throw new IOException("Network preference rejected");
            Object actual = manager.getClass().getMethod("getPreferredNetworkType").invoke(manager);
            if (!Integer.valueOf(preferred).equals(actual)) throw new IOException("Network preference unconfirmed");
            return "ok";
        }
        try {
            manager.setAllowedNetworkTypesForReason(
                    android.telephony.TelephonyManager.ALLOWED_NETWORK_TYPES_REASON_USER, mask);
        } catch (RuntimeException denied) {
            try {
                Class<?> sm = Class.forName("android.os.ServiceManager");
                Object binder = sm.getMethod("getService", String.class).invoke(null, "phone");
                Class<?> stub = Class.forName("com.android.internal.telephony.ITelephony$Stub");
                Object itel = stub.getMethod("asInterface", android.os.IBinder.class).invoke(null, binder);
                itel.getClass().getMethod("setAllowedNetworkTypesForReason", int.class, int.class, long.class)
                        .invoke(itel, subscription, 0, mask);
            } catch (Exception binderDenied) {
                int slot = android.telephony.SubscriptionManager.getSlotIndex(subscription);
                if (slot < 0) throw new IOException("SIM slot unavailable", denied);
                runCommand(new String[]{"cmd", "phone", "set-allowed-network-types-for-users", "-s",
                        Integer.toString(slot), Long.toBinaryString(mask)});
            }
        }
        // Verify only when TelephonyManager is usable in shell context; on Android 14/15
        // getAllowedNetworkTypesForReason can throw NPE even after the mode was applied.
        if (manager != null) {
            try {
                long applied = manager.getAllowedNetworkTypesForReason(
                        android.telephony.TelephonyManager.ALLOWED_NETWORK_TYPES_REASON_USER);
                boolean ok = switch (mode) {
                    case "5g", "auto" -> (applied & nr) != 0;
                    case "lte" -> (applied & lte) != 0 && (applied & nr) == 0;
                    case "3g" -> (applied & umts) != 0 && (applied & lte) == 0 && (applied & nr) == 0;
                    case "2g" -> (applied & gsm) != 0 && (applied & umts) == 0 && (applied & lte) == 0 && (applied & nr) == 0;
                    default -> applied == mask;
                };
                if (!ok) throw new IOException("Network preference was not applied (applied=" + applied + ")");
            } catch (NullPointerException | SecurityException ignored) {
                // Mode was already applied via ITelephony or cmd phone above.
            }
        }
        return "ok";
    }

    private android.telephony.TelephonyManager shellTelephony(int subscription) throws Exception {
        if (subscription < 0) throw new IllegalArgumentException("SIM unavailable");
        Context shell = shellContext();
        android.telephony.TelephonyManager telephony = shell.getSystemService(android.telephony.TelephonyManager.class);
        if (telephony == null) throw new IOException("Android telephony service unavailable");
        // Querying SubscriptionInfo under a shell attribution may require another
        // permission even when the requested per-subscription telephony API works.
        return telephony.createForSubscriptionId(subscription);
    }

    private String setDataSIM(int subscription) throws Exception {
        verifyIdentity();
        if (subscription < 0) throw new IllegalArgumentException("SIM unavailable");

        boolean dataWasEnabled = true;
        try {
            String raw = runCommand(new String[]{"settings", "get", "global", "mobile_data"}).trim();
            if ("0".equals(raw)) dataWasEnabled = false;
        } catch (Exception ignored) { }

        boolean invoked = false;
        Exception lastFailure = null;

        // 1. Direct ISub binder (works under uid=2000 shell on Android 11-16)
        try {
            Class<?> sm = Class.forName("android.os.ServiceManager");
            IBinder binder = (IBinder) sm.getMethod("getService", String.class).invoke(null, "isub");
            if (binder != null) {
                Class<?> stub = Class.forName("com.android.internal.telephony.ISub$Stub");
                Object isub = stub.getMethod("asInterface", IBinder.class).invoke(null, binder);
                isub.getClass().getMethod("setDefaultDataSubId", int.class).invoke(isub, subscription);
                invoked = true;
            }
        } catch (Exception error) {
            lastFailure = error;
        }

        // 2. SubscriptionManager.setDefaultDataSubId via shellContext
        if (!invoked) {
            try {
                Context shell = shellContext();
                android.telephony.SubscriptionManager manager = shell.getSystemService(android.telephony.SubscriptionManager.class);
                if (manager != null) {
                    manager.getClass().getMethod("setDefaultDataSubId", int.class).invoke(manager, subscription);
                    invoked = true;
                }
            } catch (Exception error) {
                lastFailure = error;
            }
        }

        // 3. Global setting fallback (multi_sim_data_call)
        try {
            runCommand(new String[]{"settings", "put", "global", "multi_sim_data_call", Integer.toString(subscription)});
            invoked = true;
        } catch (Exception error) {
            if (!invoked) lastFailure = error;
        }

        if (!invoked) {
            String detail = lastFailure == null ? "unconfirmed" : rootCauseSummary(lastFailure);
            throw new IOException("Mobile data SIM was not changed (" + detail + ")", lastFailure);
        }

        waitForDefaultDataSub(subscription);

        // Keep mobile data ON if it was ON before switching SIM
        if (dataWasEnabled) {
            try { runCommand(new String[]{"svc", "data", "enable"}); } catch (Exception ignored) { }
            try { runCommand(new String[]{"settings", "put", "global", "mobile_data", "1"}); } catch (Exception ignored) { }
            try { runCommand(new String[]{"settings", "put", "global", "mobile_data" + subscription, "1"}); } catch (Exception ignored) { }
            try {
                android.telephony.TelephonyManager tm = shellTelephony(subscription);
                if (Build.VERSION.SDK_INT >= 31) {
                    tm.setDataEnabledForReason(android.telephony.TelephonyManager.DATA_ENABLED_REASON_USER, true);
                } else {
                    tm.getClass().getMethod("setDataEnabled", boolean.class).invoke(tm, true);
                }
            } catch (Exception ignored) { }
        }
        return "ok";
    }

    private static boolean waitForDefaultDataSub(int subscription) throws InterruptedException {
        for (int attempt = 0; attempt < 10; attempt++) {
            if (android.telephony.SubscriptionManager.getDefaultDataSubscriptionId() == subscription) return true;
            Thread.sleep(250);
        }
        return android.telephony.SubscriptionManager.getDefaultDataSubscriptionId() == subscription;
    }

    private String apn(int subscription, String value) throws Exception {
        verifyIdentity();
        networkDiagnostic("apn", value == null ? "invalid_request" : ":list".equals(value) ? "list_begin" : value.isEmpty() ? "active_begin" : "update_begin", null);
        shellTelephony(subscription);
        if (":list".equals(value)) return listApns(subscription);
        JSONObject profile;
        try { profile = new JSONObject(value); }
        catch (Exception legacy) { profile = new JSONObject().put("name", value).put("apn", value); }
        String apnValue = profile.optString("apn", "").trim();
        if (apnValue.isEmpty() || apnValue.length() > 256) throw new IllegalArgumentException("APN value is empty or too long");
        String id = profile.optString("id", "");
        String base = "content://telephony/carriers";
        String row;
        if (!id.isEmpty() && id.matches("[0-9]+")) {
            row = id;
            String existing = runCommand(new String[]{"content", "query", "--uri", base + "/" + row,
                    "--projection", "_id:apn"});
            if (!row.equals(carrierField(existing, "_id"))) throw new IOException("Selected APN profile was not found");
            String[] fields = {"name", "apn", "proxy", "port", "user", "password", "server", "mmsc",
                    "mmsproxy", "mmsport", "mcc", "mnc", "numeric", "authtype", "type", "protocol",
                    "roaming_protocol", "carrier_enabled", "bearer", "mvno_type", "mvno_match_data"};
            ArrayList<String> command = new ArrayList<>(List.of("content", "update", "--uri", base + "/" + row, "--bind", "edited:i:1"));
            for (String field : fields) if (profile.has(field)) {
                String raw = profile.optString(field, "");
                if ("carrier_enabled".equals(field)) raw = profile.optBoolean(field, true) ? "1" : "0";
                if ("authtype".equals(field) && profile.optInt(field, -1) < 0) continue;
                String bindType = "authtype".equals(field) || "carrier_enabled".equals(field) ? "i" : "s";
                command.add("--bind"); command.add(field + ":" + bindType + ":" + raw);
            }
            runCommand(command.toArray(new String[0]));
            String persisted = runCommand(new String[]{"content", "query", "--uri", base + "/" + row,
                    "--projection", String.join(":", fields)});
            for (String field : fields) {
                if (!profile.has(field)) continue;
                String expected = profile.optString(field, "").trim();
                String actual = carrierField(persisted, field);
                if ("authtype".equals(field) && profile.optInt(field, -1) < 0) continue;
                if ("carrier_enabled".equals(field)) {
                    if ("1".equals(actual) || "true".equalsIgnoreCase(actual)) actual = "true";
                    else if ("0".equals(actual) || "false".equalsIgnoreCase(actual)) actual = "false";
                } else if ("NULL".equals(actual)) actual = "";
                if (!expected.equals(actual)) throw new IOException("Android did not save APN field: " + field);
            }
        } else {
            String mcc = profile.optString("mcc", "");
            String mnc = profile.optString("mnc", "");
            String numeric = profile.optString("numeric", "");
            if (mcc.isEmpty() || mnc.isEmpty()) {
                String operator = shellTelephony(subscription).getSimOperator();
                if (operator != null && operator.matches("[0-9]{5,6}")) {
                    mcc = operator.substring(0, 3); mnc = operator.substring(3);
                }
            }
            if (numeric.isEmpty() && !mcc.isEmpty() && !mnc.isEmpty()) numeric = mcc + mnc;
            ArrayList<String> command = new ArrayList<>(List.of("content", "insert", "--uri", base, "--bind", "edited:i:1"));
            String[] fields = {"name", "apn", "proxy", "port", "user", "password", "server", "mmsc",
                    "mmsproxy", "mmsport", "mcc", "mnc", "numeric", "authtype", "type", "protocol",
                    "roaming_protocol", "carrier_enabled", "bearer", "mvno_type", "mvno_match_data"};
            for (String field : fields) {
                String raw = "mcc".equals(field) ? mcc : "mnc".equals(field) ? mnc
                        : "numeric".equals(field) ? numeric : profile.optString(field, "");
                if ("authtype".equals(field) || "carrier_enabled".equals(field)) {
                    int number = "carrier_enabled".equals(field) ? (profile.optBoolean(field, true) ? 1 : 0) : profile.optInt(field, -1);
                    if (number >= 0) { command.add("--bind"); command.add(field + ":i:" + number); }
                } else if (!raw.isEmpty()) { command.add("--bind"); command.add(field + ":s:" + raw); }
            }
            if (!numeric.matches("[0-9]{5,6}")) throw new IOException("Enter valid MCC and MNC for this APN profile");
            runCommand(command.toArray(new String[0]));
            String rows = runCommand(new String[]{"content", "query", "--uri", base,
                    "--projection", "_id:apn", "--where", "numeric='" + numeric + "' AND apn='" + apnValue.replace("'", "''") + "'"});
            row = carrierField(rows, "_id");
            if (row.isEmpty()) throw new IOException("Android did not create the APN profile");
        }
        String preferredURI = base + "/preferapn/subId/" + subscription;
        runCommand(new String[]{"content", "insert", "--uri", preferredURI, "--bind", "apn_id:i:" + row});
        String updated = runCommand(new String[]{"content", "query", "--uri", preferredURI, "--projection", "_id:apn"});
        if (!row.equals(carrierField(updated, "_id")) || !apnValue.equals(carrierField(updated, "apn")))
            throw new IOException("APN profile saved, but Android did not select it for this SIM");
        return apnValue;
    }

    private static final String[] APN_COLUMNS = {
            "_id", "name", "apn", "proxy", "port", "user", "password", "server", "mmsc",
            "mmsproxy", "mmsport", "mcc", "mnc", "numeric", "authtype", "type", "protocol",
            "roaming_protocol", "carrier_enabled", "bearer", "mvno_type", "mvno_match_data"
    };

    private String queryPreferredApnInProcess(int subscription) {
        try {
            android.content.ContentResolver resolver = shellContext().getContentResolver();
            Uri uri = Uri.parse("content://telephony/carriers/preferapn/subId/" + subscription);
            try (android.database.Cursor cursor = resolver.query(uri, new String[]{"_id", "apn"}, null, null, null)) {
                if (cursor == null) return null;
                if (cursor.moveToFirst()) {
                    int idx = cursor.getColumnIndex("apn");
                    String val = idx >= 0 ? cursor.getString(idx) : "";
                    return val == null ? "" : val.trim();
                }
                return "";
            }
        } catch (Exception ignored) {
            return null;
        }
    }

    private List<JSONObject> queryApnEntriesInProcess(Uri uri, String selection) {
        try {
            android.content.ContentResolver resolver = shellContext().getContentResolver();
            try (android.database.Cursor cursor = resolver.query(uri, APN_COLUMNS, selection, null, null)) {
                if (cursor == null) return null;
                List<JSONObject> list = new ArrayList<>();
                while (cursor.moveToNext()) {
                    JSONObject item = apnJSONObjectFromCursor(cursor);
                    if (!item.optString("apn", "").isEmpty()) {
                        list.add(item);
                    }
                }
                return list;
            }
        } catch (Exception ignored) {
            return null;
        }
    }

    private static final String[] APN_WIRE_FIELDS = {
            "name", "apn", "proxy", "port", "user", "password", "mmsc", "type", "protocol"
    };
    private static final int MAX_APN_LIST_DETAIL_BYTES = 2_600;

    private static JSONObject apnJSONObjectFromCursor(android.database.Cursor cursor) throws Exception {
        JSONObject value = new JSONObject();
        int idIdx = cursor.getColumnIndex("_id");
        String idStr = idIdx >= 0 ? cursor.getString(idIdx) : "";
        value.put("id", idStr == null ? "" : idStr.trim());
        for (String field : APN_WIRE_FIELDS) {
            int idx = cursor.getColumnIndex(field);
            String raw = idx >= 0 ? cursor.getString(idx) : "";
            String entry = (raw == null || "NULL".equals(raw.trim())) ? "" : raw.trim();
            if (!entry.isEmpty() || "apn".equals(field)) {
                value.put(field, entry);
            }
        }
        return value;
    }

    private static int apnEntryPriority(JSONObject obj, String activeApn) {
        String apnName = obj.optString("apn", "");
        if (!activeApn.isEmpty() && activeApn.equalsIgnoreCase(apnName)) return 0;
        String type = obj.optString("type", "").toLowerCase(java.util.Locale.ROOT);
        if (type.isEmpty() || type.contains("default") || type.equals("*")) return 1;
        if (type.contains("mms") || type.contains("supl")) return 2;
        return 3;
    }

    private String listApns(int subscription) throws Exception {
        // Fast in-process ContentResolver path first (sub-20ms, works reliably even in Doze/screen-off).
        String active = queryPreferredApnInProcess(subscription);
        if (active == null) {
            try {
                String selected = runCommand(new String[]{"content", "query", "--uri",
                        "content://telephony/carriers/preferapn/subId/" + subscription, "--projection", "_id:apn"}, 3_500L);
                active = carrierField(selected, "apn");
            } catch (Exception unavailable) {
                networkDiagnostic("apn", "preferred_query_failed", unavailable);
                active = "";
            }
        }
        List<JSONObject> collected = new ArrayList<>();
        boolean found = false;

        List<JSONObject> directFiltered = queryApnEntriesInProcess(
                Uri.parse("content://telephony/carriers/sim_apn_list/filtered/subId/" + subscription), null);
        if (directFiltered != null && !directFiltered.isEmpty()) {
            collected.addAll(directFiltered);
            found = true;
        }
        if (!found) {
            String numeric = "";
            try {
                String op = shellTelephony(subscription).getSimOperator();
                if (op != null && op.matches("[0-9]{5,6}")) numeric = op;
            } catch (Exception ignored) { }
            if (!numeric.isEmpty()) {
                List<JSONObject> directAll = queryApnEntriesInProcess(
                        Uri.parse("content://telephony/carriers"), "numeric='" + numeric + "'");
                if (directAll != null && !directAll.isEmpty()) {
                    collected.addAll(directAll);
                    found = true;
                }
            }
        }
        if (!found) {
            List<JSONObject> directCurrent = queryApnEntriesInProcess(
                    Uri.parse("content://telephony/carriers/current"), null);
            if (directCurrent != null && !directCurrent.isEmpty()) {
                collected.addAll(directCurrent);
                found = true;
            }
        }
        if (active == null || active.isEmpty()) {
            try {
                List<JSONObject> prefFallback = queryApnEntriesInProcess(
                        Uri.parse("content://telephony/carriers/preferapn"), null);
                if (prefFallback != null && !prefFallback.isEmpty()) {
                    String candidate = prefFallback.get(0).optString("apn", "");
                    if (!candidate.isEmpty()) active = candidate;
                    if (!found) {
                        collected.addAll(prefFallback);
                        found = true;
                    }
                }
            } catch (Exception ignored) { }
        }

        // CLI fallback only if in-process ContentResolver returned nothing or was denied.
        if (!found) {
            String projection = "_id:" + String.join(":", APN_WIRE_FIELDS);
            try {
                String rows = runCommand(new String[]{"content", "query", "--uri",
                        "content://telephony/carriers/sim_apn_list/filtered/subId/" + subscription,
                        "--projection", projection}, 5_500L);
                for (String row : rows.split("\\r?\\n")) {
                    String apn = carrierField(row, "apn");
                    if (!apn.isEmpty()) {
                        collected.add(apnJSONObject(row));
                        found = true;
                    }
                }
            } catch (Exception unavailable) { networkDiagnostic("apn", "filtered_query_failed", unavailable); }
            if (!found) {
                String numeric = shellTelephony(subscription).getSimOperator();
                if (numeric == null || !numeric.matches("[0-9]{5,6}")) throw new IOException("SIM operator unavailable");
                String rows = runCommand(new String[]{"content", "query", "--uri", "content://telephony/carriers",
                        "--projection", projection, "--where", "numeric='" + numeric + "'"}, 5_500L);
                if (rows.contains("Exception") || rows.contains("Error")) throw new IOException("Android denied APN access");
                for (String row : rows.split("\\r?\\n")) {
                    String apn = carrierField(row, "apn");
                    if (!apn.isEmpty()) { collected.add(apnJSONObject(row)); }
                }
            }
        }

        final String activeApn = active == null ? "" : active;
        collected.sort((a, b) -> Integer.compare(apnEntryPriority(a, activeApn), apnEntryPriority(b, activeApn)));

        // Keep serialized payload strictly under BLE 4096-byte ControlEnvelope limit (including JSON escaping).
        var seenKeys = new java.util.HashSet<String>();
        var entries = new JSONArray();
        var profiles = new java.util.LinkedHashSet<String>();
        if (!activeApn.isEmpty()) profiles.add(activeApn);
        int estimatedBytes = 40 + activeApn.getBytes(StandardCharsets.UTF_8).length;
        for (JSONObject obj : collected) {
            String apnVal = obj.optString("apn", "");
            if (apnVal.isEmpty()) continue;
            String dedupKey = obj.optString("id", "") + "|" + apnVal + "|" + obj.optString("name", "");
            if (!seenKeys.add(dedupKey)) continue;
            int itemBytes = obj.toString().getBytes(StandardCharsets.UTF_8).length + 2;
            if (entries.length() > 0 && estimatedBytes + itemBytes > MAX_APN_LIST_DETAIL_BYTES) {
                break;
            }
            entries.put(obj);
            profiles.add(apnVal);
            estimatedBytes += itemBytes;
        }
        networkDiagnostic("apn", "list_verified_count_" + entries.length(), null);
        JSONObject envelope = new JSONObject().put("active", activeApn).put("entries", entries);
        if (entries.length() == 0 && !profiles.isEmpty()) {
            envelope.put("profiles", new JSONArray(profiles));
        }
        return envelope.toString();
    }

    private static String carrierField(String row, String key) {
        var match = java.util.regex.Pattern.compile("(?:^|\\s|,\\s*)" + key + "=(.*?)(?=,\\s*[a-zA-Z_]+=[^,\\r\\n]*|\\r?$)", java.util.regex.Pattern.MULTILINE).matcher(row);
        return match.find() && !"NULL".equals(match.group(1).trim()) ? match.group(1).trim() : "";
    }

    private static JSONObject apnJSONObject(String row) throws Exception {
        JSONObject value = new JSONObject();
        value.put("id", carrierField(row, "_id"));
        for (String field : APN_WIRE_FIELDS) {
            String entry = carrierField(row, field);
            if (!entry.isEmpty() || "apn".equals(field)) {
                value.put(field, entry);
            }
        }
        return value;
    }

    /** Diagnostic stages contain no APN names, carrier identifiers or command output. */
    private static void networkDiagnostic(String operation, String stage, Throwable error) {
        StringBuilder message = new StringBuilder("network operation=").append(operation)
                .append(" stage=").append(stage).append(" uid=").append(Process.myUid());
        for (int depth = 0; error != null && depth < 3; depth++, error = error.getCause()) {
            message.append(" cause_").append(depth).append('=').append(error.getClass().getSimpleName());
            if ("hotspot".equals(operation) && error instanceof SecurityException) {
                String detail = error.getMessage();
                if (detail != null) message.append(" permission=")
                        .append(detail.replaceAll("[^a-zA-Z0-9._ ]", " ").substring(0, Math.min(160, detail.length())));
            }
        }
        if (message.indexOf("cause_") >= 0) Log.e(TAG, message.toString());
        else Log.i(TAG, message.toString());
    }

    private String ensureDialerRole() throws Exception {
        verifyIdentity();
        if (packageName.isEmpty()) throw new IOException("application package unavailable");
        String holders = runCommand(PrivilegedBridgeProtocol.dialerRoleQueryCommand());
        if (!PrivilegedBridgeProtocol.isDialerRoleHolder(holders, packageName)) {
            runCommand(PrivilegedBridgeProtocol.dialerRoleGrantCommand(packageName));
            holders = runCommand(PrivilegedBridgeProtocol.dialerRoleQueryCommand());
        }
        if (!PrivilegedBridgeProtocol.isDialerRoleHolder(holders, packageName)) {
            throw new IOException("dialer role was not applied by the system");
        }
        return "dialer_role=granted verified=true";
    }

    private String runCommand(String[] command) throws Exception {
        long timeoutMs = (command.length > 0 && ("cmd".equals(command[0]) || "content".equals(command[0])))
                ? 6_000L : 3_000L;
        return runCommand(command, timeoutMs);
    }

    private String runCommand(String[] command, long timeoutMillis) throws Exception {
        long boundedMs = Math.max(500L, timeoutMillis);
        java.lang.Process process = new ProcessBuilder(command).redirectErrorStream(true).start();
        StringBuilder output = new StringBuilder();
        Thread readerThread = new Thread(() -> {
            try (BufferedReader reader = new BufferedReader(new InputStreamReader(
                    process.getInputStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = reader.readLine()) != null) {
                    synchronized (output) {
                        if (output.length() < 65_536) {
                            if (output.length() > 0) output.append('\n');
                            output.append(line);
                        }
                    }
                }
            } catch (IOException ignored) { }
        }, "itamas-cmd-read");
        readerThread.setDaemon(true);
        readerThread.start();
        boolean finished;
        try {
            finished = process.waitFor(boundedMs, TimeUnit.MILLISECONDS);
        } catch (InterruptedException interrupted) {
            process.destroyForcibly();
            Thread.currentThread().interrupt();
            throw new IOException("privileged command interrupted", interrupted);
        }
        if (!finished) {
            process.destroyForcibly();
            try { process.getInputStream().close(); } catch (IOException ignored) { }
            try { readerThread.join(250L); } catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }
            throw new IOException("privileged command timed out");
        }
        try { readerThread.join(500L); } catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }
        String result;
        synchronized (output) { result = output.toString(); }
        if (process.exitValue() != 0) throw new IOException("privileged command failed: " + result);
        return result;
    }

    private String status() {
        synchronized (lock) {
            return statusLocked();
        }
    }

    private String statusLocked() {
        return "uid=" + Process.myUid()
                + " service_revision=" + SERVICE_REVISION
                + " standby_output=" + (standbyArmed ? "armed" : "off")
                + " pcm=" + (bridgeProcess != null && bridgeProcess.isAlive() ? "running" : "stopped")
                + " pcm_launches=" + bridgeLaunchCount
                + " pcm_last_exit=" + bridgeLastExit
                + " pcm_last_output=" + bridgeLastOutput
                + " local_output=" + (outputMute != null && outputMute.isVerifiedMinimum() ? "minimum"
                    : outputMute != null && outputMute.isVerifiedMuted() ? "muted" : "normal")
                + " output_policy=" + outputPolicyDiagnostic()
                + " " + pcmEvidence.snapshot();
    }

    private void verifyIdentity() {
        if (!PrivilegedBridgeProtocol.supportsUid(Process.myUid())) {
            throw new SecurityException("iTamas service is not shell/root uid");
        }
    }

    public void destroy() {
        shutdown();
        System.exit(0);
    }

    synchronized void shutdown() {
        synchronized (lock) {
            if (shuttingDown) return;
            shuttingDown = true;
            bridgeDesired = false;
            if (bridgeProcess != null) {
                bridgeProcess.destroy();
                try {
                    if (!bridgeProcess.waitFor(1, TimeUnit.SECONDS)) {
                        bridgeProcess.destroyForcibly();
                        bridgeProcess.waitFor(1, TimeUnit.SECONDS);
                    }
                } catch (InterruptedException error) { Thread.currentThread().interrupt(); }
            }
            bridgeProcess = null;
        }
        try { setLocalOutputMuted(false); }
        catch (Throwable error) { Log.w(TAG, ("restore output during destroy failed" + diagnosticStack(error)).replaceAll("[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", "[external text]")); }
        if (virtualHeadphoneActive) {
            try {
                AudioManager audio = shellAudioManager();
                audioOperations.run(() -> { setVirtualHeadphoneState(audio, false); return null; });
            } catch (Throwable ignored) { reservedAnswerOutput = false; virtualHeadphoneActive = false; }
        }
        if (micMutedByBridge) {
            try { setLocalMicMuted(false); }
            catch (Throwable ignored) { }
        }
        if (Build.VERSION.SDK_INT >= 33) {
            synchronized (audioLock) {
                standbyClosed(standbyClient);
                refreshStandbyLocked();
            }
        }
        audioOperations.close();
        synchronized (lock) {
            if (bridgeOwnership != null) {
                try { bridgeOwnership.close(); } catch (IOException ignored) {}
                bridgeOwnership = null;
            }
        }
    }

    private static String safeMessage(Throwable error) {
        String message = error.getMessage();
        return error.getClass().getSimpleName() + (message == null ? "" : ": " + message);
    }
    private static String diagnosticStack(Throwable error) {
        java.io.StringWriter output = new java.io.StringWriter();
        error.printStackTrace(new java.io.PrintWriter(output));
        return "\n" + output;
    }
}
