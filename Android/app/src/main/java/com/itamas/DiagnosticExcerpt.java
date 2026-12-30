package com.itamas;

final class DiagnosticExcerpt {
    static final int LIMIT = 32000;
    static String forClipboard(String text) {
        if (text.length() <= LIMIT) return text;
        int offset=text.length()-LIMIT+64;
        if(Character.isLowSurrogate(text.charAt(offset))) offset++;
        return "[… latest log entries …]\n"+text.substring(offset);
    }
}
