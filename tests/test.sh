#!/bin/bash

if [ "$PWD" = "/" ]; then
    echo "Error: No working directory set. Please set a WORKDIR in your Dockerfile before running this script."
    exit 1
fi

mkdir -p /logs/verifier

# Ensure distribution gateway service is running on port 7070
GATEWAY_DIR="/app/distribution-gateway"
if [ ! -d "$GATEWAY_DIR" ]; then
    GATEWAY_DIR="./environment/distribution-gateway"
fi

if ! curl -s http://127.0.0.1:7070/healthz > /dev/null; then
    echo "Starting distribution gateway..."
    (cd "$GATEWAY_DIR" && node server.js) &
    for i in {1..30}; do
        if curl -s http://127.0.0.1:7070/healthz > /dev/null; then
            echo "Distribution gateway is ready."
            break
        fi
        sleep 0.2
    done
fi

# pytest + pytest-json-ctrf are pre-installed in the verifier image (shared mode).
# allow_internet=false, so no wheels are resolved at run time — invoke pytest directly.
TEST_PATH="/tests/test_outputs.py"
if [ ! -f "$TEST_PATH" ]; then
    TEST_PATH="./tests/test_outputs.py"
fi

python3 -m pytest --ctrf /logs/verifier/ctrf.json "$TEST_PATH" -rA
code=$?

echo "pytest exit code: ${code}"

if [ "$code" -eq 0 ]; then
  echo 1 > /logs/verifier/reward.txt
else
  echo 0 > /logs/verifier/reward.txt
fi
