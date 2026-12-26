#!/usr/bin/env bash
# Re-apply the vaulted Publy desktop update-signing key to GitHub.
# Reads the [publy] section of the cross-device secrets vault and refreshes
# the UPDATE_ED25519_PRIVATE_KEY_B64 secret on turlamai/publy.
# The private key is piped straight into gh; it is never printed or written
# anywhere outside the vault.
set -euo pipefail

repo="turlamai/publy"
ini="${TLAI_SECRETS_INI:-$HOME/Sync/Keys/secrets.ini}"
if [ ! -f "$ini" ]; then
  echo "secrets vault not found at $ini (set TLAI_SECRETS_INI)" >&2
  exit 1
fi
value=$(awk '/^\[publy\]/{f=1;next} /^\[/{f=0} f && /^UPDATE_ED25519_PRIVATE_KEY_B64[[:space:]]*=/{sub(/^[^=]*= */,""); print; exit}' "$ini" | tr -d ' \r\n')
if [ -z "$value" ]; then
  echo "UPDATE_ED25519_PRIVATE_KEY_B64 missing from the [publy] vault section" >&2
  exit 1
fi
printf %s "$value" | gh secret set UPDATE_ED25519_PRIVATE_KEY_B64 --repo "$repo"
echo "secret refreshed on $repo"
