#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
base=../Android/app/src/main/java/com
# Minimal device/mix mocks for the read-only AudioManager patch API.
cat > "$d/AudioManager.java" <<'JAVA'
package android.media;
import java.util.ArrayList;
public class AudioManager {
 public static int status;
 public static ArrayList<AudioPatch> patches=new ArrayList<>();
 public static int listAudioPatches(ArrayList<AudioPatch> out){ out.addAll(patches); return status; }
}
JAVA
cat > "$d/AudioDevicePort.java" <<'JAVA'
package android.media;
public record AudioDevicePort(int type){}
JAVA
cat > "$d/AudioPortConfig.java" <<'JAVA'
package android.media;
public record AudioPortConfig(Object port){}
JAVA
cat > "$d/AudioPatch.java" <<'JAVA'
package android.media;
public record AudioPatch(AudioPortConfig[] sources, AudioPortConfig[] sinks){}
JAVA
cat > "$d/HandsetTest.java" <<'JAVA'
package com.itamas.bridge;
import com.itamas.voble.VoBLEPCMBridgeSession;
import android.media.*;
import java.net.*;
import java.io.*;
public class HandsetTest {
 static AudioPortConfig dev(int id){return new AudioPortConfig(new AudioDevicePort(id));}
 static AudioPatch patch(int from,int to){return new AudioPatch(new AudioPortConfig[]{dev(from)},new AudioPortConfig[]{dev(to)});}
 static BridgeProtocol.MediaMode hello(String host,boolean alternate,boolean rx,boolean incoming) throws Exception {
   var out=new ByteArrayOutputStream();
   VoBLEPCMBridgeSession.setAutomaticRoutes(alternate ? 3 : 0);
   try(var session=VoBLEPCMBridgeSession.open(new InetSocketAddress(host,17580),addr->new VoBLEPCMBridgeSession.Duplex(){
      public InputStream input(){return new ByteArrayInputStream(BridgeProtocol.SERVER_READY);}
      public OutputStream output(){return out;}
      public void close(){}
   },rx,incoming)){
      assert session.ready() && out.size()==BridgeProtocol.CLIENT_HELLO.length;
      return BridgeProtocol.readMediaMode(new ByteArrayInputStream(out.toByteArray()));
   }
 }
 public static void main(String[] args) throws Exception {
   for(int mask=-1;mask<=3;mask++) assert HandsetPatchProbe.permitsForwarding(mask)==(mask==0);
   var p=HandsetPatchProbe.create();
   assert p!=null && p.read()==-1;
   var routes=AudioManager.patches;
   routes.add(patch(0x80000004,2));
   routes.add(new AudioPatch(new AudioPortConfig[]{new AudioPortConfig(new Object())},new AudioPortConfig[]{dev(0x10000)}));
   assert p.read()==0;
   routes.add(patch(0x80000080,0x10000));
   assert p.read()==1;
   routes.add(patch(0x80000040,0x400000));
   assert p.read()==3;
   routes.clear();
   routes.add(patch(0x80000040,1));
   assert p.read()==2;
   assert HandsetPatchProbe.path(0x80000004,0x10000)==1;
   assert HandsetPatchProbe.path(0x80000040,2)==2;
   AudioManager.status=-1;
   assert p.read()==-1;
   String ip="127.0.0.1";
   assert hello(ip,false,false,true)==BridgeProtocol.MediaMode.INCOMING_FULL_DUPLEX;
   assert hello(ip,false,false,false)==BridgeProtocol.MediaMode.FULL_DUPLEX;
   assert hello(ip,true,false,false)==BridgeProtocol.MediaMode.SCREEN_OUT;
   assert hello(ip,true,false,true)==BridgeProtocol.MediaMode.SCREEN_IN;
   assert hello(ip,true,true,false)==BridgeProtocol.MediaMode.RECEIVE_ONLY;
   assert hello("192.168.10.10",true,false,false)==BridgeProtocol.MediaMode.FULL_DUPLEX;
   System.out.println("PASS modem patch detection, unknown/denied metadata, incoming, outgoing, early audio and AVF compatibility");
 }
}
JAVA
cat > "$d/EvidenceTest.java" <<'JAVA'
package com.itamas;
public class EvidenceTest {
 public static void main(String[] args) throws Exception {
  PCMHealthEvidence health=new PCMHealthEvidence();
  health.observe("{\"event\":\"handset_patch\",\"result\":\"both\",\"audio_mode\":4}");
  assert health.snapshot().contains("pcm_handset_patch=both");
  assert health.snapshot().contains("pcm_audio_mode=4");
  health.observe("{\"event\":\"first_pcm_write\",\"open_to_write_ms\":28}");
  var check=AudioWatchdogSnapshot.parse("muted=true volume=2 mode=4 speaker=false pcm=true "+health.snapshot());
  assert check.diagnostic().contains("pcm_open_to_write_ms=28");
  assert check.diagnostic().contains("pcm_handset_patch=both") && !check.targetSatisfied();
  var good=AudioWatchdogSnapshot.parse("muted=true volume=2 mode=4 speaker=false pcm=true pcm_mode_redirect=yes pcm_initialized=true");
  assert good.targetSatisfied();
  health.reset();
  assert health.snapshot().contains("pcm_open_to_write_ms=-1");
  assert health.snapshot().contains("pcm_handset_patch=unknown");
  System.out.println("PASS audio diagnostics and reset");
 }
}
JAVA
javac -d "$d" "$d"/*.java "$base/itamas/bridge/HandsetPatchProbe.java" "$base/itamas/bridge/BridgeProtocol.java" "$base/itamas/voble/VoBLEPCMBridgeSession.java" "$base/itamas/PCMHealthEvidence.java" "$base/itamas/AudioWatchdogSnapshot.java"
java -ea -cp "$d" com.itamas.bridge.HandsetTest
java -ea -cp "$d" com.itamas.EvidenceTest
