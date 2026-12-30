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
    public static class VERSION { public static String INCREMENTAL="1"; }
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
    public static void main(String[] args) {
        var ctx = new android.content.Context();
        for (int id=1; id<=37; id++) {
            var trial=AudioCalibration.arm(AudioCalibration.candidates(false),"5551234567");
            trial.profile=id;
            trial.downFrames=5;
            trial.ready();
            trial.beginReverse();
            var tried=new java.util.HashSet<Integer>();
            if(id!=7) tried.add(AudioCalibration.tx(id));
            while (!trial.exhaustedTx) {
                trial.changeTx();
                if (trial.exhaustedTx) break;
                trial.acknowledge(trial.txRequest);
                assert AudioCalibration.rx(id)==AudioCalibration.rx(trial.profile);
                assert (id>=20)==(trial.profile>=20);
                assert trial.heard && tried.add(AudioCalibration.tx(trial.profile));
            }
            assert tried.size()==(id==7?0:3);
        }
        System.out.println("PASS all 37 starting profiles, fixed RX and TX exhaustion");
        var test = AudioCalibration.arm(new int[]{2},"5551234567");
        AudioCalibration.bind("different");
        assert !test.live();
        AudioCalibration.bind("test");
        assert test.live();
        assert java.util.Arrays.stream(AudioCalibration.candidates(false)).distinct().count()==37;
        test.ready();
        for (boolean up : new boolean[]{false,true}) {
            if (up) {
                test.beginReverse();
                android.os.SystemClock.now+=150;
            }
            byte[] cue = new byte[320];
            test.frame(cue,up);
            assert !java.util.Arrays.equals(cue,new byte[320]);
            for(int i=0;i<24;i++) test.frame(new byte[320],up);
            assert (up ? test.upFrames : test.downFrames)==0;
            byte[] speech=new byte[320];
            speech[1]=12;
            for(int i=0;i<8;i++) test.frame(speech,up);
            assert !test.save(ctx);
        }
        test.reverse=true;
        assert test.save(ctx) && AudioCalibration.saved(ctx)==2;
        assert !test.live();
        var failed=AudioCalibration.arm(new int[]{4},"5551234567");
        assert !failed.advance() && failed.failed;
        assert !failed.save(ctx) && AudioCalibration.saved(ctx)==2;
        android.os.Build.FINGERPRINT="new";
        assert AudioCalibration.saved(ctx)==0;
        android.os.SystemClock.now+=601000;
        assert AudioCalibration.session()==null;
        System.out.println("PASS number binding, two cues, no self-confirmation, rejection, expiry and ROM reset");
    }
}
JAVA
cat > "$d/HandshakeCheck.java" <<'JAVA'
package com.airsim.bridge;
import com.itamas.voble.VoBLEPCMBridgeSession;
import java.io.*;
public class HandshakeCheck {
    public static void main(String[] args) throws Exception {
        for(int p=0;p<=37;p++) for(int type=0; type<3; type++) {
            boolean trial=type==1, incoming=type==2;
            var out=new ByteArrayOutputStream();
            try(var session=VoBLEPCMBridgeSession.open(new java.net.InetSocketAddress("127.0.0.1",17580),
                addr->new VoBLEPCMBridgeSession.Duplex(){
                    public InputStream input(){return new ByteArrayInputStream("AIRSIMREADY".getBytes());}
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
    public static void reverse(AudioCalibration test){test.beginReverse();}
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
        try(var link=new CalibrationBridge(test, 3, (profile,trial)->{
            opened.add(profile);
            if(profile==1) throw new IOException("unsupported");
            byte[] data=new byte[323*40];
            for(int i=0;i<40;i++) {
                int pos=i*323;
                data[pos]=(byte)(i<27?0:i==27?2:3);
                data[pos+1]=1;
                data[pos+2]=64;
                java.util.Arrays.fill(data,pos+3,pos+323,(byte)10);
            }
            return VoBLEPCMBridgeSession.wrap(new VoBLEPCMBridgeSession.Duplex(){
                final InputStream in=new ByteArrayInputStream(data);
                public InputStream input(){return in;}
                public OutputStream output(){return out;}
                public void close(){}
            });
        })){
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
javac -d "$d" "$base/itamas/voble/CalibrationBridge.java" "$d"/*.java "$base/itamas/AudioCalibration.java" "$base/itamas/voble/VoBLEPCMBridgeSession.java" "$base/airsim/bridge/BridgeProtocol.java"
java -ea -cp "$d" com.itamas.CalibrationCheck
java -ea -cp "$d" com.airsim.bridge.HandshakeCheck
java -ea -cp "$d" com.itamas.voble.LiveSwitch
