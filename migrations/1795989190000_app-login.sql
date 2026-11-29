-- Up Migration
-- The live app's own database login, so it doesn't connect as the owner.
-- It holds no access itself: inherit is off, so it has to "set local role app_rw" first, as
-- withUser() does. Created without login or a password. Those are set separately on each Neon
-- branch, with a different password each time, so no password is ever in a migration.
-- Created here in SQL because roles made in the Neon Console join neon_superuser, which
-- bypasses row-level security. Plain "create role" stops if the name is already taken.

create role app_login nologin noinherit;
grant app_rw to app_login with inherit false, set true;

-- Down Migration

-- Stops the app from connecting anywhere it uses this login.
drop role if exists app_login;
