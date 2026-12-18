"""Portable regression checks. JDK 21 runs these without an Android SDK."""
from pathlib import Path
import tempfile,subprocess,re
root=Path(__file__).resolve().parents[1]
a=root/'Android/app/src/main/java/com/itamas'
with tempfile.TemporaryDirectory() as d:
 p=Path(d)/'Checks.java'
 src = '''
class Checks {
 static void check(boolean ok){if(!ok)throw new AssertionError();}
 public static void main(String[] args) throws Exception {
  var tasks=new java.util.ArrayDeque<Runnable>();
  int[] count={0};
  check(!TelecomInvocation.run(tasks::add,()->count[0]++,15).isEmpty());
  tasks.remove().run();check(count[0]==0);
  check(TelecomInvocation.run(Runnable::run,()->count[0]++,100).isEmpty() && count[0]==1);
  check(!TelecomInvocation.run(Runnable::run,()->{throw new IllegalStateException();},100).isEmpty());
  for(int n=0;n<100;n++){
   Call c=new Call(), other=new Call();
   String id=CallRepository.add(c); CallRepository.add(other);
   check(CallRepository.idForAction("end").isEmpty());
   c.state=Call.STATE_ACTIVE;
   check(!CallRepository.execute(null,new AgentCommand("r","reject",id,"")).success);
   check(c.state==Call.STATE_ACTIVE);
   check(CallRepository.execute(null,new AgentCommand("d","dtmf",id,"1")).success);
   check(CallRepository.execute(null,new AgentCommand("d","dtmf",id,"2")).success);
   Handler.drain();check(c.digits.equals("1-2-"));
   check(CallRepository.execute(null,new AgentCommand("e","end",id,"")).success);
   check(other.state==Call.STATE_RINGING);
   CallRepository.remove(c);
   check(!CallRepository.execute(null,new AgentCommand("e","end",id,"")).success);
   check(CallRepository.execute(null,new AgentCommand("r","reject",CallRepository.id(other),"")).success);
   CallRepository.remove(other);
  }
  System.out.println("PASS: delayed commands, exceptions and 100 simulated two-call/DTMF cycles");
 }
}
class Call {
 static final int STATE_ACTIVE=1,STATE_RINGING=2,STATE_DISCONNECTED=3,STATE_DISCONNECTING=4,STATE_HOLDING=5,STATE_CONNECTING=6,STATE_DIALING=7,STATE_SELECT_PHONE_ACCOUNT=8;
 int state=STATE_RINGING; String digits="";
 int getState(){return state;} void disconnect(){state=STATE_DISCONNECTED;}
 void reject(boolean x,String y){disconnect();} void answer(int x){state=STATE_ACTIVE;}
 void playDtmfTone(char c){digits+=c;} void stopDtmfTone(){digits+="-";}
 Details getDetails(){return null;}
 static class Details {
 static int DIRECTION_OUTGOING=1;
 long getConnectTimeMillis(){return 0;}int getCallDirection(){return 0;}
 Uri getHandle(){return null;}Object getAccountHandle(){return null;}
 }
}
class Context { <T>T getSystemService(Class<T> c){return null;} }
class Uri {static Uri parse(String s){return null;}String getSchemeSpecificPart(){return "";}}
class VideoProfile {static int STATE_AUDIO_ONLY=0;}
class SystemClock {static long elapsedRealtime(){return 100;} static long uptimeMillis(){return Handler.now;}}
class Looper {static Looper myLooper(){return null;} static Looper getMainLooper(){return new Looper();}}
class Handler {
 static long now=0;
 static java.util.TreeMap<Long,Runnable> q=new java.util.TreeMap<>();
 Handler(Looper l){} boolean post(Runnable r){r.run();return true;}
 boolean postAtTime(Runnable r,long t){q.put(t,r);return true;}
 static void drain(){while(!q.isEmpty()){now=q.firstKey();q.pollFirstEntry().getValue().run();}}
}
class TelecomManager {void placeCall(Uri u,Object o){}}
class PhoneNumberUtils {static boolean compare(String a,String b){return false;}}
class DefaultCallAccount {static int slotIndex(Context c,Object a){return 0;}static Object dialExtras(Context c,String s){return null;}}
class iTamasInCallService {static void reassertAudioSilence(){}}
'''
 for f in ['CallRepository','AgentCommand','TelecomInvocation','EarlyMediaLeases']:
  s=(a/(f+'.java')).read_text()
  src+=re.sub('^(package|import) .*?;','',s,flags=re.M).replace('public final class','final class').replace('android.os.','').replace('android.telephony.','')
 p.write_text('import java.util.*;import java.util.concurrent.*;import java.util.concurrent.atomic.*;import java.util.function.*;\n'+src)
 subprocess.run(['java',str(p)],check=True)
