package com.itamas;

import android.content.Context;

/** Direct local ADB audio bridge mode. */
final class PrivilegeChannelPreference {
    enum Channel { ADB }

    private static final String FILE = "privilege_channel";
    private static final String KEY = "channel";

    private PrivilegeChannelPreference() {}

    static Channel get(Context context) {
        return Channel.ADB;
    }

    static void set(Context context, Channel channel) {
        context.getApplicationContext()
                .getSharedPreferences(FILE, Context.MODE_PRIVATE)
                .edit().putString(KEY, Channel.ADB.name()).apply();
    }

    static String label(Channel channel) {
        return "Direct connection";
    }
}
