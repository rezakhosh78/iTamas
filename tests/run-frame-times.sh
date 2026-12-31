#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
base=../Android/app/src/main/java/com/itamas/voble
cat > "$d/Process.java" <<'JAVA'
package android.os;
public class Process { public static final int THREAD_PRIORITY_URGENT_AUDIO=-19; public static void setThreadPriority(int n) {} }
JAVA
cat > "$d/BridgeLog.java" <<'JAVA'
package com.itamas;
public class BridgeLog { public static void info(String s) {} }
JAVA
cat > "$d/FrameTest.java" <<'JAVA'
package com.itamas.voble;
public class FrameTest {
    public static void main(String[] args) {
        FrameTimes t=new FrameTimes();
        assert t.age(0,0)<0;
        t.record(0,100);
        assert t.age(0,130000100)==130;
        t.record(256,200);
        assert t.age(0,250)<0 && t.age(256,199)<0;
        assert t.age(256,6000000000L)<0;
        t.record(0xffffffffL,100);
        assert t.age(0xffffffffL,2000100)==2 && t.age(-1,2000100)<0;
        t.clear();
        assert t.age(256,250)<0;
        System.out.println("PASS matched sequence, overwrite, expiry, wrap, call reset");
    }
}
JAVA
javac -d "$d" "$d"/*.java "$base/../LineTrial.java" "$base/../LineSignal.java" "$base/VoBLEMediaSession.java" "$base/FrameTimes.java" "$base/VoBLEProtocol.java" "$base/VoBLEPCMBridgeSession.java" "$base/VoBLEAudioQueue.java"
java -ea -cp "$d" com.itamas.voble.FrameTest
