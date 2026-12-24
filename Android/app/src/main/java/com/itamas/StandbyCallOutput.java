package com.itamas;

/** Serialized by the service's audio worker. Never change global gain or attach
 * a virtual device in standby. A per-call policy can temporarily own the sinks. */
final class StandbyCallOutput {
    private CallOutputPolicyMute saved;

    void refresh(boolean idleOrRinging, boolean originalMuted, CallOutputPolicyMute.Api api)
            throws Exception {
        if (!idleOrRinging) {
            restore();
            return;
        }
        if (saved == null) {
            CallOutputPolicyMute candidate = new CallOutputPolicyMute(api);
            candidate.prepare(originalMuted);
            saved = candidate;
        }
        if (!saved.applied() || api.index(1) != 0 || api.index(2) != 0) saved.apply();
    }

    void restore() throws Exception {
        if (saved != null) {
            saved.restore();
            saved = null;
        }
    }

    boolean armed() { return saved != null && saved.applied(); }
}
