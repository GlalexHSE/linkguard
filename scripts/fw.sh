#!/bin/bash
# Управление firewall: fw.sh show | apply | deny <правило> | off
cd "$(dirname "$0")/.."
docker compose exec -T firewall sh /fw/fw.sh "$@"
