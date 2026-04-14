#!/usr/bin/env bash
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
export LD_LIBRARY_PATH="${DIR}/lib:${LD_LIBRARY_PATH}"

exec "${DIR}/build/zlm_media_agent" \
  --ini="${DIR}/conf/config.ini" \
  --ssl="${DIR}/conf/default.pem" \
  --grpc_listen=0.0.0.0:50051 \
  --rtsp_port=18554 \
  --public_host=127.0.0.1 \
  "$@"