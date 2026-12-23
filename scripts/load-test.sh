#!/bin/bash
# Нагрузочный тест k6: 35 секунд, до 20 одновременных пользователей, запросы идут на HAProxy.
# WAF обходится намеренно: он пропустил бы только 10 запросов в минуту.
cd "$(dirname "$0")/.."
source .env
for node in pg1 pg2; do
  docker compose exec -T $node psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" 2>/dev/null -c \
    "INSERT INTO links (code, target_url, status, verdict) VALUES ('load01', 'https://www.hse.ru/', 'clean', 'нагрузочный тест') ON CONFLICT DO NOTHING"
done
docker compose --profile test run --rm -T loadtest run --quiet /test.js
result=$?
echo "Запросов по данным HAProxy:"
curl -s 'localhost:8404/;csv' | awk -F, '$1 == "api" && $2 ~ /^api[0-9]/ {print "  " $2 ": " $8 " (" $18 ")"}'
exit $result
