#!/usr/bin/env bash
# Watchdog that keeps LN training from hurting production services on a shared GX10.
# Every $INTERVAL s it checks each service URL and host free memory; if anything is
# unhealthy it `docker pause`s the training container, and `docker unpause`s it
# after $OK_STREAK consecutive healthy checks. Never touches the services.
#
#   SERVICES="http://127.0.0.1:8000/health http://127.0.0.1:8001/health https://127.0.0.1:8765/" \
#   MIN_FREE_GB=12 bash guard.sh            # started automatically by run_overnight.sh
set -uo pipefail
CONTAINER=${CONTAINER:-ln-poc}
SERVICES=${SERVICES:-"http://127.0.0.1:8000/health http://127.0.0.1:8001/health https://127.0.0.1:8765/"}  # :8765 is HTTPS, self-signed
MIN_FREE_GB=${MIN_FREE_GB:-12}
INTERVAL=${INTERVAL:-30}
OK_STREAK=${OK_STREAK:-3}
LOG=${LOG:-guard.log}
ok_count=0
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
log "guard start: container=$CONTAINER services=[$SERVICES] min_free=${MIN_FREE_GB}GB"

while docker inspect "$CONTAINER" >/dev/null 2>&1; do
  state=$(docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null)
  [ "$state" = exited ] && break
  bad=""
  for u in $SERVICES; do
    # any HTTP answer (even 404) = process alive; no answer within 10 s = unhealthy
    code=$(curl -sk -o /dev/null -m 10 -w '%{http_code}' "$u" || true)
    { [ -z "$code" ] || [ "$code" = 000 ] || [ "${code:0:1}" = 5 ]; } && bad="$bad $u($code)"
  done
  free_gb=$(awk '/MemAvailable/ {printf "%d", $2/1048576}' /proc/meminfo)
  [ "$free_gb" -lt "$MIN_FREE_GB" ] && bad="$bad mem_available=${free_gb}GB"

  if [ -n "$bad" ]; then
    ok_count=0
    if [ "$state" = running ]; then docker pause "$CONTAINER" >/dev/null && log "PAUSE:$bad"; fi
  else
    ok_count=$((ok_count + 1))
    if [ "$state" = paused ] && [ "$ok_count" -ge "$OK_STREAK" ]; then
      docker unpause "$CONTAINER" >/dev/null && log "RESUME (healthy x$ok_count, free ${free_gb}GB)"
    fi
  fi
  sleep "$INTERVAL"
done
log "guard exit: container $CONTAINER gone or exited"
