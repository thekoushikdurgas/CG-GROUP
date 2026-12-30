BEGIN;
DROP FUNCTION cg.trip_milestones(uuid);
DROP FUNCTION cg.workflow(text,uuid,uuid,jsonb);
DROP POLICY wizard_read ON cg.vehicle_categories;
DROP FUNCTION cg.authenticate(bytea);
DROP TABLE cg.session_tokens;
COMMIT;
