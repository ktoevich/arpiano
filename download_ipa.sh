#!/usr/bin/env bash
set -euo pipefail

# Helper script to download build artifacts from GitHub Actions
# Usage: ./download_ipa.sh <GITHUB_REPOSITORY> (e.g. username/piano)

REPO="${1:-}"

if [ -z "$REPO" ]; then
    echo "Usage: $0 <owner/repo>"
    echo "Example: $0 myuser/arpiano"
    exit 1
fi

echo "Fetching latest workflow run for $REPO..."
RUN_ID=$(curl -s "https://api.github.com/repos/$REPO/actions/runs?status=success" | python3 -c "
import sys, json
data = json.load(sys.stdin)
runs = data.get('workflow_runs', [])
if not runs:
    print('')
else:
    print(runs[0]['id'])
")

if [ -z "$RUN_ID" ]; then
    echo "No successful workflow run found for $REPO."
    echo "Check workflow status at: https://github.com/$REPO/actions"
    exit 1
fi

echo "Found latest run ID: $RUN_ID"
ARTIFACT_URL=$(curl -s "https://api.github.com/repos/$REPO/actions/runs/$RUN_ID/artifacts" | python3 -c "
import sys, json
data = json.load(sys.stdin)
arts = data.get('artifacts', [])
for a in arts:
    if a.get('name', '') == 'ARPiano-IPA':
        print(a.get('archive_download_url', ''))
        break
")

if [ -z "$ARTIFACT_URL" ]; then
    echo "Artifact not ready or requires authorization."
    echo "Download manually from: https://github.com/$REPO/actions/runs/$RUN_ID"
else
    echo "Artifact download URL: $ARTIFACT_URL"
    echo "Note: GitHub requires GitHub Token (GH_TOKEN) for private artifact downloads."
fi
