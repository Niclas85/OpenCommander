#!/bin/sh
# Local installation for the explicitly selected client. No elevated privileges.
set -eu
umask 077
cd "$(dirname "$0")"
node -e 'const [major,minor]=process.versions.node.split(".").map(Number); if(major<22||(major===22&&minor<14)) process.exit(1)'
dest="$HOME/Library/Application Support/OpenCommander/MCP"
test ! -L "$dest"
mkdir -p "$dest/Test"
chmod 700 "$dest"
test ! -L "$dest/Test"
for file in server.mjs compare.mjs storage.mjs session.mjs package.json package-lock.json README.md config.example.json; do
    test ! -L "$dest/$file"
    if ! test "$file" -ef "$dest/$file"; then cp "$file" "$dest/$file"; fi
done
cd "$dest"
npm ci --omit=dev --ignore-scripts --no-fund
node --input-type=module <<'JS'
import fs from 'node:fs'
const config = { roots: [{name:'Test', path:process.cwd()+'/Test', write:true, move:true}] }
if (!fs.existsSync('config.json')) fs.writeFileSync('config.json', JSON.stringify(config,null,2), {flag:'wx',mode:0o600})
JS
if [ "${1:-}" = "--codex" ]; then
    if codex mcp get opencommander >/dev/null 2>&1; then
        echo 'Existing Codex entry kept. Check that --app-session is enabled.'
    else
        codex mcp add opencommander -- "$(command -v node)" "$dest/server.mjs" "$dest/config.json" --app-session
    fi
fi
