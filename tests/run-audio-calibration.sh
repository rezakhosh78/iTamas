#!/bin/sh
set -eu
cd "$(dirname "$0")"
base=../Android/app/src/main/java/com
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cat > "$d/Context.java" <<'JAVA'
package android.content;
public class Context {
    final java.util.Map<String,Integer> data=new java.util.HashMap<>();
    public Context getSharedPreferences(String name,int mode){return this;}
    public int getInt(String key,int fallback){return data.getOrDefault(key,fallback);}
    public Context edit(){return this;}
    public Context remove(String key){data.remove(key);return this;}
    public Context putInt(String key,int value){data.put(key,value);return this;}
    public void apply(){}
}
JAVA
cat > "$d/Build.java" <<'JAVA'
package android.os;
public class Build {
    public static String MODEL="phone", FINGERPRINT="rom";
    public static class VERSION { public static int SDK_INT=36; public static String INCREMENTAL="1"; }
}
JAVA
cat > "$d/SystemClock.java" <<'JAVA'
package android.os;
public class SystemClock {public static long now; public static long elapsedRealtime(){return now;}}
JAVA
cat > "$d/Call.java" <<'JAVA'
package android.telecom;
public class Call {public static final int STATE_ACTIVE=4;}
JAVA
cat > "$d/PhoneNumberUtils.java" <<'JAVA'
package android.telephony;
public class PhoneNumberUtils {public static String normalizeNumber(String s){return s;}}
JAVA
cat > "$d/CallRepository.java" <<'JAVA'
package com.itamas;
class CallRepository {
    static boolean isOutgoing(String id){return true;}
    static boolean isRemoteOwned(String id){return true;}
    static int state(String id){return 4;}
    static boolean isOnlyCall(String id){return id.equals("test");}
    static String number(String id){return id.equals("test")?"5551234567":"5551111111";}
}
JAVA
cat > "$d/CalibrationCheck.java" <<'JAVA'
package com.itamas;
public class CalibrationCheck {
    // Exercise the production opener against a real loopback PCM socket.
    static void wire(android.content.Context ctx, boolean incoming,int[] expected)throws Exception {
        try(var server=new java.net.ServerSocket(0,5,java.net.InetAddress.getByName("127.0.0.1"))){
            server.setSoTimeout(3500);
            var task=new java.util.concurrent.FutureTask<Boolean>(()->{
                for(int id:expected)try(var client=server.accept()){
                    client.setSoTimeout(3000);
                    var in=client.getInputStream();
                    String hello=new String(in.readNBytes(11),java.nio.charset.StandardCharsets.US_ASCII);
                    String wanted=String.format(java.util.Locale.ROOT,"ITAMAS%s0%02d%n",incoming?"I":"V",id);
                    assert hello.equals(wanted):hello;
                    if(id==2)continue;
                    client.getOutputStream().write("ITAMASREADY".getBytes());
                    client.getOutputStream().write(new byte[]{(byte)id,0});
                    assert in.read()==77;
                }
                return true;
            });
            new Thread(task).start();
            var addr=new java.net.InetSocketAddress("127.0.0.1",server.getLocalPort());
            try(var link=com.itamas.voble.VerifiedCallAudio.open(ctx,addr,incoming)){
                for(int id:expected){
                    if(id==2)continue;
                    assert link.input().read()==id;
                    assert link.input().read()==0;
                    link.output().write(77);
                }
                assert task.get(5,java.util.concurrent.TimeUnit.SECONDS);
            }
        }
        System.out.println("PASS TCP duplex "+(incoming?"incoming":"outgoing")+" "+java.util.Arrays.toString(expected));
    }
    static void isolate(AudioCalibration test){
        test.beginReverse();
        assert !test.heard;
        test.startIsolation();
        assert test.isolation!=null;
        test.finishIsolation(test.isolation,false);
        assert test.isolated && test.downFrames>=5;
        assert test.heard;
    }
    static void comparison(int delay, boolean leak){
        var test=AudioCalibration.arm(new int[]{1,4},"5551234567");
        AudioCalibration.bind("test");
        test.ready();
        test.downFrames=5;
        test.startIsolation();
        var check=test.isolation;
        var rng=new java.util.Random(1);
        short[] original=new short[16000];
        for(int i=0;i<original.length;i++) original[i]=(short)(rng.nextInt(16000)-8000);
        for(int i=3500;i<11500;i+=160){
            short[] local=new short[160]; byte[] remote=new byte[320];
            for(int j=0;j<160;j++){
                local[j]=original[i+j];
                int x=leak ? -original[i+j-delay]/2+rng.nextInt(200) : rng.nextInt(8000)-4000;
                remote[j*2]=(byte)x;remote[j*2+1]=(byte)(x>>8);
            }
            test.frame(remote,false);
            if(check.microphone(local,160)){test.finishIsolation(check,true);break;}
        }
        assert test.needsChange()==leak;
        if(!leak) test.finishIsolation(check,true);
        assert test.needsChange() && !test.changeTx() && test.advance();
        assert test.profile==4 && !test.heard && test.isolation==null && !test.isolated;
        test.ready();test.finishIsolation(check,true);assert !test.needsChange();
    }
    public static void main(String[] args) {
        var fast=AudioCalibration.arm(new int[]{1,38,73},"5551234567");
        AudioCalibration.bind("test");
        fast.ready(); fast.downFrames=5; fast.startIsolation();
        var stale=fast.isolation;
        fast.reject(); fast.finishIsolation(stale,false);
        assert !fast.heard && fast.needsChange() && !fast.changeTx() && fast.advance();
        assert fast.profile==38 && fast.upFrames==0;
        fast.ready();fast.downFrames=5;isolate(fast);
        assert fast.heard && fast.upFrames==0;
        System.out.println("PASS rejected RX skips TX, accepted RX immediately enters TX");
        comparison(0,true); comparison(1537,true); comparison(-1253,true); comparison(0,false);
        System.out.println("PASS delayed, inverted and attenuated leak, independent audio, manual rejection and stale checks");
        var matrix=new java.util.HashSet<String>();
        for(int id=1;id<=73;id++){
            if(id==7)continue;
            int base=AudioCalibration.base(id);
            assert matrix.add((id>37)+"/"+AudioCalibration.explicit(id)+"/"+((base>=4&&base<=6)||base>=14)+"/"+AudioCalibration.rx(id)+"/"+AudioCalibration.tx(id));
        }
        assert matrix.size()==72;
        var ctx = new android.content.Context();
        for (int id=1; id<=73; id++) {
            var trial=AudioCalibration.arm(AudioCalibration.candidates(false),"5551234567");
            AudioCalibration.bind("test");
            trial.profile=id;
            trial.downFrames=5;
            trial.ready();
            isolate(trial);
            var tried=new java.util.HashSet<Integer>();
            if(id!=7) tried.add(AudioCalibration.tx(id));
            while (!trial.exhaustedTx) {
                trial.changeTx();
                if (trial.exhaustedTx) break;
                trial.acknowledge(trial.txRequest);
                assert AudioCalibration.rx(id)==AudioCalibration.rx(trial.profile);
                assert AudioCalibration.explicit(id)==AudioCalibration.explicit(trial.profile);
                assert (id>37)==(trial.profile>37);
                assert trial.heard && tried.add(AudioCalibration.tx(trial.profile));
            }
            assert tried.size()==(id==7?0:3);
        }
        System.out.println("PASS all 73 starting profiles, fixed RX and TX exhaustion");
        var test = AudioCalibration.arm(new int[]{2},"5551234567");
        AudioCalibration.bind("different");
        assert !test.live();
        AudioCalibration.bind("test");
        assert test.live();
        assert java.util.Arrays.stream(AudioCalibration.candidates(false)).distinct().count()==73;
        test.ready();
        for (boolean up : new boolean[]{false,true}) {
            if (up) {
                isolate(test);
                android.os.SystemClock.now+=150;
            }
            byte[] pcm = new byte[320];
            for(int i=0;i<25;i++) test.frame(pcm,up);
            assert java.util.Arrays.equals(pcm,new byte[320]);
            pcm[1]=12;
            for(int i=0;i<8;i++) test.frame(pcm,up);
            java.util.Arrays.fill(pcm,(byte)10);
            for(int i=0;i<8;i++) test.frame(pcm,up);
            assert (up ? test.upFrames : test.downFrames)==0;
            if (!up) { test.beginReverse(); assert !test.heard; }
            for(int i=1;i<320;i+=2) pcm[i]=(byte)(i%23-11);
            byte[] original=pcm.clone();
            for(int i=0;i<8;i++) test.frame(pcm,up);
            assert java.util.Arrays.equals(pcm,original);
            assert (up ? test.upFrames : test.downFrames)==5;
            assert !test.save(ctx);
        }
        test.reverse=true;
        assert test.save(ctx) && AudioCalibration.saved(ctx)==2;
        assert !test.live();
        for(int stage=0; stage<5; stage++){
            var midway=AudioCalibration.arm(new int[]{3,4},"5551234567");
            if(stage>0)AudioCalibration.bind("test");
            if(stage>1){midway.ready();midway.downFrames=5;}
            if(stage==3)midway.startIsolation();
            if(stage==4)isolate(midway);
            midway.stopKeepingVerified();
            assert AudioCalibration.session()==null && !midway.active() && midway.isolation==null;
            assert AudioCalibration.saved(ctx)==2 && !midway.save(ctx);
        }
        System.out.println("PASS stop at 5 stages preserves verified routes only");
        var failed=AudioCalibration.arm(new int[]{4},"5551234567");
        assert !failed.advance() && failed.failed;
        assert !failed.save(ctx) && AudioCalibration.saved(ctx)==2;
        var multi=AudioCalibration.arm(new int[]{9,15,2},"5551234567");
        AudioCalibration.bind("test");
        for(int i=0;i<3;i++){
            multi.ready();
            assert !multi.save(ctx,true);
            multi.downFrames=5;
            isolate(multi);
            multi.upFrames=5;
            multi.reverse=true;
            assert multi.save(ctx,i<2);
            if(i<2){
                assert multi.needsChange() && !multi.changeTx();
                assert multi.advance() && !multi.heard && multi.upFrames==0;
            }
        }
        assert java.util.Arrays.equals(AudioCalibration.plan(ctx),new int[]{2,9,15});
        try { wire(ctx,false,new int[]{2,9,15}); wire(ctx,true,new int[]{2,9,15}); }
        catch(Exception error){throw new AssertionError(error);}
        AudioCalibration.select(ctx,9);
        assert java.util.Arrays.equals(AudioCalibration.plan(ctx),new int[]{9});
        try { wire(ctx,false,new int[]{9});wire(ctx,true,new int[]{9}); }
        catch(Exception error){throw new AssertionError(error);}
        try {AudioCalibration.select(ctx,27);throw new AssertionError();}catch(IllegalArgumentException ok){}
        AudioCalibration.select(ctx,0);
        assert java.util.Arrays.equals(AudioCalibration.plan(ctx),new int[]{2,9,15});
        android.os.Build.FINGERPRINT="new";
        assert AudioCalibration.saved(ctx)==0;
        android.os.Build.FINGERPRINT="rom";
        assert AudioCalibration.saved(ctx)==2;
        AudioCalibration.reset(ctx);
        var stereo=AudioCalibration.arm(new int[]{73},"5551234567");
        AudioCalibration.bind("test");stereo.ready();stereo.downFrames=5;
        isolate(stereo);stereo.upFrames=5;stereo.reverse=true;
        assert stereo.save(ctx);
        try {wire(ctx,true,new int[]{73});wire(ctx,false,new int[]{73});}
        catch(Exception ex){throw new AssertionError(ex);}
        AudioCalibration.reset(ctx);
        assert AudioCalibration.plan(ctx).length==0;
        assert com.itamas.voble.VerifiedCallAudio.missing(ctx);
        try{
            com.itamas.voble.VerifiedCallAudio.open(ctx,null,false);
            throw new AssertionError();
        }catch(java.io.IOException blocked){assert "audio_route_test_required".equals(blocked.getMessage());}
        System.out.println("PASS multi-save, duplicate, manual, automatic, unknown route, ROM isolation and reset");
        android.os.Build.FINGERPRINT="new";
        assert AudioCalibration.saved(ctx)==0;
        android.os.SystemClock.now+=601000;
        assert AudioCalibration.session()==null;
        System.out.println("PASS number binding, unchanged PCM, silence, click and DC rejection, no self-confirmation, rejection, expiry and ROM reset");
    }
}
JAVA
cat > "$d/HandshakeCheck.java" <<'JAVA'
package com.itamas.bridge;
import com.itamas.voble.VoBLEPCMBridgeSession;
import java.io.*;
public class HandshakeCheck {
    public static void main(String[] args) throws Exception {
        for(int p=0;p<=73;p++) for(int type=0; type<3; type++) {
            boolean trial=type==1, incoming=type==2;
            var out=new ByteArrayOutputStream();
            try(var session=VoBLEPCMBridgeSession.open(new java.net.InetSocketAddress("127.0.0.1",17580),
                addr->new VoBLEPCMBridgeSession.Duplex(){
                    public InputStream input(){return new ByteArrayInputStream("ITAMASREADY".getBytes());}
                    public OutputStream output(){return out;}
                    public void close(){}
                },false,incoming,p,trial)){
                var req = new BridgeProtocol.ProfileRequest();
                var mode = BridgeProtocol.readMediaMode(new ByteArrayInputStream(out.toByteArray()),req);
                assert req.profile == p && req.test == (trial && p!=0);
                assert mode == (incoming ? BridgeProtocol.MediaMode.INCOMING_FULL_DUPLEX : BridgeProtocol.MediaMode.FULL_DUPLEX);
            }
        }
        System.out.println("PASS normal, test and saved bridge handshakes");
    }
}
JAVA
cat > "$d/Fixture.java" <<'JAVA'
package com.itamas;
public class Fixture {
    public static AudioCalibration session() {
        var test=AudioCalibration.arm(AudioCalibration.candidates(false),"5551234567");

        AudioCalibration.bind("test");
        return test;
    }
    public static void cancel(){AudioCalibration.cancel();}
    public static void reverse(AudioCalibration test){CalibrationCheck.isolate(test);}
}
JAVA
cat > "$d/LiveSwitch.java" <<'JAVA'
package com.itamas.voble;
import java.io.*;
import java.util.concurrent.*;
import com.itamas.Fixture;
public class LiveSwitch {
    static void await(java.util.function.BooleanSupplier check) throws Exception {
        for(int i=0;i<200 && !check.getAsBoolean();i++) Thread.sleep(10);
        assert check.getAsBoolean();
    }
    public static void main(String[] args) throws Exception {
        var test=Fixture.session();
        var opened=new CopyOnWriteArrayList<Integer>();
        var out=new ByteArrayOutputStream();
        CalibrationBridge.Opener opener=(profile,trial)->{
            opened.add(profile);
            if(profile==1) throw new IOException("unsupported");
            byte[] data=new byte[323*40];
            for(int i=0;i<40;i++) {
                int pos=i*323;
                data[pos]=(byte)(i<27?0:i==27?2:3);
                data[pos+1]=1;
                data[pos+2]=64;
                java.util.Arrays.fill(data,pos+3,pos+323,(byte)10);
                for(int j=4;j<323;j+=4) data[pos+j]=-10;
            }
            return VoBLEPCMBridgeSession.wrap(new VoBLEPCMBridgeSession.Duplex(){
                final InputStream in=new ByteArrayInputStream(data);
                public InputStream input(){return in;}
                public OutputStream output(){return out;}
                public void close(){}
            });
        };
        try(var link=new CalibrationBridge(test, ()->opener.open(3,false),opener)){
            await(()->!test.switching && test.profile==4);
            byte[] signal=new byte[320];
            java.util.Arrays.fill(signal,(byte)12);
            link.output().write(signal);
            assert java.util.Arrays.equals(out.toByteArray(),new byte[321]);
            for(int i=0;i<27;i++) link.input().read(new byte[320]);
            Fixture.reverse(test);
            assert test.heard;
            android.os.SystemClock.now+=11000;
            await(()->test.txRequest==2);
            link.output().write(signal);
            assert out.toByteArray()[321]==2;
            assert link.input().read(signal)==320 && signal[0]==10;
            assert test.profile==14 && test.heard && !test.switching;
            test.reject();
            await(()->test.txRequest==3);
            link.output().write(new byte[640]);
            assert out.toByteArray()[642]==3 && out.toByteArray()[963]==3;
            assert link.input().read(signal)==320 && signal[0]==10;
            assert test.profile==15 && test.heard;
            test.reject();
            await(()->test.exhaustedTx);
            assert test.heard && opened.equals(java.util.List.of(1,4));
            assert link.input().read(signal)==320 && signal[0]==10;
            test.reject();
            await(()->!test.switching && test.profile==2);
            assert !test.heard;
            Fixture.cancel();
            await(()->opened.size()==4);
            assert opened.equals(java.util.List.of(1,4,2,3));
        }
        System.out.println("PASS in-call switch, blocked uplink, fixed RX, 16/48 kHz TX changes, explicit release and restore");
    }
}
JAVA
cat > "$d/RuntimeMode.java" <<'JAVA'
package com.itamas;
public class RuntimeMode {public static boolean isStandalone(android.content.Context c){return true;}}
JAVA
cat > "$d/BridgeLog.java" <<'JAVA'
package com.itamas;
public class BridgeLog {public static void info(String v){}}
JAVA
cat > "$d/VerifiedCheck.java" <<'JAVA'
package com.itamas.voble;
import java.io.*;
import java.util.*;
import java.net.*;
public class VerifiedCheck {
    static VoBLEPCMBridgeSession session(byte[] bytes,OutputStream out)throws Exception {
        return VoBLEPCMBridgeSession.wrap(new VoBLEPCMBridgeSession.Duplex(){
            final InputStream in=new ByteArrayInputStream(bytes);
            public InputStream input(){return in;}
            public OutputStream output(){return out;}
            public void close()throws IOException{in.close();}
        });
    }
    static VoBLEPCMBridgeSession fake(byte[] bytes,OutputStream out)throws IOException{
        try{return session(bytes,out);}catch(Exception e){throw new IOException(e);}
    }
    public static void main(String[] args)throws Exception{
        List<Integer> opened=new ArrayList<>();
        byte[] frame=new byte[320];
        for(int[] plan:new int[][]{ {},{0},{8,74} }){
            try{new VerifiedCallAudio(plan,id->{throw new AssertionError();});throw new AssertionError();}
            catch(IOException expected){}
        }
        var uplink=new ByteArrayOutputStream();
        try(var link=new VerifiedCallAudio(new int[]{8,9,15},id->{
            opened.add(id);
            if(id==8)throw new IOException("not available");
            return fake(id==9?new byte[]{22,23}:new byte[]{41,42},uplink);
        })){
            assert link.input().read()==22;
            assert link.input().read()==23;
            assert link.input().read()==41;
            link.output().write(frame);
            assert uplink.size()==320;
            assert link.input().read()==42;
            try{link.input().read();throw new AssertionError();}catch(IOException exhausted){}
            assert opened.equals(List.of(8,9,15));
        }
        opened.clear();
        try(var link=new VerifiedCallAudio(new int[]{9},id->{opened.add(id);return fake(new byte[0],uplink);})){
            try{link.input().read();throw new AssertionError();}catch(IOException exhausted){}
            assert opened.equals(List.of(9));
        }
        opened.clear();
        try(var link=new VerifiedCallAudio(new int[]{17,24},id->{opened.add(id);return fake(id==17?new byte[96000]:new byte[]{84,16},uplink);})){
            for(int i=0;i<165;i++)assert link.input().read(frame)==320;
            assert opened.equals(List.of(17));
            byte[] voice=new byte[320];voice[1]=7;
            link.output().write(voice);
            assert link.input().read(frame)==2 && frame[0]==84;
            assert opened.equals(List.of(17,24));
        }
        opened.clear();
        try(var link=new VerifiedCallAudio(new int[]{10,16},id->{opened.add(id);return fake(new byte[10],new OutputStream(){
            public void write(int v)throws IOException{throw new IOException();}
        });})){
            link.output().write(1);link.input().read(frame);
            assert opened.equals(List.of(10,16));
        }
        System.out.println("PASS empty, invalid, manual, ordered fallback, EOF, TX error, silence, exhausted list");
    }
}
JAVA
javac -d "$d" "$base/itamas/voble/VerifiedCallAudio.java" "$base/itamas/MicComparison.java" "$base/itamas/voble/CalibrationBridge.java" "$d"/*.java "$base/itamas/AudioCalibration.java" "$base/itamas/voble/VoBLEPCMBridgeSession.java" "$base/itamas/bridge/BridgeProtocol.java"
java -ea -cp "$d" com.itamas.CalibrationCheck
java -ea -cp "$d" com.itamas.bridge.HandshakeCheck
java -ea -cp "$d" com.itamas.voble.LiveSwitch

java -ea -cp "$d" com.itamas.voble.VerifiedCheck
