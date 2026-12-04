#!/bin/bash
# Kept as the hook entry point; no package-manager calls or timer are needed.
# Synchronous execution prevents a reboot or a later transaction racing a job.
set -euo pipefail
exec /usr/local/bin/honor-modules-rebuild.sh --install
