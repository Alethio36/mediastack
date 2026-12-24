#!/bin/sh
# drafts/matrix/initdb/10-mas.sh — MAS's own database and user, beside
# Synapse's (DRAFT). PostgreSQL's image runs this once, at the first start
# of an empty data folder; the password comes from the container's
# environment (MAS_DB_PASSWORD), never this file. C collation as Synapse's.
set -eu
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
    -v pw="$MAS_DB_PASSWORD" <<'SQL'
CREATE ROLE mas LOGIN PASSWORD :'pw';
CREATE DATABASE mas OWNER mas ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0;
SQL
