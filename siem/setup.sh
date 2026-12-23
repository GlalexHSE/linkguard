#!/bin/bash
# Настройка ELK после запуска: пароль служебного пользователя Kibana и представление журналов.
set -euo pipefail
cd "$(dirname "$0")/.."
source .env

docker compose exec -T elasticsearch curl -sf -u "elastic:$ELASTIC_PASSWORD" -H "Content-Type: application/json" \
  localhost:9200/_security/user/kibana_system/_password -d "{\"password\": \"$KIBANA_PASSWORD\"}" >/dev/null

echo "Ожидание Kibana"
for _ in $(seq 60); do
  if curl -sf -o /dev/null -u "elastic:$ELASTIC_PASSWORD" -H "kbn-xsrf: true" -H "Content-Type: application/json" \
    localhost:5601/api/data_views/data_view \
    -d '{"override": true, "data_view": {"id": "logs", "name": "Журналы LinkGuard", "title": "filebeat-*", "timeFieldName": "@timestamp"}}'
  then
    echo "Kibana готова"
    exit 0
  fi
  sleep 3
done
echo "Kibana не ответила за 3 минуты"
exit 1
