-- Up Migration
-- node-pg-migrate creates pgmigrations before the first migration runs, so that migration's
-- "grant ... on all tables" and "on all sequences" also covered it. Only the owner, which
-- runs migrations, needs it.

revoke all on table pgmigrations from app_rw;
revoke all on sequence pgmigrations_id_seq from app_rw;

-- Down Migration

-- Deliberately does nothing: undoing this must not give the app role that access back.
select 1;
