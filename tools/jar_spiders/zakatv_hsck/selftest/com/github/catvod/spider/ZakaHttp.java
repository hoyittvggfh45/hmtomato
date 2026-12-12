package com.github.catvod.spider;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.URLEncoder;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
/** Selftest-only transport via curl: this box egresses through an
 *  authenticated proxy that the JDK cannot tunnel through; on device
 *  the jar's real ZakaHttp does the same loc/get semantics direct. */
class ZakaHttp {
    static Map<String, String> hdr(String... kv) {
        Map<String, String> m = new HashMap<String, String>();
        for (int i = 0; i + 1 < kv.length; i += 2) m.put(kv[i], kv[i + 1]);
        return m;
    }
    static String enc(String s) {
        try { return URLEncoder.encode(s == null ? "" : s, "UTF-8"); }
        catch (Exception e) { return s; }
    }
    static String clean(String s) { return s == null ? "" : s.trim(); }

    private static byte[] curl(String url, Map<String, String> headers,
            String referer, int timeoutMs, boolean headOnly) {
        try {
            List<String> cmd = new ArrayList<String>();
            cmd.add("curl"); cmd.add("-s");
            cmd.add("-m"); cmd.add(String.valueOf(Math.max(5, timeoutMs / 1000)));
            if (headOnly) { cmd.add("-I"); }
            else { cmd.add("-L"); cmd.add("--compressed"); }
            if (headers != null) for (Map.Entry<String, String> e : headers.entrySet()) {
                cmd.add("-H"); cmd.add(e.getKey() + ": " + e.getValue());
            }
            if (referer != null && referer.length() > 0) {
                cmd.add("-H"); cmd.add("Referer: " + referer);
            }
            cmd.add(url);
            Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            InputStream in = p.getInputStream();
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) > 0) bos.write(buf, 0, n);
            p.waitFor();
            return bos.toByteArray();
        } catch (Exception e) { return new byte[0]; }
    }

    static String loc(String url, Map<String, String> headers, String referer, int timeoutMs) {
        try {
            String head = new String(curl(url, headers, referer, timeoutMs, true), "UTF-8");
            for (String line : head.split("\r?\n")) {
                if (line.toLowerCase().startsWith("location:")) {
                    return line.substring(9).trim();
                }
            }
        } catch (Exception ignored) {}
        return "";
    }

    static String get(String url, Map<String, String> headers, String referer, int timeoutMs) {
        for (int attempt = 0; attempt < 3; attempt++) {
            try {
                byte[] body = curl(url, headers, referer, timeoutMs, false);
                if (body.length > 0) return new String(body, "UTF-8");
            } catch (Exception ignored) {}
            try { Thread.sleep(500); } catch (Exception ignored) {}
        }
        return "";
    }
}
