#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export NETWORK_PORT="${NETWORK_PORT:-17777}"
node server/index.js --port "$NETWORK_PORT" --host 0.0.0.0 --discovery "$((NETWORK_PORT + 1))" --grace 5000 --quiet &
SERVER=$!
trap 'kill $SERVER 2>/dev/null || true' EXIT
for i in $(seq 1 50); do
  if node -e "fetch('http://127.0.0.1:$NETWORK_PORT/health').then(()=>process.exit(0)).catch(()=>process.exit(1))"; then break; fi
  sleep 0.1
done
haxe -cp src -cp tests -main TestSync --interp
for MAIN in TestClient TestAdvanced TestExtras TestSocial; do
  haxe -cp src -cp tests -main $MAIN --interp
  haxe -cp src -cp tests -main $MAIN -js bin/$MAIN.js
  node bin/$MAIN.js
done
export COMMUNITY_PORT="$((NETWORK_PORT + 20))"
for TARGET in interp js; do
  node tests/community-server.js "$COMMUNITY_PORT" &
  COMMUNITY=$!
  for i in $(seq 1 50); do
    if node -e "fetch('http://127.0.0.1:$COMMUNITY_PORT/health').then(()=>process.exit(0)).catch(()=>process.exit(1))"; then break; fi
    sleep 0.1
  done
  if [ "$TARGET" = interp ]; then
    haxe -cp src -cp tests -main TestCommunity --interp
  else
    haxe -cp src -cp tests -main TestCommunity -js bin/TestCommunity.js
    node bin/TestCommunity.js
  fi
  kill $COMMUNITY 2>/dev/null || true
  wait $COMMUNITY 2>/dev/null || true
done
export HTTP_PORT="$((NETWORK_PORT + 30))"
for TARGET in interp js; do
  node tests/http-server.js "$HTTP_PORT" &
  HTTP=$!
  sleep 1
  if [ "$TARGET" = interp ]; then
    haxe -cp src -cp tests -main TestHttp --interp
  else
    haxe -cp src -cp tests -main TestHttp -js bin/TestHttp.js
    node bin/TestHttp.js
  fi
  kill $HTTP 2>/dev/null || true
  wait $HTTP 2>/dev/null || true
done
