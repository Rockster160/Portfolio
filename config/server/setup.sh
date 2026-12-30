#!/bin/bash
# Sets a server up for deploys that don't stop the app. Run as root from a folder holding the
# other files beside this one. Every step can be run again.
#
#   setup.sh install   add the new pieces, start a second copy and point the sites at it.
#                      The old puma_portfolio_production keeps running.
#   setup.sh finish    stop the old service for good and give port 3141 to nginx.
#   setup.sh undo      point the sites back at the old service (before `finish` only).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SITES=(ardesian portfolio whisper)
AVAILABLE=/etc/nginx/sites-available
BACKUP=/root/portfolio-nginx-backup
OLD=puma_portfolio_production.service
SUDOERS=/etc/sudoers.d/portfolio-puma
LOCAL=/etc/nginx/conf.d/portfolio_local.conf
UPSTREAM=/etc/nginx/conf.d/portfolio_upstream.conf

say() { echo "setup: $*"; }
die() { say "STOPPED: $*"; exit 1; }

[[ $EUID -eq 0 ]] || die "run with sudo"

restore_sites() {
  for site in "${SITES[@]}"; do cp -p "$BACKUP/$site" "$AVAILABLE/$site"; done
}

install_all() {
  nginx -t || die "nginx's config is already failing; nothing changed"
  curl -fsS -m 5 -o /dev/null http://127.0.0.1:3141/up ||
    die "the running app doesn't answer /up; deploy that first. Nothing changed"

  install -o root -g root -m 644 "$HERE/puma_portfolio@.service" /etc/systemd/system/
  install -o root -g root -m 755 "$HERE/portfolio-puma" /usr/local/sbin/portfolio-puma
  systemctl daemon-reload

  local rule
  rule=$(mktemp)
  echo "deploy ALL=(root) NOPASSWD: /usr/local/sbin/portfolio-puma deploy, /usr/local/sbin/portfolio-puma status" > "$rule"
  visudo -cf "$rule" || die "sudo rule rejected"
  install -o root -g root -m 440 "$rule" "$SUDOERS"
  rm -f "$rule"

  if [[ -f "$UPSTREAM" ]]; then
    say "a copy is already live, leaving it"
  else
    /usr/local/sbin/portfolio-puma deploy || die "the new copy didn't start; the sites are untouched"
  fi

  if [[ ! -d "$BACKUP" ]]; then
    mkdir -m 700 "$BACKUP"
    for site in "${SITES[@]}"; do cp -p "$AVAILABLE/$site" "$BACKUP/$site"; done
  fi
  for site in "${SITES[@]}"; do
    sed -i 's#proxy_pass http://127\.0\.0\.1:3141;#proxy_pass http://portfolio_app;#' "$AVAILABLE/$site"
    grep -q 'proxy_pass http://portfolio_app;' "$AVAILABLE/$site" ||
      { restore_sites; die "$site has no proxy_pass to change; sites restored"; }
  done
  if ! nginx -t; then
    restore_sites
    die "nginx rejected the sites; restored, still on the old service"
  fi
  systemctl reload nginx
  say "INSTALLED: the sites use the new copy, and the old service is still running"
  /usr/local/sbin/portfolio-puma status
}

finish() {
  grep -q 'proxy_pass http://portfolio_app;' "$AVAILABLE/ardesian" || die "run install first"
  /usr/local/sbin/portfolio-puma status
  local port
  port=$(grep -oE '127\.0\.0\.1:[0-9]+' "$UPSTREAM" | cut -d: -f2)
  curl -fsS -m 5 -o /dev/null "http://127.0.0.1:$port/up" || die "the live copy isn't answering"

  # Left enabled, it could take 3141 before nginx after a reboot and keep every site down.
  systemctl disable --now "$OLD"

  install -o root -g root -m 644 "$HERE/portfolio_local.conf" "$LOCAL"
  if ! nginx -t; then
    rm -f "$LOCAL"
    die "nginx rejected the 3141 listener; removed. The sites are fine, local senders are not"
  fi
  systemctl reload nginx
  for _ in 1 2 3 4 5; do
    sleep 1
    if curl -fsS -m 5 -o /dev/null http://127.0.0.1:3141/up; then
      say "FINISHED: the old service is off, and nginx answers 3141"
      return 0
    fi
  done
  die "3141 isn't answering. The sites are fine, local senders are not"
}

undo() {
  [[ -d "$BACKUP" ]] || die "no backup to go back to"
  systemctl is-active --quiet "$OLD" || die "the old service isn't running"
  restore_sites
  nginx -t || die "nginx rejected the restored sites; not reloaded"
  systemctl reload nginx
  say "UNDONE: the sites are back on the old service"
}

case "${1:-}" in
  install) install_all ;;
  finish) finish ;;
  undo) undo ;;
  *) echo "usage: setup.sh install|finish|undo" >&2; exit 2 ;;
esac
