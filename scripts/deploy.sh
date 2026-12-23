#!/bin/bash
# Быстрый деплой одной командой. deploy.sh --clean сначала удаляет старые контейнеры и данные.
set -euo pipefail
cd "$(dirname "$0")/.."

for tool in docker openssl jq curl; do
  command -v $tool >/dev/null || { echo "Нет $tool. Установка: sudo apt install docker.io docker-compose-v2 openssl jq curl"; exit 1; }
done

touch .env
while IFS= read -r line; do
  grep -q "^${line%%=*}=" .env || echo "$line" >> .env
done < .env.example

if [ "${1:-}" = "--clean" ]; then docker compose --profile test down -v --remove-orphans; fi

bash scripts/cert.sh init
docker compose up -d --build --wait --remove-orphans
bash siem/setup.sh

# сразу после старта RabbitMQ и Prometheus ещё готовятся, поэтому проверка повторяется
ready=no
for _ in 1 2 3 4 5 6; do
  if result=$(bash scripts/check.sh); then ready=yes; break; fi
  sleep 5
done
echo "$result"
[ $ready = yes ] || exit 1

source .env
cat <<END

Приложение   https://localhost:8443    admin / $ADMIN_PASSWORD
HAProxy      http://localhost:8404
Grafana      http://localhost:3000     admin / $GRAFANA_PASSWORD
Prometheus   http://localhost:9090
Kibana       http://localhost:5601     elastic / $ELASTIC_PASSWORD
RabbitMQ     http://localhost:15672    $RABBITMQ_USER / $RABBITMQ_PASSWORD
END
