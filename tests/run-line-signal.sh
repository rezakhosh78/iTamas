#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
base=../Android/app/src/main/java/com/itamas
cat > "$d/Check.java" <<'JAVA'
package com.itamas;
import java.util.*;
import java.nio.*;
class Check{
 public static void main(String[] args)throws Exception{
    LineTrial trial=new LineTrial("demo",5,false);
    byte[] voice=LineSignal.tone(470,0,1);
    for(int i=0;i<30;i++){trial.receive(voice);assert trial.send(voice)==voice;}
    assert !trial.eligible();
    trial.played=true;assert trial.eligible();
    trial.closed=true;assert !trial.eligible();
    LineTrial menu=new LineTrial("700",5,true);
    for(int i=0;i<110;i++){menu.receive(voice);assert menu.send(voice)==voice;}
    menu.played=true;menu.receive(voice);
    for(int i=0;i<9;i++)assert menu.send(voice)!=voice;
    assert menu.send(voice)==voice && !menu.eligible();
    byte[] key=LineSignal.tone(697,1209,9);
    assert key.length==2880;
    byte[] frame=Arrays.copyOfRange(key,320,640);
    assert LineSignal.echo(frame,697)&&LineSignal.echo(frame,1209)&&!LineSignal.echo(frame,830);
    assert LineSignal.rms(new byte[320])==0;
    int[] a=new int[25],b=new int[155];
    Arrays.fill(a,900);
    assert !LineSignal.reaction(a,b);
    Arrays.fill(b,900);assert !LineSignal.reaction(a,b);
    Arrays.fill(b,10,22,0);assert LineSignal.reaction(a,b);
    Arrays.fill(a,0);assert !LineSignal.reaction(a,b);
    ByteBuffer wav=ByteBuffer.allocate(44+32000).order(ByteOrder.LITTLE_ENDIAN);
    wav.position(12);wav.putInt(0x20746d66).putInt(16).putShort((short)1).putShort((short)1).putInt(16000);
    wav.position(34);wav.putShort((short)16).putInt(0x61746164).putInt(32000);
    assert LineSignal.wav(wav.array()).length==16000;
    try{LineSignal.wav(new byte[44]);throw new AssertionError();}catch(java.io.IOException expected){}
    System.out.println("PASS key frequencies, echo, silence, menu transition, speech conversion");
 }
}
JAVA
cat > "$d/Protocol.java" <<'JAVA'
package com.itamas.bridge;
import java.io.*;
class Protocol{
 public static void main(String[] args)throws Exception{
    String[] tokens={"ITAMASJI01","ITAMASJO01","ITAMASJT01","ITAMASKT01","ITAMASKI01","ITAMASKO01","ITAMASFT01","ITAMASFI01","ITAMASFO01","ITAMASMT01","ITAMASMI01","ITAMASMO01","ITAMASRT01","ITAMASRI01","ITAMASRO01","ITAMASDT01","ITAMASDI01","ITAMASDO01"};
    String[] modes={"INJECT_IN","INJECT_OUT","PROBE_INJECT","SAMSUNG_TEST","SAMSUNG_IN","SAMSUNG_OUT","PROBE_MANAGER_FULL","MANAGER_FULL_IN","MANAGER_FULL_OUT","PROBE_SCREEN_INJECT","SCREEN_INJECT_IN","SCREEN_INJECT_OUT","PROBE_TELEPHONY_RX","TELEPHONY_RX_IN","TELEPHONY_RX_OUT","DIRECT_TEST","DIRECT_IN","DIRECT_OUT"};
    for(int i=0;i<tokens.length;i++)assert BridgeProtocol.readMediaMode(new ByteArrayInputStream((tokens[i]+"\n").getBytes())).name().equals(modes[i]);
 }
}
JAVA
javac -d "$d" "$d"/*.java "$base/LineTrial.java" "$base/LineSignal.java" "$base/bridge/BridgeProtocol.java"
java -ea -cp "$d" com.itamas.Check
java -ea -cp "$d" com.itamas.bridge.Protocol
