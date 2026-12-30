-- Isolated test DB only. Use a random token per test session, never store the clear token.
BEGIN;
SET LOCAL search_path=cg,pg_catalog;
INSERT INTO roles VALUES ('customer'),('owner') ON CONFLICT DO NOTHING;
INSERT INTO users(id,subject,active)
 SELECT ('a0000000-0000-4000-8000-00000000000'||i)::uuid,'core-test-'||i,true
 FROM generate_series(1,3) i;
INSERT INTO user_roles(user_id,role_code)
 SELECT id,CASE WHEN subject='core-test-1' THEN 'owner' ELSE 'customer' END FROM users
 WHERE subject IN ('core-test-1','core-test-2','core-test-3');
INSERT INTO sessions(id,user_id,expires_at,mfa_at)
 SELECT replace(id::text,'a0000000','b0000000')::uuid,id,now()+interval '1 hour',now()
 FROM users WHERE subject IN ('core-test-1','core-test-2','core-test-3');
INSERT INTO session_tokens(session_id,digest)
 VALUES('b0000000-0000-4000-8000-000000000002',sha256(convert_to(gen_random_uuid()::text,'UTF8')));
INSERT INTO vehicle_categories VALUES('c0000000-0000-4000-8000-000000000001','core-test','test');
SET LOCAL ROLE cg_runtime;
DO $$
DECLARE
 req jsonb;
 quote jsonb;
 book jsonb;
 k uuid:=gen_random_uuid();
 data jsonb:=jsonb_build_object('pickup',jsonb_build_object('address_line','test'),
    'delivery',jsonb_build_object('address_line','test'),'pickup_at',now()+interval '2 days',
    'delivery_at',now()+interval '3 days','category_id','c0000000-0000-4000-8000-000000000001',
    'cargo_items',jsonb_build_array(jsonb_build_object('goods','test','weight_g',1,'packages',1)));
BEGIN
 IF has_table_privilege('cg.session_tokens','SELECT,INSERT,UPDATE,DELETE')
   OR EXISTS(SELECT FROM cg.authenticate(sha256('invalid'::bytea)))
 THEN RAISE EXCEPTION 'token leak'; END IF;
 PERFORM set_config('cg.user_id','a0000000-0000-4000-8000-000000000002',true);
 PERFORM set_config('cg.session_id','b0000000-0000-4000-8000-000000000002',true);
 req:=cg.workflow('create',NULL,k,data);
 IF req<>cg.workflow('create',NULL,k,data) THEN RAISE EXCEPTION 'wrong replay'; END IF;
 BEGIN
  PERFORM cg.workflow('create',NULL,k,'{}');
  RAISE EXCEPTION 'changed replay';
 EXCEPTION WHEN SQLSTATE 'CG409' THEN NULL;
 END;
 PERFORM set_config('cg.user_id','a0000000-0000-4000-8000-000000000003',true);
 PERFORM set_config('cg.session_id','b0000000-0000-4000-8000-000000000003',true);
 BEGIN
  PERFORM cg.workflow('submit',(req->>'id')::uuid,gen_random_uuid(),'{"expected_revision":1,"consent":"accepted"}');
  RAISE EXCEPTION 'foreign request';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 PERFORM set_config('cg.user_id','a0000000-0000-4000-8000-000000000002',true);
 PERFORM set_config('cg.session_id','b0000000-0000-4000-8000-000000000002',true);
 PERFORM cg.workflow('submit',(req->>'id')::uuid,gen_random_uuid(),'{"expected_revision":1,"consent":"accepted"}');
 PERFORM set_config('cg.user_id','a0000000-0000-4000-8000-000000000001',true);
 PERFORM set_config('cg.session_id','b0000000-0000-4000-8000-000000000001',true);
 quote:=cg.workflow('draft',(req->>'id')::uuid,gen_random_uuid(),jsonb_build_object('expires_at',now()+interval '1 day',
  'items',jsonb_build_array(jsonb_build_object('description','test','amount_paise',123))));
 PERFORM cg.workflow('send',(quote->>'id')::uuid,gen_random_uuid(),'{"expected_revision":1,"version":1}');
 PERFORM set_config('cg.user_id','a0000000-0000-4000-8000-000000000002',true);
 PERFORM set_config('cg.session_id','b0000000-0000-4000-8000-000000000002',true);
 PERFORM cg.workflow('accept',(quote->>'id')::uuid,gen_random_uuid(),'{"expected_revision":2,"version":1}');
 BEGIN
  PERFORM cg.workflow('confirm',(quote->>'id')::uuid,gen_random_uuid(),'{"expected_revision":3,"version":1}');
  RAISE EXCEPTION 'customer confirmation';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 PERFORM set_config('cg.user_id','a0000000-0000-4000-8000-000000000001',true);
 PERFORM set_config('cg.session_id','b0000000-0000-4000-8000-000000000001',true);
 book:=cg.workflow('confirm',(quote->>'id')::uuid,gen_random_uuid(),'{"expected_revision":3,"version":1}');
 IF book->>'state'<>'confirmed' OR NOT EXISTS(SELECT FROM cg.trips WHERE booking_id=(book->>'id')::uuid)
 THEN RAISE EXCEPTION 'confirmation failed'; END IF;
END $$;
ROLLBACK;
