#!/bin/bash
# HEALTHCHECK of the image: GET /healthz on the local port, healthy when it answers 200. Needs no curl in the image
# (bash opens the socket). The port is NOTE62D_PORT; a port set only in a mounted note62d.toml must be set in
# NOTE62D_PORT as well, or the check looks at the wrong port.
set -eu
exec 3<>"/dev/tcp/127.0.0.1/${NOTE62D_PORT:-8062}"
printf 'GET /healthz HTTP/1.0\r\nHost: localhost\r\n\r\n' >&3
IFS= read -r -t 5 status <&3 || status=""
case "$status" in
  "HTTP/1."?" 200"*) exit 0 ;;
esac
echo "note62d is not healthy: ${status:-no answer}" >&2
exit 1
