-- Run after 002_access fixture statements, in the same rollback-only transaction.
RESET ROLE;
INSERT INTO roles VALUES ('driver') ON CONFLICT DO NOTHING;
INSERT INTO users(id, subject, active) VALUES ('d0000000-0000-4000-8000-000000000001','dispatch-test',true);
INSERT INTO user_roles(user_id,role_code) VALUES ('d0000000-0000-4000-8000-000000000001','driver');
INSERT INTO drivers(user_id,license_ref,valid_until,active)
 VALUES ('d0000000-0000-4000-8000-000000000001','synthetic',current_date+30,true);
INSERT INTO vehicles(id,registration,category_id,capacity_kg,active,own_fleet)
 VALUES ('d0000000-0000-4000-8000-000000000002','synthetic','c0000000-0000-4000-8000-000000000001',10,true,true);
INSERT INTO media_assets(id,uploader_id,purpose)
 VALUES ('d0000000-0000-4000-8000-000000000003','a0000000-0000-4000-8000-000000000001','document');
INSERT INTO media_versions(id,asset_id,version,object_key,mime,bytes,scan_state)
 VALUES ('d0000000-0000-4000-8000-000000000004','d0000000-0000-4000-8000-000000000003',1,'synthetic','image/png',1,'clean');
INSERT INTO vehicle_documents(vehicle_id,kind,media_version_id,expires_on)
 VALUES ('d0000000-0000-4000-8000-000000000002','synthetic','d0000000-0000-4000-8000-000000000004',current_date+30);
SET LOCAL ROLE cg_runtime;
DO $$
DECLARE
 target uuid;
 result jsonb;
 key uuid := gen_random_uuid();
 payload jsonb := jsonb_build_object('driver_id','d0000000-0000-4000-8000-000000000001',
  'vehicle_id','d0000000-0000-4000-8000-000000000002','expected_revision',1,
  'start_at',now()+interval '2 days','end_at',now()+interval '3 days');
BEGIN
 SELECT b.id INTO STRICT target FROM bookings b JOIN enquiries e ON e.id=b.enquiry_id
 JOIN users u ON u.id=e.customer_id WHERE u.subject='core-test-2';
 PERFORM set_config('cg.user_id','a0000000-0000-4000-8000-000000000002',true);
 PERFORM set_config('cg.session_id','b0000000-0000-4000-8000-000000000002',true);
 BEGIN
  PERFORM cg.assign_booking(target,key,payload);
  RAISE EXCEPTION 'Customer could dispatch';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 PERFORM set_config('cg.user_id','a0000000-0000-4000-8000-000000000001',true);
 PERFORM set_config('cg.session_id','b0000000-0000-4000-8000-000000000001',true);
 result:=cg.assign_booking(target,key,payload);
 IF result<>cg.assign_booking(target,key,payload) OR result->>'state'<>'assigned'
   OR (SELECT count(*) FROM assignments a JOIN trips t ON t.id=a.trip_id
       WHERE t.booking_id=target AND a.id=(result->>'id')::uuid AND t.state='assigned')<>1
   OR (SELECT state FROM bookings WHERE id=target)<>'assigned'
 THEN RAISE EXCEPTION 'Dispatch or replay did not persist';
 END IF;
 BEGIN
  PERFORM cg.assign_booking(target,key,payload || '{"expected_revision":2}');
  RAISE EXCEPTION 'Changed replay accepted';
 EXCEPTION WHEN SQLSTATE 'CG409' THEN NULL;
 END;
END $$;
ROLLBACK;
