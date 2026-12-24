#!/usr/bin/env bash
# Genera Recupera.xcodeproj con XcodeGen y, si no está, lo instala. Para los Mac con Intel, Homebrew ya no lo trae hecho y lo
# compila (ocho minutos): allí se deja una copia en ~/xcodegen, que el workflow guarda en su caché.
set -euo pipefail
COPY=~/xcodegen
if [ -x "$COPY/bin/xcodegen" ]; then
  PATH="$COPY/bin:$PATH"
else
  brew list xcodegen > /dev/null 2>&1 || brew install xcodegen
  if [ "$(uname -m)" = x86_64 ]; then
    mkdir -p "$COPY"
    cp -R "$(brew --prefix xcodegen)/." "$COPY/"
  fi
fi
xcodegen --version
xcodegen generate
