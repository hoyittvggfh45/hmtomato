package com.github.catvod.spider;

/** 👑帝皇影视┃黄色仓库（原写死 69ck.one/ws、hsck.nl/sbs 全死，
 *  2026-12-12 改动态域名；gate/brand 保持原样）。 */
public class Zaka69ckAmns extends ZakaHsckBase {
    @Override
    public String getName() { return "👑帝皇影视"; }

    @Override
    boolean useGate() { return true; }

    @Override
    String brandHead() {
        return ZakaBrand.head("👑帝皇影视", "https://t.me/+3t5XRPPo9mlkZDRl");
    }
}
