#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
echo 'package android.os; public class Build { public static String MANUFACTURER="test"; }' >"$d/Build.java"
cat >"$d/Strict.java" <<'JAVA'
package com.itamas;
class Strict implements LocalOutputMuteController.Backend {
    boolean muted,deny,restoring;
    int level=2;
    public boolean isMuted(){return muted;}
    public int volume(){return level;}
    public void setVolume(int v){assert restoring||v==0; if(!deny)level=v;}
    public void setMuted(boolean v){assert restoring||v; if(!deny)muted=v;}
    public boolean isOutputPolicyApplied(){return true;}
    public String enableVirtualHeadphone(){return "skipped_pstn_redirect";}
    public static void main(String[] args)throws Exception{
        for(boolean denied:new boolean[]{true,false}){
            var audio=new Strict();audio.deny=denied;
            var controller=new LocalOutputMuteController(audio);
            controller.setMuted(true);controller.setMuted(true);
            assert controller.isVerifiedMuted()==!denied;
            assert audio.muted==!denied;
            audio.restoring=true;controller.setMuted(false);
            assert !audio.muted && audio.level==2;
        }
        System.out.println("PASS no volume boost, false policy success rejected, restore after call");
    }
}
JAVA
javac -d "$d" "$d"/*.java ../Android/app/src/main/java/com/itamas/LocalOutputMuteController.java
java -ea -cp "$d" com.itamas.Strict
