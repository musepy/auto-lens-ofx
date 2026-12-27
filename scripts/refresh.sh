#!/bin/bash
# Regenerate locally and review the diff before shipping an update.
set -euo pipefail
cd "$(dirname "$0")/.."
rev=$(curl -fsSL 'https://api.github.com/repos/lensfun/lensfun/commits?path=data/db&per_page=1' |
  python3 -c 'import sys,json;print(json.load(sys.stdin)[0]["sha"])')
[[ "$rev" =~ ^[0-9a-f]{40}$ ]]
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
curl -fsSL "https://codeload.github.com/lensfun/lensfun/tar.gz/$rev" -o "$dir/db.tar.gz"
tar -xzf "$dir/db.tar.gz" -C "$dir" --strip-components 1 "lensfun-$rev/data"
cmp data/COPYING.CC_BY-SA_3.0 "$dir/data/COPYING.CC_BY-SA_3.0"
python3 scripts/profiles.py "$dir/data/db"
echo "$rev" > data/REVISION
