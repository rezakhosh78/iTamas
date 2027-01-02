package com.itamas.bridge;

import android.content.Context;
import android.media.*;
import android.os.Process;
import android.os.SystemClock;
import com.itamas.Hanofer;
import java.io.*;
import java.net.Socket;
import java.lang.reflect.*;
import java.util.concurrent.TimeUnit;

// MediaTek routing adapted from EZcall, see assets/licenses/EZcall.txt. Only active on the verified 5300 ROM.
final class HanoferAudio implements AutoCloseable {
    private static final int RATE=16000, PCM=AudioFormat.ENCODING_PCM_16BIT;
    private static final int OUT=AudioFormat.CHANNEL_OUT_MONO;
    private final Socket socket;
    private final AudioManager audio;
    private final BridgeStats stats;
    private final Method active, pid, set;
    private final File helper;
    private AudioRecord record;
    private AudioTrack track;
    private java.lang.Process guard;
    private volatile boolean closed;
    private boolean touched;
    private Thread shutdown;

    private HanoferAudio(Socket s, BridgeStats stats, Context ctx) throws Exception {
        this.socket=s;
        this.stats=stats;
        audio=ctx.getSystemService(AudioManager.class);
        active=AudioPlaybackConfiguration.class.getMethod("isActive");
        pid=AudioPlaybackConfiguration.class.getMethod("getClientPid");
        set=Class.forName("android.media.AudioSystem").getMethod("setParameters",String.class);
        helper=new File(ctx.getApplicationInfo().nativeLibraryDir,"libitamas_gain.so").getCanonicalFile();
        if(!helper.getPath().startsWith("/data/app/") || !helper.canExecute())
            throw new IOException("Hanofer mixer helper unavailable");
    }
    static Context context() throws Exception {
        Hanofer.requireRoot();
        Class<?> at=Class.forName("android.app.ActivityThread");
        Object thread=at.getMethod("currentActivityThread").invoke(null);
        if(thread==null) thread=at.getMethod("systemMain").invoke(null);
        Context system=(Context)at.getMethod("getSystemContext").invoke(thread);
        Context ctx=system.createPackageContext("com.itamas",0);
        if(!ctx.getApplicationInfo().sourceDir.equals(System.getenv("CLASSPATH")))
            throw new SecurityException("Stale APK");
        return ctx;
    }
    // Only the installed app can open a root media session. Check the client end
    // of the established loopback pair before allowing any session eviction.
    static void authorize(Socket s,Context ctx) throws IOException {
        if(!s.getInetAddress().isLoopbackAddress()) throw new SecurityException();
        int uid=ctx.getApplicationInfo().uid;
        for(String path:new String[]{"/proc/net/tcp6","/proc/net/tcp"}) {
            try(BufferedReader r=new BufferedReader(new FileReader(path))) {
                String line;
                while((line=r.readLine())!=null) {
                    String[] f=line.trim().split("\\s+");
                    if(f.length<8 || !"01".equals(f[3]) || !Integer.toString(uid).equals(f[7])) continue;
                    if(endpoint(f[1],s.getPort()) && endpoint(f[2],s.getLocalPort())) return;
                }
            } catch(FileNotFoundException ignored){}
        }
        throw new SecurityException("Unverified PCM client");
    }
    private static boolean endpoint(String value,int port) {
        String suffix=String.format(java.util.Locale.US,":%04X",port);
        return value.equals("0100007F"+suffix) || value.equals("0000000000000000FFFF00000100007F"+suffix);
    }
    private void exclusive(boolean playing) throws Exception {
        if(audio.getMode()!=AudioManager.MODE_IN_CALL) throw new IOException("No active modem call");
        int count=0;
        for(AudioPlaybackConfiguration p:audio.getActivePlaybackConfigurations()) {
            if(!Boolean.TRUE.equals(active.invoke(p))) continue;
            if((Integer)pid.invoke(p)!=Process.myPid()) throw new IOException("Other media playing");
            count++;
        }
        if(count!=(playing?1:0)) throw new IOException("Unexpected player count");
    }
    private void mute(String key,int v) throws Exception {
        if((Integer)set.invoke(null,"Set_"+key+"_Mute="+v)!=0) throw new IOException(key);
    }
    private void reset(String key,int v) {
        for(int i=0;i<3;i++) try { mute(key,v); return; } catch(Exception ignored){}
        System.err.println("5300 restore failed "+key);
    }
    private synchronized void open() throws Exception {
        long until=SystemClock.elapsedRealtime()+900;
        while(audio.getMode()!=AudioManager.MODE_IN_CALL && SystemClock.elapsedRealtime()<until) Thread.sleep(25);
        exclusive(false);
        AudioAttributes a=new AudioAttributes.Builder().build();
        Field source=AudioAttributes.class.getDeclaredField("mSource");
        source.setAccessible(true);
        source.setInt(a,MediaRecorder.AudioSource.VOICE_DOWNLINK);
        AudioFormat fmt=new AudioFormat.Builder().setSampleRate(RATE).setEncoding(PCM)
            .setChannelMask(AudioFormat.CHANNEL_IN_MONO).build();
        record=AudioRecord.class.getConstructor(AudioAttributes.class,AudioFormat.class,int.class,int.class)
            .newInstance(a,fmt,8192,0);
        int min=AudioTrack.getMinBufferSize(RATE,OUT,PCM);
        if(min<=0) throw new IOException("Unsupported playback");
        track=new AudioTrack(AudioManager.STREAM_MUSIC,RATE,OUT,PCM,Math.max(1920,min),AudioTrack.MODE_STREAM);
        if(record.getState()!=AudioRecord.STATE_INITIALIZED || track.getState()!=AudioTrack.STATE_INITIALIZED)
            throw new IOException("Modem initialization failed");
        guard=new ProcessBuilder(helper.getPath()).start();
        long deadline=SystemClock.elapsedRealtime()+750;
        while(guard.isAlive() && guard.getInputStream().available()==0 && SystemClock.elapsedRealtime()<deadline)
            Thread.sleep(10);
        if(!guard.isAlive() || guard.getInputStream().available()==0 || guard.getInputStream().read()!='R')
            throw new IOException("Unverified PGA controls");
        exclusive(false);
        shutdown=new Thread(this::close,"5300-restore");
        Runtime.getRuntime().addShutdownHook(shutdown);
        touched=true;
        mute("SpeechCall_DL",1);
        mute("SpeechCall_UL",1);
        mute("BGS_DL",1);
        record.startRecording();
        track.play();
        if(record.getRecordingState()!=AudioRecord.RECORDSTATE_RECORDING ||
            track.getPlayState()!=AudioTrack.PLAYSTATE_PLAYING) throw new IOException("Inactive endpoints");
        if(track.write(new short[640],0,640,AudioTrack.WRITE_NON_BLOCKING)<0)
            throw new IOException("Cannot prime output");
        long readyBy=SystemClock.elapsedRealtime()+250;
        while(true) {
            try { exclusive(true); break; }
            catch(IOException e) {
                if(SystemClock.elapsedRealtime()>=readyBy) throw e;
                Thread.sleep(10);
            }
        }
        mute("BGS_UL",0);
    }
    static void stream(Socket s,Context c,BridgeStats stats,BridgeSessionGate gate) throws Exception {
        try(HanoferAudio h=new HanoferAudio(s,stats,c)) {
            gate.registerEvictAction(s,h::disconnect);
            h.open();
            s.setSoTimeout(3500);
            BridgeProtocol.writeReady(s.getOutputStream());
            System.err.println("hanofer_5300_ready 16000");
            Thread down=new Thread(h::capture,"5300-rx");
            down.start();
            try {
                DataInputStream input=new DataInputStream(s.getInputStream());
                Pcm5300 codec=new Pcm5300();
                byte[] frame=new byte[BridgeProtocol.FRAME_BYTES];
                short[] out=new short[320];
                while(!h.closed) {
                    input.readFully(frame);
                    h.exclusive(true);
                    codec.expand(frame,out);
                    if(h.track.write(out,0,out.length)!=out.length) throw new IOException("Short TX");
                    stats.recordUplink(frame,frame.length);
                }
            } finally { h.disconnect(); down.join(250); }
        }
    }
    private void capture() {
        short[] in=new short[320];
        byte[] frame=new byte[BridgeProtocol.FRAME_BYTES];
        try {
            OutputStream output=socket.getOutputStream();
            while(!closed) {
                int n=record.read(in,0,in.length);
                if(n!=in.length || !guard.isAlive()) break;
                exclusive(true);
                Pcm5300.reduce(in,frame);
                stats.recordDownlink(frame,frame.length);
                output.write(frame);
            }
        } catch(Exception e) { System.err.println("5300 RX stopped "+e.getClass().getSimpleName()); }
        finally { disconnect(); }
    }
    private void disconnect() {
        closed=true;
        try { socket.close(); } catch(IOException ignored){}
    }
    @Override public synchronized void close() {
        if(shutdown!=null) {
            try { Runtime.getRuntime().removeShutdownHook(shutdown); } catch(IllegalStateException ignored){}
            shutdown=null;
        }
        disconnect();
        if(touched) { reset("BGS_UL",1); reset("BGS_DL",0); }
        if(track!=null) try { track.release(); } catch(RuntimeException ignored){}
        if(record!=null) try { record.release(); } catch(RuntimeException ignored){}
        if(guard!=null) {
            try { guard.getOutputStream().close(); guard.waitFor(350,TimeUnit.MILLISECONDS); }
            catch(Exception ignored){}
        }
        if(touched) { reset("SpeechCall_UL",0); reset("SpeechCall_DL",0); touched=false; }
    }
}
