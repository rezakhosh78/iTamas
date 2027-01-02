package com.itamas;

import android.os.Build;
import android.telecom.Call;
import android.telecom.TelecomManager;
import android.content.Context;

public final class Hanofer {
    public static boolean matches(int api, String model, String fingerprint, boolean arm64) {
        return api == 27 && arm64 && "hanofer 5300 4G".equals(model)
            && "alps/full_k37mv1_64_bsp/k37mv1_64_bsp:12/O11019/1721448493:user/test-keys".equals(fingerprint);
    }
    public static boolean supported() {
        return matches(Build.VERSION.SDK_INT, Build.MODEL, Build.FINGERPRINT,
                android.os.Process.is64Bit() && Build.SUPPORTED_64_BIT_ABIS.length > 0
                && "arm64-v8a".equals(Build.SUPPORTED_64_BIT_ABIS[0]));
    }
    public static void requireDevice() {
        if (!supported())
            throw new SecurityException("Requires Hanofer 5300 4G API 27 arm64 O11019/1721448493");
    }
    public static void requireRoot() {
        requireDevice();
        if (android.os.Process.myUid()!=0 || !"1".equals(System.getenv("ITAMAS_SU_LAUNCH")))
            throw new SecurityException("Hanofer requires explicit root authorization");
    }
    static boolean dialer(Context c) {
        TelecomManager t=c.getSystemService(TelecomManager.class);
        return t!=null && c.getPackageName().equals(t.getDefaultDialerPackage());
    }
    private static final java.util.WeakHashMap<Call,Boolean> incoming=new java.util.WeakHashMap<>();
    static synchronized boolean incoming(Call c) {
        if (c==null) return false;
        if(c.getState()==Call.STATE_RINGING) incoming.put(c,true);
        return Boolean.TRUE.equals(incoming.get(c));
    }
    static int slot(int sub) {
        try {
            Class<?> type=android.telephony.SubscriptionManager.class;
            for(String name:new String[]{"getSlotIndex","getSlotId"}) {
                try {return (Integer)type.getMethod(name,int.class).invoke(null,sub);}
                catch(NoSuchMethodException ignored){}
            }
        } catch(Exception ignored){}
        return -1;
    }
}
