package com.itamas.bridge;

// 20 ms of signed little-endian mono PCM. Keep the existing 8 kHz socket protocol.
final class Pcm5300 {
    private int last;
    void expand(byte[] wire, short[] out) {
        for(int i=0;i<out.length;i+=2) {
            int v=(wire[i]&255)|(wire[i+1]<<8);
            out[i]=(short)((last+v)/2);
            out[i+1]=(short)v;
            last=v;
        }
    }
    static void reduce(short[] in,byte[] wire) {
        for(int i=0;i<in.length;i+=2) {
            int v=(in[i]+in[i+1])/2;
            wire[i]=(byte)v;
            wire[i+1]=(byte)(v>>8);
        }
    }
}
