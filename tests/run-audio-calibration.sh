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
                    String wanted=String.format(java.util.Locale.ROOT,"ITAMAS%s%d%02d%n",incoming?"I":"V",id==73?5:0,id);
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
    static void confirmRx(AudioCalibration test){
        test.beginReverse();
        assert test.heard && test.downFrames>=5;
    }
    public static void main(String[] args) {
        var fast=AudioCalibration.arm(new int[]{1,38,73},"5551234567");
        AudioCalibration.bind("test");
        fast.ready(); fast.downFrames=5;fast.reject();
        assert !fast.heard && fast.needsChange() && fast.advance();
        assert fast.profile==38 && fast.upFrames==0;
        fast.ready();fast.downFrames=5;confirmRx(fast);
        assert fast.heard && fast.upFrames==0;
        System.out.println("PASS rejected RX skips TX, accepted RX immediately enters TX");
        var matrix=new java.util.HashSet<String>();
        for(int id=1;id<=73;id++){
            if(id==7)continue;
            int base=AudioCalibration.base(id);
            assert matrix.add((id>37)+"/"+AudioCalibration.explicit(id)+"/"+((base>=4&&base<=6)||base>=14)+"/"+AudioCalibration.rx(id)+"/"+AudioCalibration.tx(id));
        }
        assert matrix.size()==72;
        for(boolean screening:new boolean[]{false,true})for(String phone:new String[]{"Daria DM-B50104","Samsung","Xiaomi","mt6765","Qualcomm","Tensor","Kirin","Unisoc","unknown"}){
            for(int seed=0;seed<100;seed++){
                int[] ids=AudioCalibration.testPlan(screening,phone,new java.util.Random(seed));
                assert ids.length==37 && java.util.Arrays.stream(ids).distinct().count()==37;
                for(int id:ids)assert id>=1 && id<=37;
                if(phone.startsWith("Daria"))for(int i=0;i<4;i++)assert java.util.Set.of(1,2,11,12).contains(ids[i]);
            }
        }
        assert AudioCalibration.matchesNumber("09123456789","+989123456789");
        assert AudioCalibration.matchesNumber("00989123456789","09123456789");
        assert !AudioCalibration.matchesNumber("09123456789","09123456788");
        System.out.println("PASS 1800 shuffled 37-profile plans, hardware priorities and number formats");
        var ctx = new android.content.Context();
        ctx.putInt("phone/rom/"+android.os.Build.VERSION.INCREMENTAL,11);
        assert AudioCalibration.plan(ctx).length==0;
        android.os.Build.MODEL="DM-B50104";
        var daria=AudioCalibration.armForDevice(ctx,AudioCalibration.testPlan(false,"Daria DM-B50104",new java.util.Random(1)),"5551234567",true);
        AudioCalibration.bind("test");
        for(int index=0;index<37;index++){
            daria.ready();
            assert daria.muteMethod==0;
            for(int i=0;i<151;i++)daria.frame(new byte[320],false);
            assert daria.digitalSilence && !daria.needsChange();
            if(index<36){daria.reject();assert daria.advance();}
        }
        android.os.Build.MODEL="phone";
        System.out.println("PASS DM-B50104 all 37 trials avoid forced zero volume; digital silence waits");
        var idle=AudioCalibration.arm(new int[]{1,2},"5551234567");
        AudioCalibration.bind("test");idle.ready();
        android.os.SystemClock.now+=700000;
        assert idle.live() && !idle.needsChange();
        idle.lostStream();
        assert idle.unavailable && !idle.needsChange();
        idle.retryCurrent();
        assert idle.needsChange() && idle.advance() && idle.profile==1;
        idle.ready();idle.downFrames=5;confirmRx(idle);
        android.os.SystemClock.now+=90000;
        assert idle.live() && !idle.needsChange();
        System.out.println("PASS idle RX, TX and failed stream wait for user");
        var test = AudioCalibration.arm(new int[]{2},"5551234567");
        AudioCalibration.bind("different");
        assert !test.live();
        AudioCalibration.bind("test");
        assert test.live();

        test.ready();
        for (boolean up : new boolean[]{false,true}) {
            if (up) {
                confirmRx(test);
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
        assert test.confirmSend() && !test.save(ctx);
        assert !test.confirmQuiet(ctx);
        byte[] speech=new byte[320];
        for(int i=1;i<320;i+=2)speech[i]=(byte)(i%23-11);
        for(int i=0;i<5;i++)test.frame(speech,false);
        assert !test.confirmQuiet(ctx) && test.level(false)>0;
        for(int i=0;i<5;i++)test.frame(speech,true);
        assert test.level(true)>0;
        assert test.confirmQuiet(ctx) && AudioCalibration.saved(ctx)==2;
        System.out.println("PASS current two-way speech required for leakage confirmation");
        assert !test.live();
        for(int stage=0; stage<5; stage++){
            var midway=AudioCalibration.arm(new int[]{3,4},"5551234567");
            if(stage>0)AudioCalibration.bind("test");
            if(stage>1){midway.ready();midway.downFrames=5;}
            if(stage==3)midway.downFrames=4;
            if(stage==4)confirmRx(midway);
            midway.stopKeepingVerified();
            assert AudioCalibration.session()==null && !midway.active();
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
            confirmRx(multi);
            multi.upFrames=5;
            assert multi.confirmSend() && !multi.save(ctx,true);
            multi.upFrames=multi.downFrames=5;
            assert multi.confirmQuiet(ctx);
            if(i<2){
                assert multi.needsChange();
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
        AudioCalibration.select(ctx,9);
        var retest=AudioCalibration.arm(new int[]{9,11},"5551234567");
        AudioCalibration.bind("test");retest.ready();retest.downFrames=5;
        confirmRx(retest);retest.upFrames=5;
        assert retest.confirmSend() && !retest.save(ctx);
        retest.reportLeak(ctx);
        assert java.util.Arrays.equals(AudioCalibration.plan(ctx),new int[]{2,15});
        for(int method=1;method<=2;method++){
            assert retest.needsChange() && retest.advance();
            assert retest.profile==9 && retest.step==0 && retest.muteMethod==method && retest.reverse;
            retest.ready();
            assert !retest.confirmQuiet(ctx);
            retest.downFrames=5;retest.upFrames=5;
            retest.reportLeak(ctx);
        }
        assert retest.needsChange() && retest.advance();
        assert retest.profile==11 && retest.muteMethod==0 && !retest.reverse;
        retest.ready();retest.downFrames=5;confirmRx(retest);retest.upFrames=5;
        assert retest.confirmSend();
        retest.stopKeepingVerified();
        assert !retest.confirmQuiet(ctx);
        assert java.util.Arrays.equals(AudioCalibration.plan(ctx),new int[]{2,15});
        System.out.println("PASS leaked manual route removed, closing step 3 preserves only confirmed routes");
        android.os.Build.FINGERPRINT="new";
        assert AudioCalibration.saved(ctx)==0;
        android.os.Build.FINGERPRINT="rom";
        assert AudioCalibration.saved(ctx)==2;
        AudioCalibration.reset(ctx);
        var stereo=AudioCalibration.armForDevice(ctx,new int[]{73},"5551234567",true);
        AudioCalibration.bind("test");stereo.ready();stereo.downFrames=5;
        confirmRx(stereo);stereo.upFrames=5;assert stereo.confirmSend();
        for(int i=1;i<=2;i++){
            stereo.reportLeak(ctx);
            assert stereo.advance() && stereo.muteMethod==i && stereo.profile==73;
            stereo.ready();
            stereo.downFrames=stereo.upFrames=5;
        }
        assert stereo.confirmQuiet(ctx);
        assert AudioCalibration.savedMute(ctx,73)==2;
        System.out.println("PASS same profile, three independent mute methods, fresh speech, saved method");
        assert AudioCalibration.reinforced(ctx,73) && AudioCalibration.deviceDefault(ctx);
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
        for(int mute=0;mute<=2;mute++) for(boolean strong:new boolean[]{false,true}) for(int p=mute==0?0:1;p<=73;p++) for(int type=0; type<3; type++) {
            boolean trial=type==1, incoming=type==2;
            var out=new ByteArrayOutputStream();
            try(var session=VoBLEPCMBridgeSession.open(new java.net.InetSocketAddress("127.0.0.1",17580),
                addr->new VoBLEPCMBridgeSession.Duplex(){
                    public InputStream input(){return new ByteArrayInputStream("ITAMASREADY".getBytes());}
                    public OutputStream output(){return out;}
                    public void close(){}
                },false,incoming,p,trial,strong,mute)){
                var req = new BridgeProtocol.ProfileRequest();
                var mode = BridgeProtocol.readMediaMode(new ByteArrayInputStream(out.toByteArray()),req);
                assert req.muteMethod==mute;
                assert req.reinforced==(strong && p!=0);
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
        var test=AudioCalibration.arm(new int[]{1,4,2},"5551234567");

        AudioCalibration.bind("test");
        return test;
    }
    public static void approve(android.content.Context ctx){
        var test=AudioCalibration.arm(new int[]{1},"5551234567");
        AudioCalibration.bind("test");test.ready();test.downFrames=5;
        test.beginReverse();test.upFrames=5;assert test.confirmSend();
        test.downFrames=test.upFrames=5;assert test.confirmQuiet(ctx);
    }
    public static void cancel(){AudioCalibration.cancel();}
    public static void rejectOutput(AudioCalibration test){
        test.upFrames=5;
        assert test.confirmSend();
        test.reportLeak(new android.content.Context());
    }
    public static void reverse(AudioCalibration test){CalibrationCheck.confirmRx(test);}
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
        // Observe actual socket bytes at both entry points, before any UI answer.
        var ctx=new android.content.Context();
        Fixture.approve(ctx);
        byte[] down=new byte[320],up=new byte[320];
        new java.util.Random(1).nextBytes(down);
        new java.util.Random(2).nextBytes(up);
        try(var server=new java.net.ServerSocket(0,2,java.net.InetAddress.getByName("127.0.0.1"))){
            server.setSoTimeout(3500);
            var addr=new java.net.InetSocketAddress("127.0.0.1",server.getLocalPort());
            var task=new FutureTask<Boolean>(()->{
                byte[] first=null;
                for(int i=0;i<2;i++)try(var client=server.accept()){
                    client.setSoTimeout(3500);
                    byte[] hello=client.getInputStream().readNBytes(11);
                    if(i==0)first=hello;
                    assert java.util.Arrays.equals(hello,first);
                    client.getOutputStream().write("ITAMASREADY".getBytes());
                    client.getOutputStream().write(down);
                    assert java.util.Arrays.equals(client.getInputStream().readNBytes(320),up);
                }
                return true;
            });
            new Thread(task).start();
            var candidate=Fixture.session();
            for(int i=0;i<2;i++)try(var link=i==0?CalibrationBridge.open(addr,candidate,()->null):VerifiedCallAudio.open(ctx,addr,false)){
                if(i==0)await(()->!candidate.switching);
                assert java.util.Arrays.equals(link.input().readNBytes(320),down);
                link.output().write(up);
            }
            assert task.get(5,TimeUnit.SECONDS);
            Fixture.cancel();
            System.out.println("PASS trial and real outgoing call identical hello, RX and first microphone frame");
        }
        var test=Fixture.session();
        var opened=new CopyOnWriteArrayList<Integer>();
        var out=new ByteArrayOutputStream();
        CalibrationBridge.Opener opener=(profile,trial)->{
            opened.add(profile);
            if(profile==1) throw new IOException("unsupported");
            byte[] data=new byte[320*40];
            for(int i=0;i<data.length;i+=4){data[i]=10;data[i+1]=12;data[i+3]=-12;}
            return VoBLEPCMBridgeSession.wrap(new VoBLEPCMBridgeSession.Duplex(){
                final InputStream in=new ByteArrayInputStream(data);
                public InputStream input(){return in;}
                public OutputStream output(){return out;}
                public void close(){}
            });
        };
        try(var link=new CalibrationBridge(test, ()->opener.open(3,false),opener)){
            await(()->test.unavailable);
            Thread.sleep(150);assert opened.equals(java.util.List.of(1));
            test.reject();
            await(()->!test.switching && test.profile==4);
            byte[] signal=new byte[320];
            java.util.Arrays.fill(signal,(byte)12);
            link.output().write(signal);
            assert java.util.Arrays.equals(out.toByteArray(),signal);
            for(int i=0;i<27;i++) link.input().read(new byte[320]);
            Fixture.reverse(test);
            assert test.heard;
            android.os.SystemClock.now+=11000;
            Thread.sleep(160);
            assert opened.equals(java.util.List.of(1,4)) && test.heard;
            link.output().write(signal);
            assert out.size()==640 && out.toByteArray()[320]==12;
            test.reject();
            await(()->!test.switching && test.profile==2);
            assert !test.heard;
            for(int i=0;i<6;i++)link.input().read(new byte[320]);
            Fixture.reverse(test);
            Fixture.rejectOutput(test);
            await(()->test.muteMethod==1 && !test.switching);
            assert test.reverse && test.profile==2;
            assert opened.equals(java.util.List.of(1,4,2,2));
            Fixture.cancel();
            await(()->opened.size()==5);
            assert opened.equals(java.util.List.of(1,4,2,2,3));
        }
        System.out.println("PASS in-call switch, live uplink from frame one, ordinary unframed PCM, explicit user changes, explicit release and restore");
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
javac -d "$d" "$base/itamas/voble/VerifiedCallAudio.java" "$base/itamas/voble/CalibrationBridge.java" "$d"/*.java "$base/itamas/AudioCalibration.java" "$base/itamas/voble/VoBLEPCMBridgeSession.java" "$base/itamas/bridge/BridgeProtocol.java"
java -ea -cp "$d" com.itamas.CalibrationCheck
java -ea -cp "$d" com.itamas.bridge.HandshakeCheck
java -ea -cp "$d" com.itamas.voble.LiveSwitch

java -ea -cp "$d" com.itamas.voble.VerifiedCheck
