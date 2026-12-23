#!/bin/bash
# ACL: адрес 172.30.1.66 вносится в чёрный список и убирается из него.
cd "$(dirname "$0")/.."
try() {
  docker compose --profile test run --rm -T tester -c \
    'echo "Запрос с 172.30.1.66: HTTP $(curl -s -o /dev/null -w "%{http_code}" --cacert /certs/ca.crt https://172.30.1.5/)"'
}
try
bash scripts/acl.sh block 172.30.1.66 && sleep 1
try
bash scripts/acl.sh unblock 172.30.1.66 && sleep 1
try
