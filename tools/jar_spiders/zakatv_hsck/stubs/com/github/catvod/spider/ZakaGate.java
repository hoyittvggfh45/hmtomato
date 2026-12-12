package com.github.catvod.spider;
import android.content.Context;
/** Compile-time stub only; zakatv.jar provides the real class.
 *  Signatures MUST match the jar exactly (verified by baksmali
 *  2026-12-09): guard/detail take Object, not Spider — the old
 *  (Spider,String) stub compiled to a descriptor that does not
 *  exist at runtime, so homeContent died with NoSuchMethodError
 *  on device and the shell fell back to a single 全部 category. */
public class ZakaGate {
    public static void attach(Context c, String ext) {}
    public static String guard(Object sp, String what) { return null; }
    public static String detail(Object sp, String id) { return null; }
}
