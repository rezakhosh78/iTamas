package com.itamas;
final class PairingCode {
    static String normalize(String input) {
        if (input == null) return null;
        StringBuilder digits = new StringBuilder();
        for (int i = 0; i < input.length(); i++) {
            char c = input.charAt(i);
            if (Character.isWhitespace(c)) continue;
            int digit = Character.digit(c, 10);
            if (digit < 0) return null;
            digits.append((char) ('0' + digit));
        }
        return digits.length() == 6 ? digits.toString() : null;
    }

    /**
     * Parses a Wireless Debugging connect port (e.g. "39421" or "192.168.1.5:39421" or Persian digits).
     * Returns -1 if invalid.
     */
    static int normalizePort(String input) {
        if (input == null) return -1;
        String s = input.trim();
        int colon = s.lastIndexOf(':');
        if (colon >= 0 && colon + 1 < s.length()) {
            s = s.substring(colon + 1).trim();
        }
        StringBuilder digits = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (Character.isWhitespace(c)) continue;
            int digit = Character.digit(c, 10);
            if (digit < 0) return -1;
            digits.append((char) ('0' + digit));
        }
        if (digits.length() < 4 || digits.length() > 5) return -1;
        try {
            int port = Integer.parseInt(digits.toString());
            return (port >= 1024 && port <= 65535) ? port : -1;
        } catch (NumberFormatException ignored) {
            return -1;
        }
    }
}
