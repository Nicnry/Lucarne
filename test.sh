#!/bin/zsh
# Tests du moteur Rust puis de l'app. LUCARNE_LIVE=1 ajoute de vrais appels à Claude.
set -euo pipefail
cd "${0:A:h}"
export PATH="$HOME/.cargo/bin:$PATH" MACOSX_DEPLOYMENT_TARGET=15.0
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
(cd core && cargo test --release --locked && cargo build --release --locked)
xcrun swift test "$@"
