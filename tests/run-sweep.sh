#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
base=../Android/app/src/main/java/com/itamas
cat > "$d/SweepTest.java" <<'JAVA'
package com.itamas.voble;
import java.io.*;
import java.util.concurrent.*;
import com.itamas.LineTrial;
class SweepTest{
 public static void main(String[] args)throws Exception{
    LineTrial root=new LineTrial("demo",5,false);
    var events=new LinkedBlockingQueue<Integer>();
    SweepPCM sweep=new SweepPCM(root,m->{
        events.add(m);
        if(m==4)throw new IOException();
        return VoBLEPCMBridgeSession.wrap(new VoBLEPCMBridgeSession.Duplex(){
            public InputStream input(){return new ByteArrayInputStream(new byte[640]);}
            public OutputStream output(){return new ByteArrayOutputStream();}
            public void close(){events.add(-m);}
        });
    },()->true);
    try(var session=VoBLEPCMBridgeSession.wrap(sweep)){
        for(int mode:new int[]{5,6,4,7}){
            LineTrial t=new LineTrial("demo",mode,false);
            root.change.accept(t);
            for(int i=0;i<100&&t.opened==0&&!t.failed;i++)Thread.sleep(5);
            assert session.ready();
            assert t.failed==(mode==4);
            if(!t.failed){
                assert root.current==t;
                t.timing(t.opened-1,2);assert !t.played;
                t.timing(t.opened,50);assert t.median()==Integer.MAX_VALUE;
                t.timing(t.opened,400);t.timing(t.opened,52);assert t.median()==52;
                assert session.input().read(new byte[320])==320;
                session.output().write(new byte[320]);
            }
        }
        root.change.accept(null);
        for(int i=0;i<100&&!events.contains(0);i++)Thread.sleep(5);
        assert events.toString().equals("[5, -5, 6, -6, 4, 7, -7, 0]"):events;
    }
    assert root.change==null;
    System.out.println("PASS uninterrupted wrapper, isolated timings, failed route, Samsung, normal restore");
 }
}
JAVA
javac -d "$d" "$d/SweepTest.java" "$base/LineSignal.java" "$base/LineTrial.java" "$base/voble/SweepPCM.java" "$base/voble/VoBLEPCMBridgeSession.java"
java -ea -cp "$d" com.itamas.voble.SweepTest
