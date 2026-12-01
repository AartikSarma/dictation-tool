#!/bin/bash
# build-servers.sh: build whisper-server and llama-server from source as
# self-contained programs (static libraries, Metal shaders embedded), so the
# app bundle can carry them and needs no Homebrew.
#
# Needs git, cmake (brew install cmake) and the Xcode Command Line Tools.
# Output: build/servers/whisper-server and build/servers/llama-server.
# Takes a few minutes the first time; later runs reuse the checkouts.
set -euo pipefail
cd "$(dirname "$0")/.."

WHISPER_TAG="${WHISPER_TAG:-v1.9.6}"
LLAMA_TAG="${LLAMA_TAG:-b12884}"
src=build/src
out=build/servers
mkdir -p "$src" "$out"

# Portable Apple silicon builds: no -march=native (so a build made on an M4
# runs on an M1), no OpenMP (Homebrew's libomp would become a dependency),
# no curl or OpenSSL (the app downloads models itself).
common=(
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
  -DBUILD_SHARED_LIBS=OFF
  -DGGML_NATIVE=OFF
  -DGGML_OPENMP=OFF
  -DGGML_METAL=ON
  -DGGML_METAL_EMBED_LIBRARY=ON
)

checkout() { # repo tag dir
  if [ -d "$3/.git" ]; then
    git -C "$3" fetch --depth 1 origin "refs/tags/$2:refs/tags/$2"
    git -C "$3" checkout --quiet "$2"
  else
    git clone --quiet --depth 1 --branch "$2" "$1" "$3"
  fi
}

echo "==> whisper.cpp $WHISPER_TAG"
checkout https://github.com/ggml-org/whisper.cpp.git "$WHISPER_TAG" "$src/whisper.cpp"
cmake -S "$src/whisper.cpp" -B "$src/whisper.cpp/build" "${common[@]}" \
  -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_TESTS=OFF -DWHISPER_SDL2=OFF -DWHISPER_FFMPEG=OFF
cmake --build "$src/whisper.cpp/build" --config Release --target whisper-server -j "$(sysctl -n hw.ncpu)"
cp "$src/whisper.cpp/build/bin/whisper-server" "$out/"

echo "==> llama.cpp $LLAMA_TAG"
checkout https://github.com/ggml-org/llama.cpp.git "$LLAMA_TAG" "$src/llama.cpp"
cmake -S "$src/llama.cpp" -B "$src/llama.cpp/build" "${common[@]}" \
  -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=ON
cmake --build "$src/llama.cpp/build" --config Release --target llama-server -j "$(sysctl -n hw.ncpu)"
cp "$src/llama.cpp/build/bin/llama-server" "$out/"

# Each program may link only to macOS's own libraries; anything from
# Homebrew or a relative path wouldn't exist on another Mac.
for bin in "$out/whisper-server" "$out/llama-server"; do
  if otool -L "$bin" | tail -n +2 | grep -v -E '^\s*(/usr/lib/|/System/Library/)'; then
    echo "error: $bin links to a library outside macOS (listed above)" >&2
    exit 1
  fi
done
echo "==> built $out/whisper-server and $out/llama-server"
