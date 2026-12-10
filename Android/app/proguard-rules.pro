# ==============================================================================
# iTamas Release Hardening & Aggressive R8 Obfuscation Rules
# Makes reverse-engineering and AI reconstruction of compiled APK bytecode
# substantially harder while keeping all runtime entry points 100% stable.
# ==============================================================================

# Aggressive repackaging, class merging & overload mangling
-optimizationpasses 5
-allowaccessmodification
-overloadaggressively
-repackageclasses 'o'
-flattenpackagehierarchy 'o'
-mergeinterfacesaggressively

# Strip source file names, line numbers, local variable names & debug attributes
-renamesourcefileattribute ''

# Strip verbose debug log calls in Release builds (removes reverse-engineering clues)
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
}

# Keep app_process entry points launched over Direct ADB
-keep public class com.itamas.DirectBridgeMain {
    public static void main(java.lang.String[]);
}
-keep public class com.airsim.bridge.PhoneAudioBridge {
    public static void main(java.lang.String[]);
}
-keep class com.airsim.bridge.** { *; }

# Keep privileged service and reflection-backed audio/SMS/telephony helpers
-keep class com.itamas.ItamasBridgeUserService { *; }
-keep class com.itamas.LocalOutputMuteController { *; }
-keep class com.itamas.LocalOutputMuteController$** { *; }
-keep class com.itamas.CallOutputPolicyMute { *; }
-keep class com.itamas.CallOutputPolicyMute$** { *; }
-keep class com.itamas.SystemCallOutputPolicy { *; }
-keep class com.itamas.PrivilegedSmsRuntime { *; }
-keep class com.itamas.RootBridgeTransport {
    static boolean sameToken(java.lang.String, java.lang.String);
}
-keep class com.itamas.voble.VoBLECredentialStore { *; }
-keep class io.github.muntashirakon.adb.PRNGFixes { *; }
-keep class io.github.muntashirakon.adb.PRNGFixes$** { *; }

# Keep BouncyCastle providers & TLS classes loaded dynamically by name
-keep class org.bouncycastle.jce.provider.** { *; }
-keep class org.bouncycastle.jcajce.provider.** { *; }
-keep class org.bouncycastle.tls.** { *; }
-keep class org.bouncycastle.crypto.** { *; }
-keep class org.bouncycastle.asn1.** { *; }
-keep class org.bouncycastle.util.** { *; }

# Suppress harmless missing-desktop-JDK warnings from BouncyCastle / libadb
-dontwarn org.bouncycastle.**
-dontwarn io.github.muntashirakon.adb.**
-dontwarn javax.naming.**
-dontwarn java.lang.management.**
-dontwarn sun.misc.**
