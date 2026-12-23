#!/bin/bash
# Быстрая проверка готовности стенда. Ничего не меняет.
cd "$(dirname "$0")/.."
source .env
failed=0

check() {
  if [ "$2" = "$3" ]; then echo "OK    $1: $2"; else echo "FAIL  $1: $2, ожидалось $3"; failed=1; fi
}

health=$(docker compose exec -T api1 python -c "import urllib.request as u; print(u.urlopen('http://localhost:8000/api/health').read().decode())")
check "Контейнеры запущены" "$(docker compose ps --status running -q | wc -l)" "$(docker compose config --services | wc -l)"
check "PostgreSQL принимает запись" "$(jq .postgres.ok <<<"$health")" true
check "PostgreSQL standby подключён" "$(for n in pg1 pg2; do docker compose exec -T $n psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "SELECT state FROM pg_stat_replication" 2>/dev/null; done | tr -d '\n')" streaming
check "Redis" "$(jq .redis.ok <<<"$health")" true
check "Узлы RabbitMQ" "$(docker compose exec -T rabbit1 rabbitmqctl cluster_status --formatter json 2>/dev/null | jq '.running_nodes | length')" 3
check "Firewall, запрет по умолчанию" "$(docker compose exec -T firewall iptables -S DOCKER-USER | grep -c 'default-deny')" 1
check "HAProxy, живые api" "$(curl -s 'localhost:8404/;csv' | grep -c '^api,api[123],.*,UP,')" 3
check "TLS, сертификат" "$(bash scripts/cert.sh check | grep -o 'code: 0 (ok)' | head -1)" "code: 0 (ok)"
check "Prometheus, цели без ответа" "$(curl -s localhost:9090/api/v1/targets | jq '[.data.activeTargets[] | select(.health != "up")] | length')" 0
check "Grafana" "$(curl -s localhost:3000/api/health | jq -r .database)" ok
check "Grafana, правила оповещения" "$(curl -s -u "admin:$GRAFANA_PASSWORD" localhost:3000/api/v1/provisioning/alert-rules | jq length)" 2
check "Kibana" "$(curl -s -u "elastic:$ELASTIC_PASSWORD" localhost:5601/api/status | jq -r .status.overall.level)" available
check "Журналы за 5 минут поступают" "$(docker compose exec -T elasticsearch curl -s -u "elastic:$ELASTIC_PASSWORD" 'localhost:9200/filebeat-*/_count?q=@timestamp:>now-5m' | jq '.count > 0')" true
exit $failed
