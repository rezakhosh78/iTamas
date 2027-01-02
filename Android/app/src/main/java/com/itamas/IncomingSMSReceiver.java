package com.itamas;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.provider.Telephony;
import android.telephony.SmsMessage;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;

import org.json.JSONObject;

import java.time.Instant;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Receives carrier SMS without requiring the default-SMS-app role. */
public final class IncomingSMSReceiver extends BroadcastReceiver {
    private static final ExecutorService WORKER = Executors.newSingleThreadExecutor();

    private static String simSlot(Context context, Intent intent) {
        try {
            int subscriptionID = -1;
            if (Build.VERSION.SDK_INT >= 30) {
                subscriptionID = intent.getIntExtra(SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, -1);
            }
            if (subscriptionID < 0) subscriptionID = intent.getIntExtra("subscription", -1);
            if (subscriptionID < 0) subscriptionID = intent.getIntExtra("subscription_id", -1);
            if (subscriptionID < 0) subscriptionID = intent.getIntExtra("sub_id", -1);
            if (subscriptionID >= 0) {
                int slot = (android.os.Build.VERSION.SDK_INT < 29 ? Hanofer.slot(subscriptionID) : SubscriptionManager.getSlotIndex(subscriptionID));
                if (slot < 0) {
                    SubscriptionManager manager = context.getSystemService(SubscriptionManager.class);
                    if (manager != null) {
                        SubscriptionInfo info = manager.getActiveSubscriptionInfo(subscriptionID);
                        if (info != null) slot = info.getSimSlotIndex();
                    }
                }
                if (slot >= 0) return "SIM " + (slot + 1);
            }
            int directSlot = intent.getIntExtra("slot", -1);
            if (directSlot < 0) directSlot = intent.getIntExtra("slot_id", -1);
            if (directSlot < 0) directSlot = intent.getIntExtra("simSlot", -1);
            if (directSlot < 0) directSlot = intent.getIntExtra("phone", -1);
            return directSlot >= 0 && directSlot <= 3 ? "SIM " + (directSlot + 1) : "";
        } catch (RuntimeException ignored) {
            return "";
        }
    }

    @Override public void onReceive(Context context, Intent intent) {
        if (!Telephony.Sms.Intents.SMS_RECEIVED_ACTION.equals(intent.getAction())) return;
        long receivedAt = System.currentTimeMillis();
        PendingResult pending = goAsync();
        Context application = context.getApplicationContext();
        WORKER.execute(() -> {
            try {
                SmsMessage[] parts = Telephony.Sms.Intents.getMessagesFromIntent(intent);
                if (parts == null || parts.length == 0) return;
                StringBuilder content = new StringBuilder();
                String sender = parts[0].getOriginatingAddress();
                long timestamp = parts[0].getTimestampMillis();
                for (SmsMessage part : parts) {
                    if (part == null) continue;
                    content.append(part.getMessageBody() == null ? "" : part.getMessageBody());
                }
                if (content.length() == 0) return;
                long eventTimestamp = timestamp > 0 ? timestamp : System.currentTimeMillis();
                String id = SMSDeliveryIdentity.id(StandaloneAgentStore.currentE2EKey(application),
                        sender, content.toString(), eventTimestamp);
                JSONObject event = new JSONObject(WireJson.smsEvent(UUID.randomUUID().toString(),
                        id, sender == null ? "" : sender, content.toString(),
                        Instant.ofEpochMilli(receivedAt).toString(),
                        simSlot(application, intent)));
                StandaloneAgentGateway.get(application).sendSMSEvent(event.toString());
                BridgeLog.info("incoming_sms_queued delivery_id=" + DebugRedactor.safeIdentifier(id));
            } catch (Exception error) {
                BridgeLog.error("incoming_sms_queue_failed", error);
            } finally {
                pending.finish();
            }
        });
    }
}
