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

usage() {
  cat <<'EOF'
Usage:
  bash scripts/prod-rollback.sh list
  bash scripts/prod-rollback.sh to <backup_id> [--yes]

Rollback restores three things together:
  1. APP_IMAGE in .env.prod
  2. PostgreSQL database dump
  3. HOST_DATA_DIR files

This can overwrite data created after the selected backup.
EOF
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

backup_root() {
  load_env
  [[ -n "${HOST_DATA_DIR:-}" ]] || fail "HOST_DATA_DIR is required"
  resolve_path "${BACKUP_DIR:-$HOST_DATA_DIR/backups}"
}

list_backups() {
  local root
  root="$(backup_root)"
  [[ -d "$root" ]] || fail "backup dir not found: $root"

  local metas=()
  mapfile -t metas < <(find "$root" -mindepth 2 -maxdepth 2 -name meta.env | sort -r)

  if [[ "${#metas[@]}" -eq 0 ]]; then
    info "no rollback backups found"
    return
  fi

  local meta
  for meta in "${metas[@]}"; do
    # shellcheck disable=SC1090
    source "$meta"
    printf '%s\n  created: %s\n  restore image: %s\n  target image:  %s\n\n' \
      "$BACKUP_ID" "$CREATED_AT" "$RESTORE_IMAGE" "$TARGET_IMAGE"
  done
}

set_env_value() {
  local key="$1"
  local value="$2"
  local tmp
  tmp="$(mktemp)"
  awk -v key="$key" -v value="$value" '
    BEGIN { done = 0 }
    $0 ~ "^" key "=" {
      print key "=" value
      done = 1
      next
    }
    { print }
    END {
      if (done == 0) {
        print key "=" value
      }
    }
  ' "$ENV_FILE" >"$tmp"
  mv "$tmp" "$ENV_FILE"
}

confirm_rollback() {
  local yes="$1"
  if [[ "$yes" == "yes" ]]; then
    return
  fi

  echo
  echo "Rollback target: $BACKUP_ID"
  echo "Restore image:   $RESTORE_IMAGE"
  echo "DB backup:       $DB_BACKUP"
  echo "Data backup:     $DATA_BACKUP"
  echo
  echo "This will overwrite PostgreSQL and HOST_DATA_DIR with the selected backup."
  read -r -p "Type ROLLBACK to continue: " answer
  [[ "$answer" == "ROLLBACK" ]] || fail "rollback cancelled"
}

restore_database() {
  info "restoring postgres database"
  local url
  url="$(pg_url)"
  [[ -f "$DB_BACKUP" ]] || fail "db backup not found: $DB_BACKUP"
  docker exec -i -e PG_URL="$url" common-postgres sh -lc \
    'pg_restore --clean --if-exists --no-owner --dbname="$PG_URL"' <"$DB_BACKUP"
}

restore_data_dir() {
  info "restoring data directory"
  [[ -f "$DATA_BACKUP" ]] || fail "data backup not found: $DATA_BACKUP"
  mkdir -p "$DATA_DIR" "$BACKUP_ROOT"
  find "$DATA_DIR" -mindepth 1 -maxdepth 1 ! -name backups -exec rm -rf {} +
  tar -C "$DATA_DIR" -xzf "$DATA_BACKUP"
}

rollback_to() {
  local backup_id="$1"
  local yes="${2:-no}"

  load_env
  DATA_DIR="$(resolve_path "$HOST_DATA_DIR")"
  BACKUP_ROOT="$(resolve_path "${BACKUP_DIR:-$HOST_DATA_DIR/backups}")"

  local meta="$BACKUP_ROOT/$backup_id/meta.env"
  [[ -f "$meta" ]] || fail "backup meta not found: $meta"
  # shellcheck disable=SC1090
  source "$meta"

  confirm_rollback "$yes"

  info "stopping app"
  docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" stop app || true

  restore_database
  restore_data_dir

  info "switching APP_IMAGE to $RESTORE_IMAGE"
  set_env_value APP_IMAGE "$RESTORE_IMAGE"

  info "pulling rollback image"
  docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" pull app

  info "starting app"
  docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" up -d app

  info "rollback finished"
}

main() {
  local command="${1:-}"
  case "$command" in
    list)
      list_backups
      ;;
    to)
      [[ -n "${2:-}" ]] || fail "backup_id is required"
      if [[ "${3:-}" == "--yes" ]]; then
        rollback_to "$2" yes
      else
        rollback_to "$2" no
      fi
      ;;
    -h|--help|help|"")
      usage
      ;;
    *)
      usage
      fail "unknown command: $command"
      ;;
  esac
}

main "$@"
