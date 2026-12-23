package com.itamas;

import java.util.ArrayList;
import java.util.List;

// Run with tests/run-answer-route.sh using JDK 17+.
public class AnswerRouteTest {
    public static void main(String[] args) throws Exception {
        class BuiltIns implements CallOutputPolicyMute.Api {
            int ear = 4, speaker = 7;
            boolean failRead;
            public int index(int device) throws Exception {
                if (failRead) throw new java.io.IOException("no snapshot");
                return device == 1 ? ear : speaker;
            }
            public void set(int device, int index, boolean muted) {
                if (device == 1) ear = index;
                else if (device == 2) speaker = index;
                else throw new AssertionError("non-local sink");
            }
            void expect(int a, int b) {
                if (ear != a || speaker != b) throw new AssertionError(ear + "/" + speaker);
            }
        }
        var api = new BuiltIns();
        var standby = new StandbyCallOutput();
        api.failRead = true;
        try { standby.refresh(true, false, api); throw new AssertionError(); }
        catch (java.io.IOException expected) { api.expect(4, 7); }
        api.failRead = false;
        standby.refresh(true, false, api);
        api.expect(0, 0);
        api.ear = 6; // a route reset during ringing
        standby.refresh(true, false, api);
        api.expect(0, 0);
        var remote = new CallOutputPolicyMute(api);
        remote.prepare(false);
        remote.apply();
        remote.restore();
        api.expect(0, 0);
        standby.restore(); // explicit Android answer
        api.expect(4, 7);
        api.speaker = 5; // a volume adjustment during that call
        standby.refresh(true, false, api);
        api.expect(0, 0);
        standby.refresh(false, false, api); // local Telecom mode
        api.expect(4, 5);
        standby.refresh(true, false, api);
        standby.restore(); // app socket closed
        standby.restore();
        api.expect(4, 5);
        System.out.println("PASS standby, remote, local, volume changes and shutdown");
        var calls = new java.util.concurrent.atomic.AtomicInteger();
        var cancelled = new IncomingAnswerDispatch(calls::incrementAndGet);
        cancelled.cancel();
        cancelled.release();
        if (calls.get() != 0) throw new AssertionError("late callback after cancellation");
        var workers = java.util.concurrent.Executors.newFixedThreadPool(2);
        try {
            for (int i = 1; i <= 1000; i++) {
                var dispatch = new IncomingAnswerDispatch(calls::incrementAndGet);
                var start = new java.util.concurrent.CountDownLatch(1);
                java.util.concurrent.Callable<Void> completion = () -> {
                    start.await();
                    dispatch.release();
                    return null;
                };
                var deadline = workers.submit(completion);
                var routing = workers.submit(completion);
                start.countDown();
                deadline.get();
                routing.get();
                if (calls.get() != i) throw new AssertionError("lost or duplicate answer");
            }
        } finally { workers.shutdownNow(); }
        var stalled = new IncomingAnswerDispatch(calls::incrementAndGet);
        stalled.release();  // Deadline alone, then a late callback.
        stalled.release();
        if (calls.get() != 1001) throw new AssertionError("deadline did not release answer");
        System.out.println("PASS cancellation, deadline and 1000 competing completions");
        var requests = new ArrayList<String>();
        var fake = new PrivilegedBridgeCoordinator.Transport() {
            public String startBridge() { return "ready"; }
            public String status() { return "ready"; }
            public String setLocalOutputMuted(boolean target) { throw new AssertionError(); }
            public String setLocalOutputMuted(boolean target, String transport, String policy) {
                requests.add(target ? policy : "restore");
                return "ok";
            }
        };
        var controller = new PrivilegedBridgeCoordinator();
        controller.connect(fake);
        controller.setLocalOutputMuted(true, "voble", false, false, true);
        controller.setLocalOutputMuted(true, "voble", true, true, false);
        controller.disconnect();
        controller.connect(fake);
        controller.setLocalOutputMuted(true, "voble", false, false, true);
        controller.setLocalOutputMuted(false, "voble");
        controller.setLocalOutputMuted(true, "vowlan", true, true, false);
        controller.setLocalOutputMuted(true, "vowlan", true, false, false);
        controller.setLocalOutputMuted(false, "vowlan");
        if (!requests.equals(List.of("mute_ringing","mute_answer","mute","mute_ringing","restore",
                "mute_answer","mute","restore"))) throw new AssertionError(requests);
        System.out.println("PASS " + requests);
    }
}
