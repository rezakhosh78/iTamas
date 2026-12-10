package com.itamas;

import android.app.Activity;

import java.util.function.BooleanSupplier;

/**
 * Store-managed update stub for Myket release (updates are delivered directly through Myket,
 * with zero third-party store SDKs and zero external APK download prompts).
 */
final class AppUpdatePresenter {
    static boolean configured() { return false; }

    AppUpdatePresenter(Activity activity, BooleanSupplier idle) {}

    String status() { return "Myket"; }

    boolean showStartupNotes(Runnable after) { return false; }

    void foreground() {}

    void check(boolean manual) {}

    void pause() {}

    void destroy() {}
}
