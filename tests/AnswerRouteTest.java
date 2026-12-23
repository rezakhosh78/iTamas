package com.itamas;

import java.util.ArrayList;
import java.util.List;

// Run with tests/run-answer-route.sh using JDK 17+.
public class AnswerRouteTest {
    public static void main(String[] args) throws Exception {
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
