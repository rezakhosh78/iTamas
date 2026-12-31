package com.itamas;

import java.nio.*;

/** 8 kHz, mono, signed PCM16 LE, 20 ms frames shared with the production bridge. */
final class LineSignal {
    static byte[] tone(int a,int b,int frames) {
        byte[] data=new byte[320*frames];
        ByteBuffer out=ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN);
        for(int i=0;i<frames*160;i++){
            double t=i*Math.PI/4000;
            double fade=Math.min(1,Math.min(i,frames*160-i)/40.0);
            out.putShort((short)(5000*fade*(Math.sin(a*t)+Math.sin(b*t))));
        }
        return data;
    }
    static int sample(byte[] p,int i){return (short)((p[i]&255)|(p[i+1]<<8));}
    static int rms(byte[] p){
        long sum=0;
        for(int i=0;i<p.length;i+=2){int x=sample(p,i);sum+=x*x;}
        return (int)Math.sqrt(sum/(p.length/2));
    }
    static boolean echo(byte[] p,int hz){
        double x=0,y=0,e=0;
        for(int i=0;i<160;i++){
            int v=sample(p,i*2);
            x+=v*Math.cos(i*hz*Math.PI/4000);
            y+=v*Math.sin(i*hz*Math.PI/4000);
            e+=v*v;
        }
        return e>160*100*100 && (x*x+y*y)>.14*160*e;
    }
    static int speech(int[] x,int from,int end){
        int n=0;
        for(int i=from;i<end;i++) if(x[i]>170)n++;
        return n;
    }
    // Require uninterrupted prompt before the key, a prompt break and new audio.
    static boolean reaction(int[] before,int[] after){
        if(speech(before,before.length-20,before.length)<15)return false;
        int quiet=0;
        for(int i=8;i<65;i++){
            quiet=after[i]<90?quiet+1:0;
            if(quiet>=8 && speech(after,i+1,i+76)>=26)return true;
        }
        return false;
    }
    static byte[] wav(byte[] bytes) throws java.io.IOException {
        ByteBuffer b=ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
        int rate=0;
        for(int i=12;i+8<=bytes.length;){
            int tag=b.getInt(i),len=b.getInt(i+4);
            if(len<0||len>bytes.length-i-8)break;
            i+=8;
            if(tag==0x20746d66 && len>=16 && b.getShort(i)==1 && b.getShort(i+2)==1 && b.getShort(i+14)==16)
                rate=b.getInt(i+4);
            if(tag==0x61746164 && rate>=8000 && rate<=96000 && len>=rate/3 && len<=rate*14){
                int samples=(int)(len*4000L/rate);
                byte[] out=new byte[320*((samples+159)/160)];
                for(int j=0;j<samples;j++){
                    int pos=i+2*(int)(j*(long)rate/8000);
                    out[2*j]=bytes[pos];out[2*j+1]=bytes[pos+1];
                }
                return out;
            }
            i+=len+(len&1);
        }
        throw new java.io.IOException("Unsupported speech format");
    }
}
