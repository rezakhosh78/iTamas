package com.itamas.voble;

import com.itamas.LineTrial;
import java.io.*;
import java.util.concurrent.*;
import java.util.function.BooleanSupplier;

/** One BLE session, replaceable local PCM sockets. Never own or disconnect Telecom. */
final class SweepPCM implements VoBLEPCMBridgeSession.Duplex {
    interface Factory { VoBLEPCMBridgeSession open(int mode) throws IOException; }
    private final Factory factory;
    private final BooleanSupplier allowed;
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private final LineTrial root;
    private volatile LineTrial requested;
    private volatile VoBLEPCMBridgeSession live;
    private volatile boolean ended,fatal;
    private volatile boolean finalRoute;
    SweepPCM(LineTrial root, Factory factory, BooleanSupplier allowed){
        this.root=root;this.factory=factory;this.allowed=allowed;
        root.change=this::select;
        if(root.closed)select(null);
    }
    private static void release(VoBLEPCMBridgeSession p){
        if(p!=null)try{p.close();}catch(IOException ignored){}
    }
    private synchronized void select(LineTrial target){
        if(ended||finalRoute)return;
        finalRoute=target==null;
        requested=target;
        root.current=null;
        if(target!=null)target.started=System.nanoTime();
        worker.execute(()->{
            if(ended||requested!=target)return;
            VoBLEPCMBridgeSession old=live;live=null;release(old);
            if(ended||requested!=target)return;
            if(!allowed.getAsBoolean()){if(target==null)fatal=true;else target.failed=true;return;}
            try{
                VoBLEPCMBridgeSession p=factory.open(target==null?0:target.mode);
                synchronized(this){
                    if(ended||requested!=target||!allowed.getAsBoolean()){release(p);return;}
                    if(target!=null){target.opened=System.nanoTime();root.current=target;}
                    live=p;
                }
            }catch(Exception e){
                if(target!=null)target.failed=true;else fatal=true;
            }
        });
    }
    private synchronized void failed(VoBLEPCMBridgeSession p){
        if(live!=p)return;
        if(finalRoute)fatal=true;
        else if(requested!=null)requested.failed=true;
        live=null;root.current=null;release(p);
    }
    public InputStream input(){return new InputStream(){
        public int read()throws IOException{byte[] b=new byte[1];return read(b,0,1)<0?-1:b[0]&255;}
        public int read(byte[] b,int off,int len)throws IOException{
            if(ended||fatal)return -1;
            var p=live;
            if(p!=null)try{
                new DataInputStream(p.input()).readFully(b,off,len);
                if(p==live){
                    LineTrial t=root.current;
                    if(t!=null&&!t.closed && off==0&&len==b.length)t.receive(b);
                    return len;
                }
            }catch(IOException e){failed(p);}
            java.util.Arrays.fill(b,off,off+len,(byte)0);
            try{Thread.sleep(Math.max(1,len/16));}catch(InterruptedException e){throw new InterruptedIOException();}
            return len;
        }
    };}
    public OutputStream output(){return new OutputStream(){
        public void write(int v)throws IOException{write(new byte[]{(byte)v},0,1);}
        public void write(byte[] b,int off,int len)throws IOException{
            if(ended||fatal)throw new EOFException();
            var p=live;
            if(p==null)return;
            LineTrial t=root.current;
            try{
                if(p==live)p.output().write(t!=null&&!t.closed&&off==0&&len==b.length?t.send(b):b,off,len);
            }catch(IOException e){failed(p);}
        }
    };}
    public synchronized void close(){
        ended=true;root.current=null;root.change=null;worker.shutdownNow();release(live);live=null;
    }
}
