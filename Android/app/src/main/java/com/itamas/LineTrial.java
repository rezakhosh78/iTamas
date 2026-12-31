package com.itamas;

/** One authenticated outgoing call. Keeps energy only, never stores call samples. */
public final class LineTrial {
    public volatile LineTrial current;
    public volatile java.util.function.Consumer<LineTrial> change;
    public volatile long started,opened;
    public volatile boolean failed;
    private final int[] times=new int[9];
    private int size;
    public synchronized void timing(long measured,int ms){
        if(closed||failed||opened==0||measured<opened||ms<1||ms>5000)return;
        played=true;
        if(size<times.length)times[size++]=ms;
    }
    public synchronized int median(){
        if(size<2)return Integer.MAX_VALUE;
        int[] values=java.util.Arrays.copyOf(times,size);
        java.util.Arrays.sort(values);
        return (values[(size-1)/2]+values[size/2])/2;
    }
    public final int mode;
    public final boolean menu;
    public final String number;
    public volatile String call="";
    public volatile boolean played,closed,reacted,echo;
    public volatile int rx,tx;
    private final int[] before=new int[25],after=new int[155];
    private final byte[] key=LineSignal.tone(697,1209,9);
    private int count,post,echoes;
    private volatile int offset=-1;
    public LineTrial(String number,int mode,boolean menu){
        this.number=number;this.mode=mode;this.menu=menu;
    }
    public void receive(byte[] frame){
        if(closed)return;
        int level=LineSignal.rms(frame);
        if(level>170)rx++;
        if(!menu)return;
        if(offset<0){
            System.arraycopy(before,1,before,0,24);
            before[24]=level;
            if(++count>=100 && played && tx>8 && LineSignal.speech(before,5,25)>=15)offset=0;
        }else if(post<after.length){
            if(LineSignal.echo(frame,697)&&++echoes>=4)echo=true;
            after[post++]=level;
            if(post==after.length)reacted=!echo&&offset>=key.length&&LineSignal.reaction(before,after);
        }
    }
    public byte[] send(byte[] frame){
        if(closed)return frame;
        if(LineSignal.rms(frame)>170)tx++;
        if(!menu||offset<0||offset>=key.length)return frame;
        byte[] replacement=new byte[frame.length];
        int n=Math.min(frame.length,key.length-offset);
        System.arraycopy(key,offset,replacement,0,n);offset+=n;
        return replacement;
    }
    public boolean eligible(){return !closed&&played&&rx>=18&&tx>=9&&(!menu||reacted);}
}
