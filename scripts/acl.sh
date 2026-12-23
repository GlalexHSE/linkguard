#!/bin/bash
# Чёрный список адресов: acl.sh show | block <ip> | unblock <ip>
cd "$(dirname "$0")/.."
list=waf/blocked_ips.txt
case "${1:-show}" in
  show)    grep -v '^#' $list; exit ;;
  block)   grep -qxF "$2" $list || echo "$2" >> $list ;;
  unblock) grep -vxF "$2" $list > $list.new; cat $list.new > $list; rm $list.new ;;
esac
docker compose exec -T waf apachectl graceful && echo "$1 $2: готово"
