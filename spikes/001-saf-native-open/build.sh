#!/bin/bash
# Build the SAF spike APK with plain SDK tools (no Gradle, no NDK).
set -euo pipefail
cd "$(dirname "$0")"
source "$HOME/.local/share/android-sdk/env.sh"
BT="$ANDROID_HOME/build-tools/35.0.0"
PLAT="$ANDROID_HOME/platforms/android-35/android.jar"

rm -rf build && mkdir -p build/classes build/dex
"$BT/aapt2" link -o build/base.apk --manifest AndroidManifest.xml -I "$PLAT" \
    --min-sdk-version 30 --target-sdk-version 35
# JDK bootclasspath (for LambdaMetafactory) + android.jar on the classpath; d8 desugars lambdas.
javac -nowarn -Xlint:-options --release 8 -classpath "$PLAT" \
    -d build/classes src/org/koreader/safspike/*.java
"$BT/d8" --min-api 30 --lib "$PLAT" --output build/dex $(find build/classes -name '*.class')
cp build/base.apk build/unsigned.apk
(cd build/dex && zip -q ../unsigned.apk classes.dex)
"$BT/zipalign" -f 4 build/unsigned.apk build/aligned.apk

if [ ! -f debug.keystore ]; then
    keytool -genkeypair -keystore debug.keystore -storepass android -keypass android \
        -alias spike -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=spike" >/dev/null
fi
"$BT/apksigner" sign --ks debug.keystore --ks-pass pass:android --out build/saf-spike.apk build/aligned.apk
echo "built $(pwd)/build/saf-spike.apk"
