#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-$ROOT_DIR/.env.prod}"
COMPOSE_FILE="${COMPOSE_FILE:-$ROOT_DIR/docker-compose.prod.yaml}"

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

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "missing command: $1"
}

main() {
  info "checking Drawry production deployment"
  [[ -f "$COMPOSE_FILE" ]] || fail "compose file not found: $COMPOSE_FILE"
  load_env

  require_command docker
  require_command tar

  [[ -n "${APP_NAME:-}" ]] || fail "APP_NAME is required"
  [[ -n "${APP_IMAGE:-}" ]] || fail "APP_IMAGE is required"
  [[ -n "${DATABASE_URL:-}" ]] || fail "DATABASE_URL is required"
  [[ -n "${HOST_DATA_DIR:-}" ]] || fail "HOST_DATA_DIR is required"

  local data_dir backup_dir
  data_dir="$(resolve_path "$HOST_DATA_DIR")"
  backup_dir="$(resolve_path "${BACKUP_DIR:-$HOST_DATA_DIR/backups}")"

  info "app name: $APP_NAME"
  info "image: $APP_IMAGE"
  info "data dir: $data_dir"
  info "backup dir: $backup_dir"

  mkdir -p "$data_dir" "$backup_dir"
  [[ -w "$data_dir" ]] || fail "data dir is not writable: $data_dir"
  [[ -w "$backup_dir" ]] || fail "backup dir is not writable: $backup_dir"

  docker network inspect web >/dev/null 2>&1 || fail "external docker network not found: web"
  docker inspect common-postgres >/dev/null 2>&1 || fail "common-postgres container not found"
  docker inspect drawry-app >/dev/null 2>&1 || info "drawry-app container does not exist yet"

  docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" config >/dev/null

  info "checking postgres connection from common-postgres"
  if [[ "${DATABASE_URL}" =~ /([^/?]+)(\?|$) ]]; then
    local db_name="${BASH_REMATCH[1]}"
    docker exec common-postgres pg_isready -d "$db_name" >/dev/null || fail "postgres is not ready for database: $db_name"
  else
    fail "cannot parse database name from DATABASE_URL"
  fi

  info "production deployment check passed"
}

main "$@"
