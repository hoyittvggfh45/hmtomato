package com.github.catvod.spider;
import android.content.Context;
/** Selftest-only: gate always open. */
class ZakaGate {
    static void attach(Context c, String ext) {}
    static String guard(Object sp, String what) { return null; }
    static String detail(Object sp, String id) { return null; }
}
