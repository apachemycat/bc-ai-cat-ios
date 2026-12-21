#!/usr/bin/env bash
# Configure GitHub Actions signing secrets/variables and start a signed build.
#
# Prerequisites:
#   - gh CLI logged in with admin access to the repo
#   - paid Apple Developer Program account
#   - App Store Connect API key (.p8, Admin role)
#
# Usage:
#   scripts/configure_signing.sh /path/to/AuthKey_ABC1234567.p8 \
#       <KEY_ID> <ISSUER_ID> <TEAM_ID> [upload-to-testflight:yes|no]
#
# Example:
#   scripts/configure_signing.sh ~/Downloads/AuthKey_ABC1234567.p8 \
#       ABC1234567 00000000-0000-0000-0000-000000000000 1234567890 yes
set -euo pipefail

if [ "$#" -lt 4 ]; then
  echo "usage: $0 <AuthKey.p8> <KEY_ID> <ISSUER_ID> <TEAM_ID> [yes|no]" >&2
  exit 2
fi

KEY_PATH="$1"
KEY_ID="$2"
ISSUER_ID="$3"
TEAM_ID="$4"
UPLOAD="${5:-yes}"

if [ ! -f "$KEY_PATH" ]; then
  echo "API key file not found: $KEY_PATH" >&2
  exit 1
fi

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

gh secret set APPLE_API_KEY_P8 --body "$(base64 -w0 "$KEY_PATH")"
gh secret set APPLE_API_KEY_ID --body "$KEY_ID"
gh secret set APPLE_API_ISSUER_ID --body "$ISSUER_ID"
gh secret set APPLE_TEAM_ID --body "$TEAM_ID"
gh variable set ENABLE_SIGNING --body "true"
if [ "$UPLOAD" = "yes" ]; then
  gh variable set ENABLE_TESTFLIGHT_UPLOAD --body "true"
else
  gh variable delete ENABLE_TESTFLIGHT_UPLOAD 2>/dev/null || true
fi

gh workflow run ios.yml
echo "Signing configured. Watch the run with: gh run watch"
