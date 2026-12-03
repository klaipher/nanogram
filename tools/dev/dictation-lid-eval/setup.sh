#!/bin/bash
# Prepares $DICTATION_LID_EVAL_DIR (default $TMPDIR/dictation-lid-eval) for the offline replay: tinylid as a host
# dylib (cargo, from the pinned third-party/tinylid submodule, features c-api + accelerate), its model, FLEURS dev
# audio for Russian, Ukrainian and US English (~525 MB downloaded, ~680 MB unpacked, from Hugging Face's google/fleurs,
# CC BY 4.0), macOS voices for the background-speech scenarios, and a Python venv with numpy.
# Needs: rustup's cargo, python3, curl, say. Builds nothing of the app.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
DIR=${DICTATION_LID_EVAL_DIR:-${TMPDIR:-/tmp}/dictation-lid-eval}
mkdir -p "$DIR"/build "$DIR"/model "$DIR"/fleurs "$DIR"/tts "$DIR"/cache
if [ ! -f "$REPO/third-party/tinylid/tinylid/Cargo.toml" ]; then
    git -C "$REPO" submodule update --init third-party/tinylid/tinylid
fi
if [ ! -f "$DIR/build/target/release/libtinylid.dylib" ]; then
    rsync -a --delete "$REPO/third-party/tinylid/tinylid/" "$DIR/build/tinylid/"
    (cd "$DIR/build/tinylid" && CARGO_TARGET_DIR="$DIR/build/target" cargo rustc --release --lib --features c-api,accelerate --crate-type cdylib)
fi
[ -f "$DIR/model/tinylid.bin" ] || gunzip -c "$REPO/third-party/tinylid/tinylid/tinylid.bin.gz" > "$DIR/model/tinylid.bin"
for lang in ru_ru uk_ua en_us; do
    if [ ! -d "$DIR/fleurs/$lang/dev" ]; then
        mkdir -p "$DIR/fleurs/download" "$DIR/fleurs/$lang"
        curl -sS -L -o "$DIR/fleurs/download/$lang-dev.tar.gz" "https://huggingface.co/datasets/google/fleurs/resolve/main/data/$lang/audio/dev.tar.gz"
        tar -xzf "$DIR/fleurs/download/$lang-dev.tar.gz" -C "$DIR/fleurs/$lang"
        rm -f "$DIR/fleurs/download/$lang-dev.tar.gz"
    fi
done
voice() { [ -f "$DIR/tts/$2" ] || say -v "$1" --file-format=WAVE --data-format=LEI16@16000 -o "$DIR/tts/$2" "$3"; }
voice Anna de1.wav "Und jetzt die Nachrichten des Tages. Die Regierung hat heute neue Pläne für den Verkehr in den Städten vorgestellt."
voice Zosia pl1.wav "Dzisiaj w programie pokażemy, jak przygotować obiad dla całej rodziny w mniej niż trzydzieści minut."
voice "Eddy (Spanish (Spain))" es1.wav "Buenas tardes, este es el pronóstico del tiempo para mañana en toda la región."
[ -x "$DIR/venv/bin/python" ] || { python3 -m venv "$DIR/venv" && "$DIR/venv/bin/pip" install -q numpy; }
echo "ready: $DIR (run: $DIR/venv/bin/python $HERE/final.py)"
