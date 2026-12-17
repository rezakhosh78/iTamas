package com.itamas;

import android.graphics.Bitmap;
import android.graphics.Color;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/**
 * Zero-dependency ISO/IEC 18004 QR Code encoder (Byte mode, ECC Level L, Versions 1..10, up to 271 UTF-8 bytes).
 * Produces crisp monochrome Bitmaps for pairing Android Remote Server settings with iPhone.
 */
final class QRCodeGenerator {
    private static final int[] GF_EXP = new int[512];
    private static final int[] GF_LOG = new int[256];

    // [version, totalCW, ecPerBlock, g1Blocks, g1DataCW, g2Blocks, g2DataCW]
    private static final int[][] SPECS_L = {
            null,
            {1,   26,  7, 1,  19, 0,  0},
            {2,   44, 10, 1,  34, 0,  0},
            {3,   70, 15, 1,  55, 0,  0},
            {4,  100, 20, 1,  80, 0,  0},
            {5,  134, 26, 1, 108, 0,  0},
            {6,  172, 18, 2,  68, 0,  0},
            {7,  196, 20, 2,  78, 0,  0},
            {8,  242, 24, 2,  97, 0,  0},
            {9,  292, 30, 2, 116, 0,  0},
            {10, 346, 18, 2,  68, 2, 69},
    };

    private static final int[][] ALIGNMENTS = {
            null,
            {},
            {6, 18},
            {6, 22},
            {6, 26},
            {6, 30},
            {6, 34},
            {6, 22, 38},
            {6, 24, 42},
            {6, 26, 46},
            {6, 28, 50},
    };

    static {
        int x = 1;
        for (int i = 0; i < 255; i++) {
            GF_EXP[i] = x;
            GF_LOG[x] = i;
            x <<= 1;
            if ((x & 0x100) != 0) x ^= 0x11D;
        }
        for (int i = 255; i < 512; i++) {
            GF_EXP[i] = GF_EXP[i - 255];
        }
    }

    private QRCodeGenerator() {}

    static Bitmap generate(String text, int targetPx) {
        if (text == null || text.isEmpty()) return null;
        try {
            boolean[][] matrix = encode(text);
            int sz = matrix.length;
            int quiet = 4;
            int totalModules = sz + quiet * 2;
            int scale = Math.max(2, targetPx / totalModules);
            int imgSize = totalModules * scale;
            int[] pixels = new int[imgSize * imgSize];
            java.util.Arrays.fill(pixels, Color.WHITE);
            for (int r = 0; r < sz; r++) {
                for (int c = 0; c < sz; c++) {
                    if (!matrix[r][c]) continue;
                    int y0 = (r + quiet) * scale;
                    int x0 = (c + quiet) * scale;
                    for (int dy = 0; dy < scale; dy++) {
                        int rowStart = (y0 + dy) * imgSize + x0;
                        for (int dx = 0; dx < scale; dx++) {
                            pixels[rowStart + dx] = Color.BLACK;
                        }
                    }
                }
            }
            Bitmap bmp = Bitmap.createBitmap(imgSize, imgSize, Bitmap.Config.ARGB_8888);
            bmp.setPixels(pixels, 0, imgSize, 0, 0, imgSize, imgSize);
            return bmp;
        } catch (Throwable ignored) {
            return null;
        }
    }

    private static int gfMul(int a, int b) {
        if (a == 0 || b == 0) return 0;
        return GF_EXP[GF_LOG[a] + GF_LOG[b]];
    }

    private static int[] rsGenerator(int degree) {
        int[] poly = {1};
        for (int i = 0; i < degree; i++) {
            int[] next = new int[poly.length + 1];
            int factor = GF_EXP[i];
            for (int j = 0; j < poly.length; j++) {
                next[j] ^= poly[j];
                next[j + 1] ^= gfMul(poly[j], factor);
            }
            poly = next;
        }
        return poly;
    }

    private static int[] rsRemainder(int[] data, int ecLen) {
        int[] gen = rsGenerator(ecLen);
        int[] rem = new int[ecLen];
        for (int b : data) {
            int factor = b ^ rem[0];
            System.arraycopy(rem, 1, rem, 0, ecLen - 1);
            rem[ecLen - 1] = 0;
            for (int j = 0; j < ecLen; j++) {
                rem[j] ^= gfMul(gen[j + 1], factor);
            }
        }
        return rem;
    }

    private static boolean[][] encode(String text) {
        byte[] raw = text.getBytes(StandardCharsets.UTF_8);
        int[] spec = null;
        for (int v = 1; v <= 10; v++) {
            int[] s = SPECS_L[v];
            int dataCap = s[3] * s[4] + s[5] * s[6];
            int ccBits = v <= 9 ? 8 : 16;
            if (4 + ccBits + raw.length * 8 <= dataCap * 8) {
                spec = s;
                break;
            }
        }
        if (spec == null) throw new IllegalArgumentException("QR payload too long");

        int ver = spec[0];
        int ecLen = spec[2];
        int g1Blocks = spec[3], g1Data = spec[4];
        int g2Blocks = spec[5], g2Data = spec[6];
        int dataCap = g1Blocks * g1Data + g2Blocks * g2Data;
        int ccBits = ver <= 9 ? 8 : 16;

        List<Integer> bits = new ArrayList<>(dataCap * 8);
        appendBits(bits, 0b0100, 4); // Byte mode
        appendBits(bits, raw.length, ccBits);
        for (byte b : raw) appendBits(bits, b & 0xff, 8);
        int remBits = dataCap * 8 - bits.size();
        appendBits(bits, 0, Math.min(4, remBits));
        while ((bits.size() & 7) != 0) bits.add(0);

        int[] dataCw = new int[dataCap];
        int cwIdx = 0;
        for (int i = 0; i < bits.size(); i += 8) {
            int val = 0;
            for (int j = 0; j < 8; j++) val = (val << 1) | bits.get(i + j);
            dataCw[cwIdx++] = val;
        }
        int[] pad = {0xEC, 0x11};
        int pIdx = 0;
        while (cwIdx < dataCap) dataCw[cwIdx++] = pad[pIdx++ & 1];

        List<int[]> blocks = new ArrayList<>();
        List<int[]> ecs = new ArrayList<>();
        int off = 0;
        for (int b = 0; b < g1Blocks; b++) {
            int[] blk = new int[g1Data];
            System.arraycopy(dataCw, off, blk, 0, g1Data);
            off += g1Data;
            blocks.add(blk);
            ecs.add(rsRemainder(blk, ecLen));
        }
        for (int b = 0; b < g2Blocks; b++) {
            int[] blk = new int[g2Data];
            System.arraycopy(dataCw, off, blk, 0, g2Data);
            off += g2Data;
            blocks.add(blk);
            ecs.add(rsRemainder(blk, ecLen));
        }

        int[] interleaved = new int[spec[1]];
        int out = 0;
        int maxD = Math.max(g1Data, g2Data);
        for (int i = 0; i < maxD; i++) {
            for (int[] blk : blocks) {
                if (i < blk.length) interleaved[out++] = blk[i];
            }
        }
        for (int i = 0; i < ecLen; i++) {
            for (int[] ec : ecs) interleaved[out++] = ec[i];
        }

        int size = 17 + 4 * ver;
        boolean[][] modules = new boolean[size][size];
        boolean[][] isFunc = new boolean[size][size];

        drawFinder(modules, isFunc, size, 0, 0);
        drawFinder(modules, isFunc, size, 0, size - 7);
        drawFinder(modules, isFunc, size, size - 7, 0);

        int[] aligns = ALIGNMENTS[ver];
        for (int r : aligns) {
            for (int c : aligns) {
                if (isFunc[r][c]) continue;
                for (int dr = -2; dr <= 2; dr++) {
                    for (int dc = -2; dc <= 2; dc++) {
                        boolean dark = Math.max(Math.abs(dr), Math.abs(dc)) != 1;
                        setFunc(modules, isFunc, size, r + dr, c + dc, dark);
                    }
                }
            }
        }

        for (int i = 8; i < size - 8; i++) {
            setFunc(modules, isFunc, size, 6, i, (i & 1) == 0);
            setFunc(modules, isFunc, size, i, 6, (i & 1) == 0);
        }

        setFunc(modules, isFunc, size, size - 8, 8, true);
        for (int i = 0; i < 9; i++) {
            if (i != 6) {
                isFunc[8][i] = true;
                isFunc[i][8] = true;
            }
        }
        for (int i = 0; i < 8; i++) {
            isFunc[8][size - 1 - i] = true;
            isFunc[size - 1 - i][8] = true;
        }

        if (ver >= 7) {
            int vrem = ver;
            for (int i = 0; i < 12; i++) vrem = (vrem << 1) ^ ((vrem >> 11) * 0x1F25);
            int vbits = (ver << 12) | vrem;
            for (int i = 0; i < 18; i++) {
                boolean dark = ((vbits >> i) & 1) != 0;
                int a = size - 11 + (i % 3);
                int b = i / 3;
                setFunc(modules, isFunc, size, a, b, dark);
                setFunc(modules, isFunc, size, b, a, dark);
            }
        }

        int bitIdx = 0;
        int totalBits = out * 8;
        boolean up = true;
        int col = size - 1;
        while (col > 0) {
            if (col == 6) col--;
            for (int i = 0; i < size; i++) {
                int r = up ? (size - 1 - i) : i;
                for (int dx = 0; dx < 2; dx++) {
                    int c = col - dx;
                    if (!isFunc[r][c]) {
                        boolean dark = false;
                        if (bitIdx < totalBits) {
                            dark = ((interleaved[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1) != 0;
                            bitIdx++;
                        }
                        modules[r][c] = dark;
                    }
                }
            }
            up = !up;
            col -= 2;
        }

        // Mask 0: (r + c) % 2 == 0
        for (int r = 0; r < size; r++) {
            for (int c = 0; c < size; c++) {
                if (!isFunc[r][c] && (((r + c) & 1) == 0)) {
                    modules[r][c] = !modules[r][c];
                }
            }
        }

        // Format info: ECC Level L (01), Mask 0 (000)
        int fmtData = (0b01 << 3);
        int frem = fmtData;
        for (int i = 0; i < 10; i++) frem = (frem << 1) ^ ((frem >> 9) * 0x537);
        int fbits = ((fmtData << 10) | frem) ^ 0x5412;

        for (int i = 0; i < 6; i++) setFunc(modules, isFunc, size, 8, i, ((fbits >> (14 - i)) & 1) != 0);
        setFunc(modules, isFunc, size, 8, 7, ((fbits >> 8) & 1) != 0);
        setFunc(modules, isFunc, size, 8, 8, ((fbits >> 7) & 1) != 0);
        setFunc(modules, isFunc, size, 7, 8, ((fbits >> 6) & 1) != 0);
        for (int i = 9; i < 15; i++) setFunc(modules, isFunc, size, 14 - i, 8, ((fbits >> (14 - i)) & 1) != 0);
        for (int i = 0; i < 8; i++) setFunc(modules, isFunc, size, 8, size - 1 - i, ((fbits >> i) & 1) != 0);
        for (int i = 0; i < 7; i++) setFunc(modules, isFunc, size, size - 7 + i, 8, ((fbits >> (14 - i)) & 1) != 0);

        return modules;
    }

    private static void appendBits(List<Integer> bits, int val, int count) {
        for (int i = count - 1; i >= 0; i--) {
            bits.add((val >> i) & 1);
        }
    }

    private static void setFunc(boolean[][] m, boolean[][] f, int size, int r, int c, boolean dark) {
        if (r >= 0 && r < size && c >= 0 && c < size) {
            m[r][c] = dark;
            f[r][c] = true;
        }
    }

    private static void drawFinder(boolean[][] m, boolean[][] f, int size, int r, int c) {
        for (int dr = -1; dr <= 7; dr++) {
            for (int dc = -1; dc <= 7; dc++) {
                int rr = r + dr, cc = c + dc;
                if (rr >= 0 && rr < size && cc >= 0 && cc < size) {
                    boolean dark = (dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6) && (
                            dr == 0 || dr == 6 || dc == 0 || dc == 6
                                    || (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4));
                    setFunc(m, f, size, rr, cc, dark);
                }
            }
        }
    }
}
