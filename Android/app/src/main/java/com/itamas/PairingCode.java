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
}
