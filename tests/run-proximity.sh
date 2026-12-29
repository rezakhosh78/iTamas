#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cat > "$d/PowerManager.java" <<'JAVA'
package android.os;
public class PowerManager {
    public static final int PROXIMITY_SCREEN_OFF_WAKE_LOCK = 32;
    public boolean supported = true, denied;
    public int acquisitions, releases;
    public boolean isWakeLockLevelSupported(int level) { assert level == 32; return supported; }
    public WakeLock newWakeLock(int type, String tag) { assert type == 32; return new WakeLock(); }
    public class WakeLock {
        boolean held;
        public void setReferenceCounted(boolean enabled) { assert !enabled; }
        public void acquire() {
            if (denied) throw new SecurityException();
            assert !held;
            acquisitions++;
            held = true;
        }
        public void release() { assert held; releases++; held = false; }
        public boolean isHeld() { return held; }
    }
}
JAVA
cat > "$d/ProximityTest.java" <<'JAVA'
package com.itamas;
import android.os.PowerManager;
public class ProximityTest {
    public static void main(String[] args) {
        CallProximity p = new CallProximity();
        PowerManager pm = new PowerManager();
        p.update(null,true,true);
        p.update(pm,false,true);
        p.update(pm,true,false);
        pm.supported=false;
        p.update(pm,true,true);
        pm.supported=true;
        pm.denied=true;
        p.update(pm,true,true);
        assert pm.acquisitions==0;
        pm.denied=false;
        for(int i=0;i<100;i++) p.update(pm,true,true);
        assert pm.acquisitions==1 && pm.releases==0;
        p.update(pm,true,false);
        assert pm.releases==1;
        p.update(pm,true,true);
        p.update(pm,false,true);
        assert pm.releases==2;
        p.update(pm,true,true);
        p.release(); p.release();
        assert pm.acquisitions==3 && pm.releases==3;
        System.out.println("PASS proximity ownership, duplicate events, route changes, teardown and unsupported hardware");
    }
}
JAVA
javac -d "$d" "$d"/*.java ../Android/app/src/main/java/com/itamas/CallProximity.java
java -ea -cp "$d" com.itamas.ProximityTest
