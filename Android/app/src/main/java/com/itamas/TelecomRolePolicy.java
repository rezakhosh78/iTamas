package com.itamas;

public final class TelecomRolePolicy {
    private TelecomRolePolicy() {}

    public static boolean requiresDialerRole(String action) {
        if (action == null) return false;
        return switch (action) {
            case "answer", "reject", "end", "dtmf" -> true;
            default -> false;
        };
    }

    public static boolean canExecuteCallCommand(boolean dialerRoleHeld, String action) {
        return !requiresDialerRole(action) || dialerRoleHeld;
    }
}
