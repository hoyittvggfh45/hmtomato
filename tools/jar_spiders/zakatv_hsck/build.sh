#!/usr/bin/env bash
# Rebuild the 黄色仓库 jar-variant spiders (ZakaHsckAmns / Zaka69ckAmns)
# and splice them into zakatv.jar:
#  1. compile src/ (stubs are compile-only, never enter the dex)
#  2. d8 -> classes133.dex (next free multidex slot after Jable 132)
#  3. baksmali the jar's classes.dex, delete the old ZakaHsckAmns /
#     Zaka69ckAmns smali, reassemble (duplicate definitions would
#     shadow the new code)
#  4. repack assets/jars/zakatv.jar, then sync the MD5 fingerprint
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../../.. && pwd)"
JDK="${JDK:-$HOME/workspace/tools/jdk-21.0.13+9}"
ANDROID_JAR="${ANDROID_JAR:-$HOME/workspace/tools/android-sdk/platforms/android-35/android.jar}"
D8="${D8:-$HOME/workspace/tools/android-sdk/build-tools/android-15/d8}"
SMALI_DIR="${SMALI_DIR:-$HOME/workspace/tools/smali}"
export JAVA_HOME="$JDK" PATH="$JDK/bin:$PATH"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/build" "$WORK/dexout" "$WORK/jar"

javac --release 8 -encoding UTF-8 -cp "$ANDROID_JAR" -d "$WORK/build" \
  stubs/com/github/catvod/crawler/Spider.java \
  stubs/com/github/catvod/spider/*.java \
  src/com/github/catvod/spider/ZakaHsckBase.java \
  src/com/github/catvod/spider/ZakaHsckAmns.java \
  src/com/github/catvod/spider/Zaka69ckAmns.java

"$D8" --min-api 21 --lib "$ANDROID_JAR" --classpath "$WORK/build" \
  --output "$WORK/dexout" \
  "$WORK/build/com/github/catvod/spider/ZakaHsckBase.class" \
  "$WORK/build/com/github/catvod/spider/ZakaHsckBase"\$*.class \
  "$WORK/build/com/github/catvod/spider/ZakaHsckAmns.class" \
  "$WORK/build/com/github/catvod/spider/Zaka69ckAmns.class"
mv "$WORK/dexout/classes.dex" "$WORK/classes133.dex"

cd "$WORK/jar"
unzip -q "$ROOT/assets/jars/zakatv.jar"
SMALI_CP="$SMALI_DIR/baksmali-2.5.2.jar:$SMALI_DIR/smali-2.5.2.jar:$SMALI_DIR/dexlib2-2.5.2.jar:$SMALI_DIR/guava-33.2.1-jre.jar:$SMALI_DIR/antlr4-runtime-4.13.2.jar:$SMALI_DIR/antlr-runtime-3.5.2.jar:$SMALI_DIR/jcommander-1.82.jar:$SMALI_DIR/checker-qual-3.42.0.jar:$SMALI_DIR/error_prone_annotations-2.26.1.jar:$SMALI_DIR/failureaccess-1.0.2.jar:$SMALI_DIR/listenablefuture-9999.0-empty-to-avoid-conflict-with-guava.jar:$SMALI_DIR/util-2.5.2.jar"
java -cp "$SMALI_CP" org.jf.baksmali.Main disassemble classes.dex -o "$WORK/smali_out"
rm -f "$WORK/smali_out/com/github/catvod/spider/ZakaHsckAmns.smali" \
      "$WORK/smali_out/com/github/catvod/spider/ZakaHsckAmns"\$*.smali \
      "$WORK/smali_out/com/github/catvod/spider/Zaka69ckAmns.smali" \
      "$WORK/smali_out/com/github/catvod/spider/Zaka69ckAmns"\$*.smali
java -cp "$SMALI_CP" org.jf.smali.Main assemble "$WORK/smali_out" -o classes.dex
cp "$WORK/classes133.dex" classes133.dex
rm -f "$ROOT/assets/jars/zakatv.jar.new"
zip -q -r -X "$ROOT/assets/jars/zakatv.jar.new" .
mv "$ROOT/assets/jars/zakatv.jar.new" "$ROOT/assets/jars/zakatv.jar"

bash "$ROOT/scripts/sync_jar_fingerprint.sh"
sha256sum "$ROOT/assets/jars/zakatv.jar"
md5sum "$ROOT/assets/jars/zakatv.jar"
echo "done: zakatv.jar updated (ZakaHsckAmns/Zaka69ckAmns replaced, classes133.dex added)"
