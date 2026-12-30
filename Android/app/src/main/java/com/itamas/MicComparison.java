package com.itamas;

// 8 kHz mono. Keep 480 ms per channel in memory only. Match in either
// direction because the two audio paths buffer independently.
final class MicComparison {
    private static final int SIZE = 3840, WINDOW = 640;
    private final short[] mic = new short[SIZE], rx = new short[SIZE];
    private long m, r, lastM, lastR;
    private int hits;
    volatile boolean hasMic;
    synchronized void receive(byte[] data) {
        for (int i=0; i+1<data.length; i+=2)
            rx[(int)(r++ % SIZE)] = (short)((data[i]&255) | data[i+1]<<8);
    }
    private static short[] snapshot(short[] ring, long count) {
        int n=(int)Math.min(count,SIZE);
        short[] out=new short[n];
        for(int i=0;i<n;i++) out[i]=ring[(int)((count-n+i)%SIZE)];
        return out;
    }
    // Called only by the recorder worker. Never search on the bridge thread.
    boolean microphone(short[] samples,int n) {
        short[] a,b;
        synchronized(this) {
            for(int i=0;i<n;i++) mic[(int)(m++ % SIZE)]=samples[i];
            if (m-lastM<WINDOW || r-lastR<WINDOW) return false;
            lastM=m; lastR=r;
            a=snapshot(mic,m); b=snapshot(rx,r);
        }
        if (energy(a,a.length-WINDOW)>WINDOW*180.0*180) hasMic=true;
        boolean match=matches(a,b)||matches(b,a);
        hits=match ? hits+1 : Math.max(0,hits-1);
        return hits>=3;
    }
    private static double energy(short[] x,int start) {
        double sum=0,square=0;
        for(int i=start;i<start+WINDOW;i++){double v=x[i];sum+=v;square+=v*v;}
        return square-sum*sum/WINDOW;
    }
    private static boolean matches(short[] a,short[] b) {
        int start=a.length-WINDOW;
        double ea=energy(a,start);
        if(ea<WINDOW*180.0*180) return false;
        double sum=0,bs=0,sq=0;
        for(int i=0;i<WINDOW;i++){sum+=a[start+i];bs+=b[i];sq+=(double)b[i]*b[i];}
        for(int k=0;k<=b.length-WINDOW;k++){
            if(k>0){
                double old=b[k-1], next=b[k+WINDOW-1];
                bs+=next-old; sq+=next*next-old*old;
            }
            double eb=sq-bs*bs/WINDOW;
            if(eb<WINDOW*180.0*180) continue;
            long dot=0;
            for(int i=0;i<WINDOW;i++) dot+=a[start+i]*b[k+i];
            double cov=dot-sum*bs/WINDOW;
            if(cov*cov>=0.78*0.78*ea*eb) return true;
        }
        return false;
    }
}
