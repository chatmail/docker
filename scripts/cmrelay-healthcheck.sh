#!/bin/sh
# Docker reserves exit code 2, which cmrelay status uses for "not configured".
test -f /run/chatmail-init.done && cmrelay status || exit 1
