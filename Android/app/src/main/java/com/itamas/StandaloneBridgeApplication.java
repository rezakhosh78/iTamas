package com.itamas;

import android.app.Application;

/** Application entry point for the AVF-free APK variant. */
public final class StandaloneBridgeApplication extends Application {
    @Override public void onCreate() {
        super.onCreate();
        // Import display preferences once, without touching saved audio or ADB settings.
        String previous=String.join("", "air", "sim");
        var theme=getSharedPreferences("itamas_appearance",0);
        var oldTheme=getSharedPreferences(previous+"_appearance",0);
        if(!theme.contains("dark") && oldTheme.contains("dark"))
            theme.edit().putBoolean("dark",oldTheme.getBoolean("dark",false)).apply();
        var language=getSharedPreferences("itamas.language",0);
        var oldLanguage=getSharedPreferences(previous+".language",0);
        if(!language.contains("language") && oldLanguage.contains("language"))
            language.edit().putString("language",oldLanguage.getString("language","fa")).apply();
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
