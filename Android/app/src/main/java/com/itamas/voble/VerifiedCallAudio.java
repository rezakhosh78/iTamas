package com.itamas.voble;

import java.io.*;
import java.net.InetSocketAddress;
import com.itamas.AudioCalibration;
import com.itamas.RuntimeMode;
import com.itamas.BridgeLog;
import android.content.Context;

/** A real call takes an immutable snapshot. No automatic PCM hello on calibrated phones. */
public final class VerifiedCallAudio implements VoBLEPCMBridgeSession.Duplex {
    interface Opener { VoBLEPCMBridgeSession open(int id) throws IOException; }
    private final int[] plan;
    private final Opener opener;
    private volatile VoBLEPCMBridgeSession current;
    private volatile boolean closed;
    private int index;
    private volatile long lastSpeech;
    private int quietBytes;

    public static boolean required(Context context){
        return android.os.Build.VERSION.SDK_INT>=33 && RuntimeMode.isStandalone(context);
    }
    public static boolean missing(Context context){
        return required(context) && AudioCalibration.saved(context)==0;
    }
    public static VoBLEPCMBridgeSession open(Context context,InetSocketAddress address,boolean incoming) throws IOException {
        if(!required(context))return VoBLEPCMBridgeSession.open(address,VoBLEPCMBridgeSession.socketConnector(),false,incoming);
        int[] routes=AudioCalibration.plan(context);
        boolean[] strong=new boolean[74];
        int[] methods=new int[74];
        for(int id:routes){
            strong[id]=AudioCalibration.reinforced(context,id);
            methods[id]=AudioCalibration.savedMute(context,id);
        }
        return openPlan(address,incoming,routes,strong,methods);
    }

    // Pin one candidate until an explicit answer. All audio I/O, guards, transport
    // and device settings are shared with an outgoing call on that same route.
    static VoBLEPCMBridgeSession candidate(InetSocketAddress address,int id,boolean strong,int method) throws IOException {
        if(id<1 || id>73)throw new IOException("Invalid candidate");
        boolean[] guards=new boolean[74];
        int[] methods=new int[74];
        guards[id]=strong;
        methods[id]=method;
        return openPlan(address,false,new int[]{id},guards,methods);
    }

    private static VoBLEPCMBridgeSession openPlan(InetSocketAddress address,boolean incoming,
            int[] routes,boolean[] strong,int[] methods) throws IOException {
        return VoBLEPCMBridgeSession.wrap(new VerifiedCallAudio(routes,id->{
            BridgeLog.info("call_audio_profile profile="+id+" mute_method="+methods[id]+" incoming="+incoming);
            return VoBLEPCMBridgeSession.open(address,VoBLEPCMBridgeSession.verifiedConnector(),false,incoming,id,false,strong[id],methods[id]);
        }));
    }
    VerifiedCallAudio(int[] routes,Opener opener) throws IOException {
        this.plan=routes.clone();
        this.opener=opener;
        if(plan.length==0) throw new IOException("audio_route_test_required");
        for(int id:plan)if(id<1 || id>73)throw new IOException("Invalid verified route");
        advance(null,null);
    }
    // Only the receive pump opens sockets. Closing the old socket also releases blocked writes.
    private void advance(VoBLEPCMBridgeSession old,IOException failure) throws IOException {
        synchronized(this){
            if(closed)throw new IOException("Call closed");
            current=null;
        }
        if(old!=null)try{old.close();}catch(IOException ignored){}
        while(index<plan.length && !closed){
            int id=plan[index++];
            VoBLEPCMBridgeSession next;
            try { next=opener.open(id); }
            catch(java.net.ConnectException offline){throw offline;}
            catch(IOException unavailable){failure=unavailable;continue;}
            synchronized(this){
                if(closed){next.close();throw new IOException("Call closed");}
                quietBytes=0;lastSpeech=0;
                current=next;
            }
            return;
        }
        throw new IOException("Verified routes exhausted",failure);
    }
    private static boolean signal(byte[] data,int pos,int n,int threshold){
        for(int i=pos;i+1<pos+n;i+=2)
            if(Math.abs((data[i]&255)|(data[i+1]<<8))>threshold)return true;
        return false;
    }
    public InputStream input(){
        return new InputStream(){
            public int read() throws IOException{
                byte[] one=new byte[1];return read(one,0,1)<0?-1:one[0]&255;
            }
            public int read(byte[] b,int off,int len)throws IOException{
                if(len==0)return 0;
                while(!closed){
                    VoBLEPCMBridgeSession source=current;
                    if(source==null)throw new IOException("No verified route");
                    try{
                        int n=source.input().read(b,off,len);
                        if(n<0)throw new EOFException();
                        if(index<plan.length){
                            if(signal(b,off,n,3)) quietBytes=0;
                            else quietBytes=Math.min(48000,quietBytes+n);
                            long speech=lastSpeech;
                            if(quietBytes>=48000 && speech!=0 && System.nanoTime()-speech<1_500_000_000L)
                                throw new IOException("No return audio during speech");
                        }
                        return n;
                    } catch(IOException broken){advance(source,broken);}
                }
                return -1;
            }
        };
    }
    public OutputStream output(){
        return new OutputStream(){
            public void write(int v)throws IOException{write(new byte[]{(byte)v},0,1);}
            public void write(byte[] b,int off,int len)throws IOException{
                if(closed)throw new IOException("Call closed");
                VoBLEPCMBridgeSession source=current;
                if(source==null)return;
                if(signal(b,off,len,255))lastSpeech=System.nanoTime();
                try{source.output().write(b,off,len);}
                catch(IOException failed){
                    // Wake the reader to perform the one shared transition.
                    try{source.close();}catch(IOException ignored){}
                    if(closed)throw failed;
                }
            }
        };
    }
    public synchronized void close()throws IOException{
        closed=true;
        if(current!=null)current.close();
        current=null;
    }
}
