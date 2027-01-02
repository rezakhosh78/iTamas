package com.itamas;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.telecom.PhoneAccountHandle;
import android.telecom.PhoneAccount;
import android.telecom.TelecomManager;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyManager;
import java.util.ArrayList;
import java.util.List;

/** App-local outgoing account preference; never changes the system default. */
public final class DefaultCallAccount {
    public record Account(String key, String label, String number, PhoneAccountHandle handle,
                          int slotIndex, int subscriptionId, String carrierName,
                          boolean embedded, boolean defaultVoice, boolean defaultSms) {
        public Account(String key, String label, String number, PhoneAccountHandle handle) {
            this(key, label, number, handle, -1, -1, "", false, false, false);
        }
    }
    public record Snapshot(List<Account> accounts, String error) {}
    interface SubscriptionResolver { int resolve(String accountKey); }
    private static volatile SubscriptionResolver subscriptionResolver;
    static void setSubscriptionResolver(SubscriptionResolver resolver) { subscriptionResolver = resolver; }
    private static final String SYSTEM = "Follow System Default";
    private static final java.util.concurrent.ConcurrentHashMap<Integer, String> LAST_GOOD_CARRIER_NAMES =
            new java.util.concurrent.ConcurrentHashMap<>();
    private DefaultCallAccount() {}

    public static boolean isTransientNoServiceText(String text) {
        if (text == null) return true;
        String trimmed = text.trim();
        if (trimmed.isEmpty()) return true;
        String lower = trimmed.toLowerCase(java.util.Locale.ROOT);
        return lower.equals("no service")
                || lower.contains("no service")
                || lower.contains("emergency calls only")
                || lower.equals("emergency only")
                || lower.contains("out of service")
                || lower.equals("searching")
                || lower.contains("searching for service")
                || lower.contains("بدون سرویس")
                || lower.contains("فقط تماس اضطراری");
    }

    public static String cleanCarrierName(Context context, SubscriptionInfo info, int subId, String fallbackLabel) {
        String candidate = (info != null && info.getCarrierName() != null) ? info.getCarrierName().toString().trim() : "";
        if (!isTransientNoServiceText(candidate)) {
            if (subId >= 0) LAST_GOOD_CARRIER_NAMES.put(subId, candidate);
            return candidate;
        }
        String displayName = (info != null && info.getDisplayName() != null) ? info.getDisplayName().toString().trim() : "";
        if (!isTransientNoServiceText(displayName)) {
            if (subId >= 0) LAST_GOOD_CARRIER_NAMES.put(subId, displayName);
            return displayName;
        }
        if (context != null && subId >= 0) {
            try {
                TelephonyManager tm = context.getSystemService(TelephonyManager.class);
                if (tm != null) {
                    TelephonyManager scoped = tm.createForSubscriptionId(subId);
                    if (scoped != null) {
                        String simOp = scoped.getSimOperatorName();
                        if (!isTransientNoServiceText(simOp)) {
                            String trimmed = simOp.trim();
                            LAST_GOOD_CARRIER_NAMES.put(subId, trimmed);
                            return trimmed;
                        }
                    }
                }
            } catch (Throwable ignored) { }
        }
        if (subId >= 0) {
            String cached = LAST_GOOD_CARRIER_NAMES.get(subId);
            if (!isTransientNoServiceText(cached)) return cached;
        }
        if (!isTransientNoServiceText(fallbackLabel)) return fallbackLabel.trim();
        return "";
    }

    private static SharedPreferences preferences(Context context) {
        return context.getSharedPreferences("default_call_account", Context.MODE_PRIVATE);
    }

    public static Snapshot snapshot(Context context) {
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                != PackageManager.PERMISSION_GRANTED) {
            return new Snapshot(List.of(), "Please select the call card after authorization.");
        }
        try {
            TelecomManager telecom = context.getSystemService(TelecomManager.class);
            if (telecom == null) return new Snapshot(List.of(), "System phone service not available");
            List<Account> accounts = new ArrayList<>();
            for (PhoneAccountHandle handle : telecom.getCallCapablePhoneAccounts()) {
                PhoneAccount account = telecom.getPhoneAccount(handle);
                if (account == null || !account.hasCapabilities(PhoneAccount.CAPABILITY_SIM_SUBSCRIPTION)) continue;
                String label = account.getLabel() == null ? "Cellular Calling Card" : account.getLabel().toString();
                String number = "";
                int slotIndex = -1;
                int subscriptionId = -1;
                String carrierName = "";
                boolean embedded = false;
                boolean defaultVoice = false;
                boolean defaultSms = false;
                String key = handle.getComponentName().flattenToString() + "\n"
                        + handle.getId() + "\n" + handle.getUserHandle();
                // Metadata is optional. Never infer subscription IDs from opaque Telecom IDs.
                try {
                    TelephonyManager telephony = context.getSystemService(TelephonyManager.class);
                    SubscriptionManager subscriptions = context.getSystemService(SubscriptionManager.class);
                    subscriptionId = subscriptionForAccount(telephony, handle);
                    SubscriptionResolver resolver = subscriptionResolver;
                    if (subscriptionId < 0 && resolver != null) subscriptionId = resolver.resolve(key);
                    if (subscriptions != null && subscriptionId >= 0) {
                        SubscriptionInfo info = subscriptions.getActiveSubscriptionInfo(subscriptionId);
                        if (info != null) {
                            slotIndex = info.getSimSlotIndex();
                            embedded = Build.VERSION.SDK_INT >= 28 && info.isEmbedded();
                            String cleanFallback = isTransientNoServiceText(label) ? "" : label;
                            carrierName = cleanCarrierName(context, info, subscriptionId, cleanFallback);
                            String slot = slotIndex >= 0 ? " " + (slotIndex + 1) : "";
                            String baseSlot = (embedded ? "eSIM" : "SIM") + slot;
                            String suffix = !carrierName.isEmpty() ? carrierName : cleanFallback;
                            label = suffix.isEmpty() || suffix.equalsIgnoreCase(baseSlot)
                                    ? baseSlot : (baseSlot + " · " + suffix);
                            defaultVoice = subscriptionId == SubscriptionManager.getDefaultVoiceSubscriptionId();
                            // Resolved by SimSlotJson (Android-only) without
                            // pulling SmsManager into the JVM core test classpath.
                            defaultSms = false;
                            if (context.checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS)
                                    == PackageManager.PERMISSION_GRANTED) {
                                number = Build.VERSION.SDK_INT >= 33
                                        ? subscriptions.getPhoneNumber(subscriptionId) : info.getNumber();
                            }
                        }
                    }
                } catch (RuntimeException ignored) {
                    // A missing number or OEM metadata restriction must not block an enabled account.
                }
                if (context.checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS)
                        == PackageManager.PERMISSION_GRANTED && (number == null || number.trim().isEmpty())) {
                    // Telecom can expose this exact SIM's number even when the OEM
                    // subscription service is unavailable. Never infer a subscription
                    // from the opaque handle, slot order or another card's number.
                    number = accountNumber(account);
                    if (number.isEmpty()) number = scopedNumber(context, subscriptionId);
                }
                accounts.add(new Account(key, label, number == null ? "" : number, handle,
                        slotIndex, subscriptionId, carrierName, embedded, defaultVoice, defaultSms));
            }
            return new Snapshot(List.copyOf(accounts), "");
        } catch (RuntimeException error) {
            return new Snapshot(List.of(), "Can’t read call card, check phone status permissions and system settings");
        }
    }

    private static int subscriptionForAccount(TelephonyManager telephony, PhoneAccountHandle handle) {
        if (telephony == null) return -1;
        if (Build.VERSION.SDK_INT >= 30) {
            try {
                int id = telephony.getSubscriptionId(handle);
                if (id >= 0) return id;
            } catch (RuntimeException ignored) {
                // Some OEMs fail the direct lookup while exact-account scoping works.
            }
        }
        try {
            TelephonyManager scoped = telephony.createForPhoneAccountHandle(handle);
            if (scoped == null) return -1;
            int id = Integer.parseInt(scoped.getNetworkSpecifier());
            return id >= 0 ? id : -1;
        } catch (RuntimeException ignored) { return -1; }
    }

    /** Never replace an explicit SMS SIM with a default or another enabled card. */
    static int smsSubscription(Snapshot snapshot, String key) {
        if (!snapshot.error().isEmpty()) throw new IllegalStateException(snapshot.error());
        for (Account account : snapshot.accounts()) {
            if (!key.equals(account.key())) continue;
            if (account.subscriptionId() < 0) {
                throw new IllegalStateException("The selected SIM still exists, but its SMS subscription is unavailable. Check phone permissions and SIM status, then try again.");
            }
            return account.subscriptionId();
        }
        throw new IllegalStateException("The selected SMS card slot is closed or removed, please refresh the card slot and reselect");
    }

    private static String accountNumber(PhoneAccount account) {
        try {
            String number = telephoneAddress(account.getSubscriptionAddress());
            return number.isEmpty() ? telephoneAddress(account.getAddress()) : number;
        } catch (RuntimeException ignored) { return ""; }
    }

    private static String telephoneAddress(android.net.Uri address) {
        if (address == null || !"tel".equalsIgnoreCase(address.getScheme())) return "";
        String value = address.getSchemeSpecificPart();
        return value == null ? "" : value.trim();
    }

    static String scopedNumber(Context context, int subscriptionId) {
        if (subscriptionId < 0 || context.checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS)
                != PackageManager.PERMISSION_GRANTED) return "";
        try {
            TelephonyManager manager = context.getSystemService(TelephonyManager.class);
            if (manager == null) return "";
            TelephonyManager scoped = manager.createForSubscriptionId(subscriptionId);
            String value = scoped == null ? null : scoped.getLine1Number();
            return value == null ? "" : value.trim();
        } catch (RuntimeException ignored) { return ""; }
    }

    public static int slotIndex(Context context, PhoneAccountHandle handle) {
        if (handle == null) return -1;
        Snapshot snapshot = snapshot(context);
        if (!snapshot.error().isEmpty()) return -1;
        for (Account account : snapshot.accounts()) {
            if (handle.equals(account.handle())) return account.slotIndex();
        }
        return -1;
    }

    public static String selectedKey(Context context) {
        return preferences(context).getString("key", "");
    }
    public static String selectedLabel(Context context) {
        return selectedKey(context).isEmpty() ? SYSTEM : preferences(context).getString("label", "Cellular Calling Card");
    }
    public static void select(Context context, Account account) {
        preferences(context).edit().putString("key", account.key()).putString("label", account.label()).apply();
    }
    public static void followSystem(Context context) {
        preferences(context).edit().putString("key", "").putString("label", SYSTEM).apply();
    }
    public static Bundle dialExtras(Context context) {
        return dialExtras(context, "");
    }

    /** Optional per-call override from the paired iPhone; empty keeps the app default. */
    // Validate the same opaque Telecom key without requesting phone numbers,
    // radio status, carrier labels or subscription metadata on the dial path.
    private static PhoneAccountHandle findDialAccount(TelecomManager telecom, String key) {
        for (PhoneAccountHandle handle : telecom.getCallCapablePhoneAccounts()) {
            String candidate = handle.getComponentName().flattenToString() + "\n"
                    + handle.getId() + "\n" + handle.getUserHandle();
            if (!key.equals(candidate)) continue;
            PhoneAccount account = telecom.getPhoneAccount(handle);
            if (account != null && account.hasCapabilities(PhoneAccount.CAPABILITY_SIM_SUBSCRIPTION))
                return handle;
        }
        return null;
    }

    public static PhoneAccountHandle resolveDefaultDialHandle(Context context) {
        try {
            TelecomManager telecom = context.getSystemService(TelecomManager.class);
            if (telecom == null) return null;
            String key = selectedKey(context);
            if (!key.isEmpty()) {
                PhoneAccountHandle chosen = findDialAccount(telecom, key);
                if (chosen != null) return chosen;
            }
            PhoneAccountHandle sysDefault = telecom.getDefaultOutgoingPhoneAccount("tel");
            if (sysDefault != null) return sysDefault;
            List<PhoneAccountHandle> capable = telecom.getCallCapablePhoneAccounts();
            if (capable != null && !capable.isEmpty()) return capable.get(0);
        } catch (RuntimeException ignored) { }
        return null;
    }

    public static PhoneAccountHandle resolveHandleForSubscription(Context context, int subscription) {
        try {
            if (subscription >= 0) {
                Snapshot snap = snapshot(context);
                for (Account account : snap.accounts()) {
                    if (account.subscriptionId() == subscription) return account.handle();
                }
            }
        } catch (RuntimeException ignored) { }
        return resolveDefaultDialHandle(context);
    }

    public static Bundle dialExtras(Context context, String overrideKey) {
        Bundle extras = new Bundle();
        String key = overrideKey == null ? "" : overrideKey.trim();
        if (key.isEmpty()) key = selectedKey(context);
        if (key.isEmpty()) {
            // Explicitly attach default outgoing PhoneAccountHandle on dual-SIM phones so
            // Android Telecom dials immediately instead of stalling in STATE_SELECT_PHONE_ACCOUNT!
            PhoneAccountHandle fallback = resolveDefaultDialHandle(context);
            if (fallback != null) {
                extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, fallback);
            }
            return extras;
        }
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED)
            throw new IllegalStateException("Please select the call card after authorization.");
        TelecomManager telecom = context.getSystemService(TelecomManager.class);
        if (telecom == null) throw new IllegalStateException("System phone service not available");
        PhoneAccountHandle chosen = findDialAccount(telecom, key);
        if (chosen != null) {
            extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, chosen);
            return extras;
        }
        throw new IllegalStateException("The selected call card is turned off or removed, reselect it on your iPhone");
    }


}
