#!/usr/bin/env bash

if [ "$(cat /data/params/d/UseCommaBackend 2>/dev/null)" != "1" ]; then
  export API_HOST="https://openpilot.copirobo.com"
  export ATHENA_HOST="wss://openpilot.copirobo.com"
  export CONNECT_HOST="https://connect.copirobo.com"
fi

export OMP_NUM_THREADS=1
export MKL_NUM_THREADS=1
export NUMEXPR_NUM_THREADS=1
export OPENBLAS_NUM_THREADS=1
export VECLIB_MAXIMUM_THREADS=1

if [ -z "$AGNOS_VERSION" ]; then
  export AGNOS_VERSION="20.8"
fi

export STAGING_ROOT="/data/safe_staging"
