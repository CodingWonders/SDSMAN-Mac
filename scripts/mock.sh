#!/bin/bash
# Starts the stand-in server (admin / admin, reader / reader).   mock.sh [--port N] [--tls PEM] [--wds]
exec python3 "$(dirname "$0")/../Tests/mock/mock_server.py" "$@"
