#!/bin/sh
# Правила применяются при старте контейнера, поэтому переживают перезагрузку.
# Дальше контейнер выводит в свой журнал отброшенные пакеты: ядро пишет их в dmesg.
sh /fw/fw.sh apply
dmesg --follow-new --notime | while read -r line; do
  case "$line" in *FW-DROP*) echo "$line" ;; esac
done
