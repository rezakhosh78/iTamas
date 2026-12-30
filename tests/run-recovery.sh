#!/bin/sh
set -eu
cd "$(dirname "$0")"
base=../Android/app/src/main/java/com/itamas
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cat > "$d/Recovery.java" <<'JAVA'
package com.itamas;
import com.itamas.voble.VoBLECallController;
import com.itamas.voble.VoBLECallController.Request;
public class Recovery {
    public static void main(String[] args) {
        var channel=new com.itamas.voble.VoBLEControlChannel();
        for(int i=0;i<100;i++){
            long oldEpoch=channel.epoch();
            assert channel.authenticate("iphone",oldEpoch);
            channel.subscribeControl("iphone");
            channel.subscribeAudio("iphone");
            assert channel.protectCurrentPeer("other",22000,18000);
            assert !channel.protectCurrentPeer("iphone",22000,18000);
            assert !channel.protectCurrentPeer("other",40000,18000);
            channel.disconnectAll();
            assert !channel.hasReadyOwner() && !channel.authenticate("iphone",oldEpoch);
        }
        System.out.println("PASS 100 GATT channel reconnects, owner protection, stale callback rejection");
        String log="📞".repeat(900000)+"last record";
        String excerpt=DiagnosticExcerpt.forClipboard(log);
        assert excerpt.length()<=32000 && excerpt.endsWith("last record");
        assert java.nio.charset.StandardCharsets.UTF_8.newEncoder().canEncode(excerpt);
        assert DiagnosticExcerpt.forClipboard("small").equals("small");
        for(boolean first:new boolean[]{false,true}){
            var calls=new VoBLECallController(request->VoBLECallController.Result.success("ok"));
            calls.observeCall("talk",1,"active");
            calls.observeCall("waiting",2,"incoming");
            if(first){
                calls.observeCall("talk",1,"ended");
                assert calls.ownsCall("waiting",2);
            }
            assert calls.observeCall("waiting",2,"ended");
            if(!first)calls.observeCall("talk",1,"ended");
            calls.observeCall("waiting",2,"incoming");
            assert !calls.ownsCall("waiting",2);
            assert calls.execute(new Request("next","dial","temp","5550001",3),true).success();
            assert !calls.releaseOrphanedCallIfIdle(true,System.currentTimeMillis());
            calls.observeCall("actual",3,"dialing");
            assert !calls.observeCall("talk",1,"ended");
            assert calls.ownsCall("actual",3);
            assert !calls.releaseOrphanedCallIfIdle(false,System.currentTimeMillis());
            assert calls.releaseOrphanedCallIfIdle(true,System.currentTimeMillis());
        }
        System.out.println("PASS oversized clipboard, both waiting-call end orders, immediate redial, late events, pending dial");
    }
}
JAVA
javac -d "$d" "$base/voble/VoBLEControlChannel.java" "$d/Recovery.java" "$base/DiagnosticExcerpt.java" "$base/voble/VoBLECallController.java"
java -ea -cp "$d" com.itamas.Recovery
