# 黄色仓库 jar 变体（zakatv.jar / ZakaHsckAmns + Zaka69ckAmns）

内置站「👑帝皇影视┃黄色仓库②」`jar:zakatv:ZakaHsckAmns` 与
「👑帝皇影视┃黄色仓库」`jar:zakatv:Zaka69ckAmns` 的实现源码与
重打包脚本。原类无源码在仓且写死已死域名（hsck123.com /
69ck.one/ws、hsck.nl/sbs），2026-12-12 照已修 py 版 hsckzy 逻辑
重写为动态域名：init 请求入口 `https://Hscangku.com` 不跟随跳转、
读 301 Location 拿当前真域名作基址，取数双路皆空自动重解析，
基址 30 分钟过期重解析；MacCMS provide 接口 JSON 优先 XML 兜底，
分类照现站 13 类（剔广告 25）。69ck 原有 ZakaGate 门禁与
ZakaBrand 品牌头保持，Hsck 原无门禁不加。站 key / 类名不变。

## 文件

- `src/`：交付源码（`ZakaHsckBase.java` 共用逻辑 + 两站子类）
- `stubs/`：编译期 stub（Spider 基类与 Zaka* 助手），不进 dex；
  签名 2026-12-12 baksmali 对 classes.dex 真类逐字核对
  （ZakaHttp/ZakaGate 包内可见，guard/detail 取 Object）
- `selftest/`：真网自测（含最小 org.json；本机出口走认证代理
  JDK 隧道不通，传输改 curl，设备上走 jar 内真 ZakaHttp）
- `build.sh`：编译 → d8 `classes133.dex` → baksmali 摘旧两类 →
  重打包 `assets/jars/zakatv.jar` → 同步 MD5 指纹。合 jar 后必跑
  `flutter test test/jar_builtin_test.dart`。

## 自测

```bash
export JAVA_HOME=$HOME/workspace/tools/jdk-21.0.13+9 PATH=$JAVA_HOME/bin:$PATH
ANDROID_JAR=$HOME/workspace/tools/android-sdk/platforms/android-35/android.jar
javac --release 8 -encoding UTF-8 -cp "$ANDROID_JAR" -d /tmp/hsck_selftest \
  stubs/com/github/catvod/crawler/Spider.java \
  selftest/com/github/catvod/spider/*.java \
  selftest/org/json/*.java \
  src/com/github/catvod/spider/*.java selftest/SelfTest.java
java -Dfile.encoding=UTF-8 -cp /tmp/hsck_selftest SelfTest
```
