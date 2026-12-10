package com.itamas;

/** Android SmsManager sent-result codes, including the hidden RIL/modem range. */
final class SMSResultCode {
    private SMSResultCode() {}

    static String describe(int code) {
        return switch (code) {
            case -1 -> "Unknown (-1)";
            case 0 -> "Success (0)";
            case 1 -> "Common failure (1)";
            case 2 -> "Radio shut down (2)";
            case 3 -> "the Air PDU (3)";
            case 4 -> "No service (4)";
            case 5 -> "Exceeding the Limit (5)";
            case 6 -> "FDN check failure (6)";
            case 7 -> "Short yards not allowed (7)";
            case 8 -> "Short yards are permanently rejected (8)";
            case 9 -> "Radio not available (9)";
            case 10 -> "Network Denial (10)";
            case 11 -> "Parameter is invalid (11)";
            case 12 -> "Status is invalid (12)";
            case 13 -> "Lack of memory (13)";
            case 14 -> "Text message format is invalid (14)";
            case 15 -> "System Error (15)";
            case 16 -> "Modem Error (16)";
            case 17 -> "Network Error (17)";
            case 18 -> "Error in coding (18)";
            case 19 -> "SMSC address is invalid (19)";
            default -> "Unknown (" + code + ")";
        };
    }

    static boolean isModemError(int code) {
        return code == 16;
    }
}
