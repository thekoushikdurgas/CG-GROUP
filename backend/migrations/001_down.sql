-- Destructive. Use only for a disposable baseline or after a tested restore.
BEGIN;
DROP SCHEMA cg CASCADE;
DROP ROLE cg_runtime;
-- Retain shared btree_gist.
COMMIT;
