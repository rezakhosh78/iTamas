package com.itamas;

import android.app.Application;

/** Application entry point for the AVF-free APK variant. */
public final class StandaloneBridgeApplication extends Application {
    @Override public void onCreate() {
        super.onCreate();
        AppLocalization.initialize(this);
        BridgeLog.initialize(this);
        // Restore the persisted policy before any service can attempt Relay I/O.
        AndroidPureLocalModeStore.initializeEgress(this);
        CrashReportStore.clearIfDifferentVersion(getFilesDir(), AppInformation.version(this));
        CrashReporter.install(this);
        BridgeLog.info("standalone_application_started sdk=" + android.os.Build.VERSION.SDK_INT);
        AutomaticCallRoute.initialize(this);
        ItamasBridgeManager.initialize(this);
        StandaloneAgentService.start(this);
        com.itamas.voble.VoBLEGatewayService.start(this);
    }
}
