#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
base=../Android/app/src/main/java/com/itamas
cat > "$d/Build.java" <<'JAVA'
package android.os;
public class Build {
 public static String MANUFACTURER="maker", MODEL="model", HARDWARE="soc", FINGERPRINT="rom1";
 public static class VERSION { public static int SDK_INT=36; public static String INCREMENTAL="1"; }
}
JAVA
cat > "$d/Context.java" <<'JAVA'
package android.content;
public class Context {
 public static int MODE_PRIVATE=0;
 public SharedPreferences prefs=new SharedPreferences();
 public SharedPreferences getSharedPreferences(String k,int m){return prefs;}
}
JAVA
cat > "$d/SharedPreferences.java" <<'JAVA'
package android.content;
public class SharedPreferences {
 public java.util.Map<String,Integer> costs=new java.util.HashMap<>();
 String firmware=""; public int mask;
 public String getString(String k,String fallback){return firmware;}
 public int getInt(String k,int fallback){return k.equals("screening")?mask:costs.getOrDefault(k,fallback);}
 public SharedPreferences edit(){return this;}
 public SharedPreferences clear(){costs.clear();mask=0;firmware="";return this;}
 public SharedPreferences putString(String k,String v){firmware=v;return this;}
 public SharedPreferences putInt(String k,int v){if(k.equals("screening"))mask=v;else costs.put(k,v);return this;}
 public void apply(){}
}
JAVA
cat > "$d/AutoTest.java" <<'JAVA'
package com.itamas;
import android.content.Context;
import android.os.Build;
import com.itamas.voble.VoBLEPCMBridgeSession;
import java.io.*;
import java.net.*;
class RuntimeMode { static boolean isStandalone(Context c){return true;} }
class BridgeLog { static void info(String s){} }
public class AutoTest {
 static Context app=new Context();
 static PCMHealthEvidence health;
 static void start(String direction,int mode) {
   health=new PCMHealthEvidence();
   health.observe("{\"event\":\"audio_profile\",\"profile\":\"direct_pstn_redirection\",\"call_direction\":\""+direction+"\",\"audio_mode\":"+mode+"}");
   health.observe("{\"event\":\"client_ready\"}");
 }
 static void sample(int mode,int bytes,int peak)throws Exception{
   String signal=peak>3?"active":"quiet";
   health.observe("{\"event\":\"pcm_stats\",\"tx_progress\":\"advancing\",\"rx_signal\":\""+signal+"\",\"tx_signal\":\""+signal+"\",\"downlink_bytes\":"+bytes+",\"uplink_bytes\":"+bytes+",\"downlink_peak\":"+peak+",\"uplink_peak\":"+peak+"}");
   AutomaticCallRoute.learn(AudioWatchdogSnapshot.parse("muted=true volume=2 mode="+mode+" speaker=false pcm=true "+health.snapshot()));
 }
 static boolean screen(boolean incoming)throws Exception{return hello(incoming).startsWith("ITAMASS");}
 static String hello(boolean incoming)throws Exception{
   var out=new ByteArrayOutputStream();
   try(var session=VoBLEPCMBridgeSession.open(new InetSocketAddress("127.0.0.1",17580),addr->new VoBLEPCMBridgeSession.Duplex(){
     public InputStream input(){return new ByteArrayInputStream("ITAMASREADY".getBytes());}
     public OutputStream output(){return out;}
     public void close(){}
   },false,incoming)){return out.toString();}
 }
 public static void main(String[] args)throws Exception{
   AutomaticCallRoute.initialize(app);
   assert !screen(true) && !screen(false);
   start("in",4);sample(4,3200,0);sample(4,6400,0);assert !screen(true);
   sample(4,9600,110);sample(4,9600,110);assert !screen(true);
   sample(4,12000,110);sample(4,15000,110);assert screen(true) && !screen(false);
   VoBLEPCMBridgeSession.setAutomaticRoutes(0);AutomaticCallRoute.initialize(app);
   assert screen(true) && !screen(false);
   start("out",4);
   health.observe("{\"event\":\"handset_patch\",\"result\":\"mic\",\"audio_mode\":4}");
   sample(4,3200,80);sample(4,6400,90);assert !screen(false);
   start("out",4);sample(4,3200,80);sample(4,6400,90);assert screen(true) && screen(false);
   start("in",5);sample(5,3200,80);sample(5,6400,90);assert !screen(true) && screen(false);
   Build.FINGERPRINT="rom2";AutomaticCallRoute.initialize(app);
   assert !screen(true) && !screen(false);
   AutomaticCallRoute.watch("[c1]VoBLE");
   AutomaticCallRoute.receipt("other",55);
   String safe="muted=true volume=1 speaker=false pcm=true pcm_handset_patch=none_seen pcm_open_to_write_ms=40 ";
   AutomaticCallRoute.learn(AudioWatchdogSnapshot.parse(safe+"mode=5 pcm_auto_route=in5"));
   assert app.prefs.costs.isEmpty();
   AutomaticCallRoute.receipt("c1",70);
   AutomaticCallRoute.learn(AudioWatchdogSnapshot.parse(safe+"mode=5 pcm_auto_route=in5"));
   assert app.prefs.costs.get("start.in5")==110;
   AutomaticCallRoute.watch("[c2]VoBLE");
   AutomaticCallRoute.receipt("c2",400);
   AutomaticCallRoute.learn(AudioWatchdogSnapshot.parse(safe+"mode=4 pcm_auto_route=in4"));
   assert !screen(true);
   AutomaticCallRoute.watch("[c3]VoBLE");
   AutomaticCallRoute.receipt("c3",30);
   AutomaticCallRoute.learn(AudioWatchdogSnapshot.parse(safe.replace("none_seen","mic")+"mode=4 pcm_auto_route=out4"));
   assert !app.prefs.costs.containsKey("start.out4");
   AutomaticCallRoute.watch("[c4]VoBLE");
   start("in",5);
   health.observe("{\"event\":\"handset_fault\",\"audio_mode\":5}");
   assert health.snapshot().contains("pcm_failed_route=in5");
   sample(5,3200,80);sample(5,6400,80);
   assert app.prefs.costs.get("start.in5")==0;
   health.observe("{\"event\":\"handset_patch\",\"result\":\"none_seen\",\"audio_mode\":4}");
   sample(4,9600,80);sample(4,12800,90);
   assert screen(true) && !screen(false);
   health.observe("{\"event\":\"handset_fault\",\"audio_mode\":4}");
   assert health.snapshot().contains("pcm_failed_route=both");
   health.observe("{\"event\":\"audio_initializing\"}");
   assert health.snapshot().contains("pcm_failed_route=none");
   assert AutomaticCallRoute.saveTest(6,2);
   assert !AutomaticCallRoute.saveTest(4,1);
   VoBLEPCMBridgeSession.setAutomaticRoutes(0);AutomaticCallRoute.initialize(app);
   assert hello(true).equals("ITAMASJI01\n") && hello(false).equals("ITAMASJO01\n");
   AutomaticCallRoute.testing(true);
   start("out",4);sample(4,3200,80);sample(4,6400,90);
   assert AutomaticCallRoute.selected()==6;
   AutomaticCallRoute.testing(false);
   AutomaticCallRoute.forgetTest();
   assert !screen(false) && AutomaticCallRoute.selected()==0;
   assert AutomaticCallRoute.saveTest(4,1) && screen(true) && screen(false);
   Build.FINGERPRINT="rom3";AutomaticCallRoute.initialize(app);
   assert AutomaticCallRoute.selected()==0 && !screen(true);
   AutomaticCallRoute.observe(5,true,60); AutomaticCallRoute.observe(4,false,0); assert AutomaticCallRoute.priority(5)>AutomaticCallRoute.priority(4);
   assert !AutomaticCallRoute.saveTest(7,2);
   Build.MANUFACTURER="Samsung";AutomaticCallRoute.initialize(app);
   assert !screen(false) && AutomaticCallRoute.saveTest(7,2);
   assert hello(false).equals("ITAMASKO01\n") && hello(true).equals("ITAMASKI01\n");
   VoBLEPCMBridgeSession.setAutomaticRoutes(0);AutomaticCallRoute.initialize(app);
   assert hello(true).equals("ITAMASKI01\n");
   AutomaticCallRoute.forgetTest();assert hello(false).equals("ITAMASPCM1\n");
   assert AutomaticCallRoute.saveTest(8,2) && hello(true).equals("ITAMASFI01\n") && hello(false).equals("ITAMASFO01\n");
   assert AutomaticCallRoute.saveTest(9,2) && hello(true).equals("ITAMASMI01\n") && hello(false).equals("ITAMASMO01\n");
   assert AutomaticCallRoute.saveTest(10,2) && hello(true).equals("ITAMASRI01\n") && hello(false).equals("ITAMASRO01\n");
   assert AutomaticCallRoute.saveTest(11,2) && hello(true).equals("ITAMASDI01\n") && hello(false).equals("ITAMASDO01\n");
   AutomaticCallRoute.forgetTest();assert hello(false).equals("ITAMASPCM1\n");
   AutomaticCallRoute.observe(5,true,55); AutomaticCallRoute.recordVerified(5,55);
   AutomaticCallRoute.observe(4,true,95); AutomaticCallRoute.recordVerified(4,95);
   assert AutomaticCallRoute.verifiedModes().length==2 && AutomaticCallRoute.verifiedModes()[0]==5;
   assert AutomaticCallRoute.selectManual(4) && AutomaticCallRoute.isManualSelection() && AutomaticCallRoute.selected()==4 && screen(true);
   assert AutomaticCallRoute.selectSmartAuto() && !AutomaticCallRoute.isManualSelection() && AutomaticCallRoute.selected()==5 && !screen(true);
   start("in",5); health.observe("{\"event\":\"handset_fault\",\"audio_mode\":5}");
   sample(5,3200,80);
   assert AutomaticCallRoute.selected()==4 && screen(true) && AutomaticCallRoute.isVerified(4);
   AutomaticCallRoute.forgetTest(); assert AutomaticCallRoute.verifiedModes().length==0 && !AutomaticCallRoute.isManualSelection();
   assert AutomaticCallRoute.selectManual(10) && AutomaticCallRoute.isManualSelection() && AutomaticCallRoute.selected()==10 && hello(true).equals("ITAMASRI01\n") && hello(false).equals("ITAMASRO01\n");
   assert AutomaticCallRoute.selectManual(11) && hello(true).equals("ITAMASDI01\n") && hello(false).equals("ITAMASDO01\n");
   assert AutomaticCallRoute.selectSmartAuto() && !AutomaticCallRoute.isManualSelection() && AutomaticCallRoute.selected()==0 && hello(false).equals("ITAMASPCM1\n");
   System.out.println("PASS verified pool, manual selection, smart auto switching and reset");
   System.out.println("PASS isolated Samsung selection, persistence, reset");
   System.out.println("PASS injection routing, proof priority, restore, reset, isolation");
   System.out.println("PASS fault invalidation, recovery learning, two failed modes and reset");
   System.out.println("PASS timing, call binding, latency preference and isolation");
   System.out.println("PASS initial mode, silent/stalled samples, persistence, conflicting patch, direction, relearning and ROM change");
 }
}
JAVA
javac -d "$d" "$d"/*.java "$base/AutomaticCallRoute.java" "$base/PCMHealthEvidence.java" "$base/AudioWatchdogSnapshot.java" "$base/voble/VoBLEPCMBridgeSession.java"
java -ea -cp "$d" com.itamas.AutoTest
