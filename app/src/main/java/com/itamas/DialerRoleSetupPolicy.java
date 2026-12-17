package com.itamas;

/** Chooses the next user-visible or privileged step for acquiring the dialer role. */
final class DialerRoleSetupPolicy {
    enum Action { COMPLETE, ITAMAS, SYSTEM_ROLE, SETTINGS }

    private DialerRoleSetupPolicy() {}

    static Action initial(boolean roleHeld, boolean itamasAuthorized) {
        if (roleHeld) return Action.COMPLETE;
        return itamasAuthorized ? Action.ITAMAS : Action.SYSTEM_ROLE;
    }

    static Action afterSystemRequest(boolean roleHeld, boolean itamasAvailable) {
        if (roleHeld) return Action.COMPLETE;
        return itamasAvailable ? Action.ITAMAS : Action.SETTINGS;
    }

    static Action afterPrivilegedAttempt(boolean roleHeld) {
        return roleHeld ? Action.COMPLETE : Action.SETTINGS;
    }
}
