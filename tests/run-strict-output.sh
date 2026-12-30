#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cat >"$d/Build.java" <<'JAVA'
package android.os;
public class Build {
    public static String MANUFACTURER = "test";
    public static class VERSION {
        public static int SDK_INT = 35;
    }
}
JAVA
cat >"$d/Strict.java" <<'JAVA'
package com.itamas;
class Strict implements LocalOutputMuteController.Backend {
    boolean muted, deny, restoring, policy = true;
    int level = 5;
    String vhp = "skipped_pstn_redirect";
    public boolean isMuted() { return muted; }
    public int volume() { return level; }
    public int minimumVolume() { return 1; }
    public int maxVolume() { return 7; }
    public void setVolume(int v) { if (!deny) level = v; }
    public void setMuted(boolean v) { if (!deny) muted = v; }
    public boolean isOutputPolicyApplied() { return policy; }
    public String enableVirtualHeadphone() { return vhp; }
    public static void main(String[] args) throws Exception {
        // 1. Android 13+ iTell PSTN redirect: stream stays unmuted at vol=2, policy_zero verifies mute, full restore.
        android.os.Build.VERSION.SDK_INT = 35;
        var pstn = new Strict();
        pstn.muted = true;
        pstn.level = 5;
        var ctrl35 = new LocalOutputMuteController(pstn);
        ctrl35.setMuted(true);
        assert ctrl35.isVerifiedMuted();
        assert !pstn.muted && pstn.level == 2;
        pstn.restoring = true;
        ctrl35.setMuted(false);
        assert pstn.muted && pstn.level == 5;

        // 2. Legacy Android < 33 without virtual headphone: stream muted & volume=0, restored cleanly.
        android.os.Build.VERSION.SDK_INT = 31;
        for (boolean denied : new boolean[]{true, false}) {
            var legacy = new Strict();
            legacy.vhp = "err_unsupported";
            legacy.policy = false;
            legacy.deny = denied;
            legacy.level = 2;
            var ctrl31 = new LocalOutputMuteController(legacy);
            ctrl31.setMuted(true);
            assert ctrl31.isVerifiedMuted() == !denied;
            assert legacy.muted == !denied;
            legacy.restoring = true;
            ctrl31.setMuted(false);
            assert !legacy.muted && legacy.level == 2;
        }
        System.out.println("PASS iTell Android 13+ unmuted capture + policy_zero, legacy mute and restore after call");
    }
}
JAVA
javac -d "$d" "$d"/*.java ../Android/app/src/main/java/com/itamas/LocalOutputMuteController.java
java -ea -cp "$d" com.itamas.Strict
