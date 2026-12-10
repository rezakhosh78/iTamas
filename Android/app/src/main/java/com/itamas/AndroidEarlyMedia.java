package com.itamas;

import android.content.Context;

/** Transport-independent admission; the privileged bridge must prove capture capability. */
public final class AndroidEarlyMedia {
    static final EarlyMediaLeases LEASES = CallRepository.EARLY_MEDIA;
    public static boolean supported(Context context) {
        return RuntimeMode.isStandalone(context);
    }
}
