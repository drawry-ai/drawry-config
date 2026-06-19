#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-$ROOT_DIR/.env.prod}"
COMPOSE_FILE="${COMPOSE_FILE:-$ROOT_DIR/docker-compose.prod.yaml}"
KEEP_BACKUPS="${KEEP_BACKUPS:-3}"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

info() {
  echo "==> $*"
}

load_env() {
  [[ -f "$ENV_FILE" ]] || fail ".env.prod not found: $ENV_FILE"
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
}

resolve_path() {
  local value="$1"
  if [[ "$value" = /* ]]; then
    printf '%s\n' "$value"
  else
    printf '%s\n' "$ROOT_DIR/$value"
  fi
}

pg_url() {
  printf '%s\n' "${DATABASE_URL/postgresql+psycopg:\/\//postgresql:\/\/}"
}

safe_name() {
  printf '%s\n' "$1" | tr '/:@' '---' | tr -cs 'A-Za-z0-9_.-' '-'
}

current_running_image() {
  docker inspect drawry-app --format '{{.Config.Image}}' 2>/dev/null || true
}

write_meta() {
  local meta_file="$1"
  cat >"$meta_file" <<EOF
BACKUP_ID="$BACKUP_ID"
CREATED_AT="$CREATED_AT"
TARGET_IMAGE="$APP_IMAGE"
RESTORE_IMAGE="$RESTORE_IMAGE"
DB_BACKUP="$BACKUP_DIR_CURRENT/db.dump"
DATA_BACKUP="$BACKUP_DIR_CURRENT/data.tar.gz"
EOF
}

backup_database() {
  info "backing up postgres database"
  local url
  url="$(pg_url)"
  docker exec -e PG_URL="$url" common-postgres sh -lc 'pg_dump --format=custom "$PG_URL"' >"$BACKUP_DIR_CURRENT/db.dump"
  [[ -s "$BACKUP_DIR_CURRENT/db.dump" ]] || fail "database backup is empty"
}

backup_data_dir() {
  info "backing up data directory"
  mkdir -p "$DATA_DIR"
  tar -C "$DATA_DIR" --exclude './backups' -czf "$BACKUP_DIR_CURRENT/data.tar.gz" .
}

record_deployment() {
  local log_file="$BACKUP_ROOT/deployments.log"
  printf '%s target=%s restore=%s backup=%s\n' \
    "$CREATED_AT" "$APP_IMAGE" "$RESTORE_IMAGE" "$BACKUP_ID" >>"$log_file"
}

cleanup_old_backups() {
  info "keeping latest $KEEP_BACKUPS backup sets"
  find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort -r | tail -n +"$((KEEP_BACKUPS + 1))" | while read -r old_dir; do
    [[ -n "$old_dir" ]] || continue
    rm -rf "$old_dir"
  done
}

main() {
  "$ROOT_DIR/scripts/prod-check.sh"
  load_env

  [[ -n "${APP_IMAGE:-}" ]] || fail "APP_IMAGE is required"
  [[ -n "${HOST_DATA_DIR:-}" ]] || fail "HOST_DATA_DIR is required"

  DATA_DIR="$(resolve_path "$HOST_DATA_DIR")"
  BACKUP_ROOT="$(resolve_path "${BACKUP_DIR:-$HOST_DATA_DIR/backups}")"
  CREATED_AT="$(date '+%Y-%m-%dT%H:%M:%S%z')"
  BACKUP_ID="$(date '+%Y%m%d_%H%M%S')_before_$(safe_name "$APP_IMAGE")"
  BACKUP_DIR_CURRENT="$BACKUP_ROOT/$BACKUP_ID"
  RESTORE_IMAGE="$(current_running_image)"
  RESTORE_IMAGE="${RESTORE_IMAGE:-$APP_IMAGE}"

  mkdir -p "$BACKUP_DIR_CURRENT"

  info "target image: $APP_IMAGE"
  info "restore image if rollback: $RESTORE_IMAGE"
  info "backup id: $BACKUP_ID"

  backup_database
  backup_data_dir
  write_meta "$BACKUP_DIR_CURRENT/meta.env"

  info "pulling target image"
  docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" pull app

  info "starting app"
  docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" up -d app

  record_deployment
  cleanup_old_backups

  info "deployment finished"
}

main "$@"
