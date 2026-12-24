package com.itamas;

import android.Manifest;
import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.os.Build;
import android.provider.Telephony;
import android.telephony.SmsManager;
import android.telephony.SubscriptionManager;

import java.util.ArrayList;
import java.util.UUID;

/** Executes an Agent SMS command through the selected Android SIM, not Telecom. */
public final class SMSCommandExecutor {
    private static final long SENT_TIMEOUT_MS = 45_000L;
    private static final String SEGMENT_EXTRA = "segment";

    interface PrivilegedSender {
        String send(String destination, String body, int subscriptionId);
    }

    private static volatile PrivilegedSender privilegedSender;

    static void setPrivilegedSender(PrivilegedSender sender) {
        privilegedSender = sender;
    }

    private SMSCommandExecutor() {}

    static boolean supportsSystemSMS(Context context) {
        // The split messaging feature was introduced in API 33. Older phones
        // advertise the umbrella telephony feature even when SMS is supported.
        String feature = Build.VERSION.SDK_INT >= 33
                ? PackageManager.FEATURE_TELEPHONY_MESSAGING : PackageManager.FEATURE_TELEPHONY;
        return context.getPackageManager().hasSystemFeature(feature);
    }

    static AgentCommandDispatcher.Result execute(Context context, AgentCommand command) {
        String destination = SMSPayloadPolicy.normalizeDestination(command.number);
        if (destination.isEmpty() || !SMSPayloadPolicy.validBody(command.message)) {
            return AgentCommandDispatcher.Result.failure("Number or text message content is invalid");
        }
        if (context.checkSelfPermission(Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) {
            return AgentCommandDispatcher.Result.failure("iTamas Missing SMS permissions; Allow SMS in Android App permissions");
        }
        if (!supportsSystemSMS(context)) {
            return AgentCommandDispatcher.Result.failure("This device does not support system SMS sending");
        }

        try {
            int defaultSubscription = defaultSmsSubscription(context);
            int subscriptionID = defaultSubscription;
            if (!command.simAccount.isEmpty()) {
                int resolvedSub = resolveFlexibleSubscription(context, command.simAccount);
                if (resolvedSub != SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                    subscriptionID = resolvedSub;
                } else if (defaultSubscription != SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                    subscriptionID = defaultSubscription;
                } else {
                    try {
                        subscriptionID = DefaultCallAccount.smsSubscription(
                                DefaultCallAccount.snapshot(context), command.simAccount);
                    } catch (IllegalStateException error) {
                        return AgentCommandDispatcher.Result.failure(error.getMessage());
                    }
                }
            }

            if (subscriptionID == SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                subscriptionID = firstActiveSubscription(context);
            }
            if (subscriptionID == SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                return AgentCommandDispatcher.Result.failure("Please on Android SIM Select Default SMS in Card Settings SIM");
            }
            // Always send via the app's own confirmed SmsManager path first (waits for real modem RESULT_OK).
            // The privileged uid=2000 shell path does not receive sentIntent receipts and can be silently
            // dropped by Android 14-16 AppOps/carrier policies, so use it only as a fallback if system send throws.
            BridgeLog.info("sms_send_path=system_confirmed subscription=" + subscriptionID);
            SmsManager manager = managerForSubscription(context, subscriptionID);
            if (manager == null) {
                return AgentCommandDispatcher.Result.failure("System SMS service not available");
            }
            ArrayList<String> parts = manager.divideMessage(command.message);
            if (parts == null || parts.isEmpty()) {
                return AgentCommandDispatcher.Result.failure("Text message segmentation fails");
            }

            SMSConfirmation confirmation = new SMSConfirmation(parts.size());
            String attemptID = UUID.randomUUID().toString();
            String trace = attemptID.substring(0, 8);
            String action = context.getPackageName() + ".SMS_SENT." + attemptID;
            String defaultSmsPackage = Telephony.Sms.getDefaultSmsPackage(context);
            BridgeLog.info("sms_send_started trace=" + trace + " segments=" + parts.size()
                    + " subscription=" + subscriptionID
                    + " default_subscription=" + defaultSubscription
                    + " default_sms_package=" + (defaultSmsPackage == null ? "none" : defaultSmsPackage));
            BroadcastReceiver receiver = new BroadcastReceiver() {
                @Override public void onReceive(Context ignored, Intent intent) {
                    if (action.equals(intent.getAction())) {
                        int segment = intent.getIntExtra(SEGMENT_EXTRA, -1);
                        int resultCode = getResultCode();
                        int modemError = intent.getIntExtra("errorCode", -1);
                        confirmation.record(segment, resultCode);
                        BridgeLog.info("sms_send_callback trace=" + trace + " segment=" + segment
                                + " result=" + resultCode
                                + " result_text=" + SMSResultCode.describe(resultCode)
                                + " modem_error=" + modemError);
                    }
                }
            };
            IntentFilter filter = new IntentFilter(action);
            if (Build.VERSION.SDK_INT >= 33) {
                context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
            } else {
                context.registerReceiver(receiver, filter);
            }
            ArrayList<PendingIntent> sentIntents = new ArrayList<>(parts.size());
            try {
                for (int index = 0; index < parts.size(); index++) {
                    Intent sent = new Intent(action).setPackage(context.getPackageName())
                            .putExtra(SEGMENT_EXTRA, index);
                    sentIntents.add(PendingIntent.getBroadcast(context, index, sent,
                            PendingIntent.FLAG_ONE_SHOT | PendingIntent.FLAG_IMMUTABLE));
                }
                if (parts.size() == 1) {
                    manager.sendTextMessage(destination, null, parts.get(0), sentIntents.get(0), null);
                } else {
                    manager.sendMultipartTextMessage(destination, null, parts, sentIntents, null);
                }
                SMSConfirmation.Outcome outcome = confirmation.await(SENT_TIMEOUT_MS);
                if (!outcome.complete()) {
                    BridgeLog.info("sms_send_timeout trace=" + trace + " confirmed="
                            + outcome.confirmedSegments() + " total=" + parts.size());
                    return AgentCommandDispatcher.Result.failure("Wait for the system SMS to send back receipt timeout; please confirm if the SMS is sent, do not try again immediately");
                }
                if (!outcome.success()) {
                    int errorCode = outcome.errorCode();
                    BridgeLog.info("sms_send_rejected trace=" + trace + " result=" + errorCode
                            + " result_text=" + SMSResultCode.describe(errorCode));
                    String hint = SMSResultCode.isModemError(errorCode)
                            ? ";Please check the default SMS SIM and signal and allow Xiaomi SMS to send confirmation popup" : "";
                    return AgentCommandDispatcher.Result.failure(
                            "System SMS sending failed (" + SMSResultCode.describe(errorCode) + hint + ")");
                }
                BridgeLog.info("sms_send_confirmed trace=" + trace + " segments=" + parts.size());
                return AgentCommandDispatcher.Result.success(parts.size());
            } finally {
                for (PendingIntent intent : sentIntents) intent.cancel();
                context.unregisterReceiver(receiver);
            }
        } catch (InterruptedException error) {
            Thread.currentThread().interrupt();
            return AgentCommandDispatcher.Result.failure("Please check if the text message is sent, do not try again.");
        } catch (RuntimeException error) {
            BridgeLog.error("sms_send_system_failed", error);
            PrivilegedSender privileged = privilegedSender;
            if (privileged != null) {
                int fallbackSub = defaultSmsSubscription(context);
                if (fallbackSub == SubscriptionManager.INVALID_SUBSCRIPTION_ID) fallbackSub = firstActiveSubscription(context);
                String privRes = privileged.send(destination, command.message, fallbackSub);
                if (privRes != null && privRes.startsWith("ok:")) {
                    int segments = segments(privRes);
                    BridgeLog.info("sms_send_privileged_fallback_accepted segments=" + segments);
                    return AgentCommandDispatcher.Result.success(segments);
                }
            }
            return AgentCommandDispatcher.Result.failure("Android SMS sending failed:" + error.getClass().getSimpleName());
        }
    }

    /** Public bridge for the VoBLE gateway; returns "ok:<segments>" or "error:<message>". */
    public static String sendFromVoBLE(
            Context context, String requestId, String number, String message, String simAccount) {
        AgentCommandDispatcher.Result result = execute(context,
                new AgentCommand(requestId, "send_sms", "", number, message, simAccount));
        return result.success() ? "ok:" + result.segments() : "error:" + result.error();
    }

    private static int segments(String result) {
        try { return Math.max(1, Integer.parseInt(result.substring(3))); }
        catch (NumberFormatException ignored) { return 1; }
    }

    private static int resolveFlexibleSubscription(Context context, String rawKey) {
        if (rawKey == null || rawKey.trim().isEmpty()) return SubscriptionManager.INVALID_SUBSCRIPTION_ID;
        String key = rawKey.trim();
        try {
            int exact = DefaultCallAccount.smsSubscription(DefaultCallAccount.snapshot(context), key);
            if (exact >= 0) return exact;
        } catch (Exception ignored) { }
        // Accept sub:<id>, radio:<id>, or plain numeric subId
        String numericPart = key;
        if (numericPart.startsWith("sub:")) numericPart = numericPart.substring(4);
        else if (numericPart.startsWith("radio:")) numericPart = numericPart.substring(6);
        if (numericPart.matches("[0-9]{1,6}")) {
            try {
                int id = Integer.parseInt(numericPart);
                SubscriptionManager sm = context.getSystemService(SubscriptionManager.class);
                if (sm != null && sm.getActiveSubscriptionInfo(id) != null) return id;
            } catch (Exception ignored) { }
        }
        // Extract middle line from PhoneAccountHandle key ("component\n<id>\nUserHandle{0}")
        String[] lines = key.split("\r?\n");
        if (lines.length >= 2 && lines[1].trim().matches("[0-9]{1,6}")) {
            try {
                int id = Integer.parseInt(lines[1].trim());
                SubscriptionManager sm = context.getSystemService(SubscriptionManager.class);
                if (sm != null && sm.getActiveSubscriptionInfo(id) != null) return id;
            } catch (Exception ignored) { }
        }
        return SubscriptionManager.INVALID_SUBSCRIPTION_ID;
    }

    private static int firstActiveSubscription(Context context) {
        try {
            SubscriptionManager sm = context.getSystemService(SubscriptionManager.class);
            if (sm != null) {
                java.util.List<android.telephony.SubscriptionInfo> list = sm.getActiveSubscriptionInfoList();
                if (list != null && !list.isEmpty()) return list.get(0).getSubscriptionId();
            }
        } catch (Exception ignored) { }
        return SubscriptionManager.INVALID_SUBSCRIPTION_ID;
    }

    private static int defaultSmsSubscription(Context context) {
        try {
            int subscription = SubscriptionManager.getDefaultSmsSubscriptionId();
            if (subscription != SubscriptionManager.INVALID_SUBSCRIPTION_ID) return subscription;
        } catch (RuntimeException ignored) {
            // Fall through to SmsManager for vendors that do not expose the
            // SubscriptionManager default to non-default SMS apps.
        }
        return SmsManager.getDefaultSmsSubscriptionId();
    }

    static SmsManager managerForSubscription(Context context, int subscriptionID) {
        if (Build.VERSION.SDK_INT >= 31) {
            SmsManager service = context.getSystemService(SmsManager.class);
            if (service != null) return service.createForSubscriptionId(subscriptionID);
        }
        return SmsManager.getSmsManagerForSubscriptionId(subscriptionID);
    }
}
