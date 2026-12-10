package com.itamas;

import android.content.Context;

public final class AgentClient {
    public record ForwardResponse(int status, String payload) {}

    private final StandaloneAgentGateway standalone;

    public AgentClient(Context context) {
        this.standalone = StandaloneAgentGateway.get(context.getApplicationContext());
    }

    public String status() throws Exception {
        return standalone.status();
    }

    public String health() throws Exception {
        return standalone.health();
    }

    public String pushStatus() throws Exception {
        return standalone.pushStatus();
    }

    public String sendHeartbeat() throws Exception {
        return "{\"accepted\":false,\"local_only\":true}";
    }

    public String debugSnapshot() throws Exception {
        return standalone.debugSnapshot();
    }

    public String nextCommand() {
        return "";
    }

    public void sendEvent(String json) throws Exception {
        standalone.sendCallEvent(json);
    }

    public void sendSMSEvent(String json) throws Exception {
        standalone.sendSMSEvent(json);
    }

    public void sendResult(String id, boolean success, String error) {}

    public void sendResult(String id, boolean success, String error, int segments) {}

    public String registerPairing(String registrationJSON) throws Exception {
        return standalone.registerPairing(registrationJSON);
    }

    public PureLocalModeCoordinator.Status localModeStatus() {
        throw new IllegalStateException("standalone_has_no_avf");
    }

    public PureLocalModeCoordinator.Status setLocalMode(PureLocalModeProof.Command command) {
        throw new IllegalStateException("standalone_has_no_avf");
    }

    public ForwardResponse forwardLocal(String method, String path, String body) throws Exception {
        return standalone.forward(method, path, body);
    }
}
