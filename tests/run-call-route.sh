#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cat > "$out/Build.java" <<'JAVA'
package android.os;
public class Build { public static class VERSION { public static int SDK_INT = Integer.getInteger("sdk"); } }
JAVA
cat > "$out/AudioDeviceInfo.java" <<'JAVA'
package android.media;
public record AudioDeviceInfo(int getType) {
 public static final int TYPE_BUILTIN_MIC=15, TYPE_BUILTIN_EARPIECE=1,
 TYPE_BUILTIN_SPEAKER=2, TYPE_BUILTIN_SPEAKER_SAFE=24, TYPE_TELEPHONY=18;
}
JAVA
cat > "$out/AudioRouting.java" <<'JAVA'
package android.media;
import java.util.List;
public interface AudioRouting {
 AudioDeviceInfo getRoutedDevice();
 List<AudioDeviceInfo> getRoutedDevices();
}
JAVA
cat > "$out/RouteTest.java" <<'JAVA'
package com.itamas.bridge;
import android.media.*;
import java.util.List;
import java.io.IOException;
public class RouteTest {
 record Route(AudioDeviceInfo getRoutedDevice,List<AudioDeviceInfo> getRoutedDevices) implements AudioRouting {}
 static void check(AudioRouting route, boolean capture, boolean blocked) throws Exception {
   boolean rejected=false;
   try { if(capture) CallRouteGuard.checkCapture(route); else CallRouteGuard.checkPlayback(route); }
   catch(IOException e) { rejected=true; }
   if(rejected!=blocked) throw new AssertionError(route);
 }
 public static void main(String[] args) throws Exception {
   int api=android.os.Build.VERSION.SDK_INT;
   var tx=new AudioDeviceInfo(18);
   var mic=new AudioDeviceInfo(15);
   check(new Route(null,List.of()),true,false);
   check(new Route(tx,List.of(tx)),false,false);
   check(new Route(mic,List.of()),true,true);
   check(new Route(tx,List.of(tx,mic)),true,api>=36);
   for(int type:new int[]{1,2,24}) {
     var speaker=new AudioDeviceInfo(type);
     check(new Route(speaker,List.of()),false,true);
     check(new Route(tx,List.of(tx,speaker)),false,api>=36);
   }
   System.out.println("PASS simulated routes API "+api);
 }
}
JAVA
javac -source 17 -target 17 -d "$out" "$out"/*.java ../Android/app/src/main/java/com/itamas/bridge/CallRouteGuard.java
for api in 29 33 35 36; do java -Dsdk=$api -cp "$out" com.itamas.bridge.RouteTest; done
