#!/bin/bash
# Проверка WAF и ACL от имени постороннего клиента 172.30.1.66.
cd "$(dirname "$0")/.."
docker compose --profile test run --rm -T tester -s <<'END'
code() { curl -s -o /dev/null -w "%{http_code}" --cacert /certs/ca.crt "$@"; }
site=https://172.30.1.5
while [ "$(code $site/)" = 429 ]; do echo "Лимит ещё не сброшен с прошлого запуска, жду"; sleep 10; done

show() { [ "$1" = "$2" ] && echo "OK    $2  $3" || { echo "FAIL  $2 вместо $1  $3"; touch /tmp/failed; }; }
show 200 "$(code $site/app.js)" "обычный запрос проходит"
show 403 "$(code -A sqlmap/1.8 $site/)" "правило 2: сканер уязвимостей sqlmap"
show 403 "$(code -G $site/ --data-urlencode "id=1' OR '1'='1")" "правило 3: SQL-инъекция в параметре"
show 403 "$(code -G $site/ --data-urlencode 'q=<script>alert(1)</script>')" "правило 3: XSS в параметре"
show 403 "$(code $site/api/login -H 'Content-Type: application/json' -d '{"login": "x'"'"' OR 1=1 --", "password": "x"}')" "правило 3: SQL-инъекция в JSON"
show 403 "$(code $site/api/users)" "ACL: управление пользователями с чужого адреса"

echo "Правило 1: ещё 8 запросов подряд, лимит 10 в минуту"
answers=$(for i in 1 2 3 4 5 6 7 8; do code $site/; echo; done)
echo $answers
show 429 "$(tail -1 <<<"$answers")" "правило 1: лимит превышен"
[ ! -f /tmp/failed ]
END
