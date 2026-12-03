#!/bin/bash
# Delete the keychain import-signing-identity.sh made, and its search-list entry. CI only.
set -euo pipefail

: "${RUNNER_TEMP:?}"
KEYCHAIN="$RUNNER_TEMP/signing.keychain-db"
# Runs under always(), including when the job failed before the import.
[ -e "$KEYCHAIN" ] || exit 0
security delete-keychain "$KEYCHAIN"
