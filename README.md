# Drawry Config

This repository is the production deployment-control repo for Drawry.

It does not contain application source code. It only contains Docker Compose, deployment scripts, rollback scripts, and safe example config.

## Server Layout

Recommended server layout:

```text
~/data/drawry/
  docker-compose.prod.yaml
  .env.prod
  scripts/
    prod-check.sh
    prod-deploy.sh
    prod-rollback.sh

~/data/data/drawry/
  backups/
  uploads/
  generated/
```

The real `.env.prod` stays on the server and must not be committed.

## First Setup

```bash
cd ~/data/drawry
cp .env.prod.example .env.prod
vi .env.prod
chmod +x scripts/*.sh
bash scripts/prod-check.sh
```

Required existing server services:

- external Docker network: `web`
- container `common-postgres` on network `web`
- first-layer Nginx on network `web`, proxying to `http://drawry-app:80`

## Deploy

`APP_IMAGE` in `.env.prod` must point to the image you want to deploy. Prefer immutable SHA tags:

```env
APP_IMAGE=ghcr.io/drawry-ai/drawry:sha-abc1234
```

Then deploy:

```bash
cd ~/data/drawry
bash scripts/prod-deploy.sh
```

The deploy script does this:

1. runs production checks
2. backs up PostgreSQL to `BACKUP_DIR`
3. backs up `HOST_DATA_DIR`, excluding `backups`
4. pulls `APP_IMAGE`
5. starts `drawry-app`
6. records deployment metadata
7. keeps the latest 3 backup sets by default

Override backup retention if needed:

```bash
KEEP_BACKUPS=5 bash scripts/prod-deploy.sh
```

## Rollback

List rollback points:

```bash
cd ~/data/drawry
bash scripts/prod-rollback.sh list
```

Rollback to one backup:

```bash
bash scripts/prod-rollback.sh to 20260620_120000_before_ghcr.io-drawry-ai-drawry-sha-abc1234
```

Rollback restores three things together:

- `APP_IMAGE` in `.env.prod`
- PostgreSQL dump
- `HOST_DATA_DIR` files

This can overwrite data created after the selected backup. The script asks for manual confirmation before restoring.

For non-interactive emergency use:

```bash
bash scripts/prod-rollback.sh to <backup_id> --yes
```

## GitHub Actions CD

The application repo should:

1. build and push `ghcr.io/drawry-ai/drawry:main`
2. build and push an immutable SHA tag
3. SSH to the server
4. `cd ~/data/drawry`
5. `git pull`
6. update `.env.prod` `APP_IMAGE` to the SHA tag
7. run `bash scripts/prod-deploy.sh`

The server does not need application source code.
