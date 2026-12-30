-- Run only in a disposable, empty, migrated DB with SET ROLE privilege.
BEGIN;
SET LOCAL search_path = cg,pg_catalog;
INSERT INTO roles VALUES ('owner'),('staff'),('customer'),('driver');
INSERT INTO users(id,subject,active)
 SELECT ('10000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid, 'fixture-'||n,true
 FROM generate_series(1,6) n;
INSERT INTO user_roles SELECT id, CASE subject
 WHEN 'fixture-1' THEN 'owner' WHEN 'fixture-2' THEN 'staff'
 WHEN 'fixture-3' THEN 'customer' WHEN 'fixture-4' THEN 'customer' ELSE 'driver' END FROM users;
INSERT INTO sessions(id,user_id,expires_at,mfa_at)
 SELECT replace(id::text,'10000000-','20000000-')::uuid, id, now()+interval '1 hour',NULL FROM users;
INSERT INTO profiles SELECT id,subject,NULL,NULL,NULL,'en' FROM users;
INSERT INTO vehicle_categories VALUES ('40000000-0000-4000-8000-000000000001','synthetic','test');
INSERT INTO enquiries(id,customer_id,reference,request_key,state,pickup,delivery,pickup_at,delivery_at,category_id,consent_at)
 SELECT replace(id::text,'10000000-','30000000-')::uuid,id,subject,'new','booked','{}','{}',now(),now()+interval '1 day','40000000-0000-4000-8000-000000000001',now()
 FROM users WHERE subject IN ('fixture-3','fixture-4');
INSERT INTO staff_assignments(enquiry_id,staff_id)
 SELECT id,'10000000-0000-4000-8000-000000000002' FROM enquiries WHERE reference='fixture-3';
INSERT INTO drivers(user_id,license_ref,valid_until,active)
 SELECT id,subject,current_date+1,true FROM users WHERE subject IN ('fixture-5','fixture-6');
INSERT INTO vehicles(registration,category_id,capacity_kg,active,own_fleet)
 SELECT 'synthetic',id,100,true,true FROM vehicle_categories;
INSERT INTO quotation_versions(enquiry_id,version,total_paise,expires_at,approved_by,approved_at,state,accepted_at)
 SELECT id,1,100,now()+interval '1 day','10000000-0000-4000-8000-000000000001',now(),'accepted',now()
 FROM enquiries;
INSERT INTO bookings(enquiry_id,quotation_id,customer_id,confirmed_by,state,terms_snapshot)
 SELECT e.id,q.id,e.customer_id,q.approved_by,'assigned','{}' FROM enquiries e JOIN quotation_versions q ON e.id=q.enquiry_id;
INSERT INTO trips(booking_id,state) SELECT id,'assigned' FROM bookings;
INSERT INTO assignments(trip_id,driver_id,vehicle_id,slot)
 SELECT t.id,'10000000-0000-4000-8000-000000000005',v.id,tstzrange(now(),now()+interval '1 day')
 FROM trips t JOIN bookings b ON b.id=t.booking_id CROSS JOIN vehicles v
 WHERE b.customer_id='10000000-0000-4000-8000-000000000003';
INSERT INTO invoices(booking_id,customer_id,number,issued_at,total_paise,billing_snapshot)
 SELECT id,customer_id,id::text,now(),100,'{}' FROM bookings;
INSERT INTO payments(intended_invoice_id,customer_id,method,provider,reference,amount_paise,state)
 SELECT id,customer_id,'online','mock',number,100,'pending' FROM invoices;

DO $negative$
BEGIN
 BEGIN
  INSERT INTO assignments(trip_id,driver_id,vehicle_id,slot)
   SELECT t.id,'10000000-0000-4000-8000-000000000006',v.id,tstzrange(now(),now()+interval '1 day')
   FROM trips t CROSS JOIN vehicles v WHERE t.id NOT IN (SELECT trip_id FROM assignments);
  RAISE EXCEPTION 'overlap allowed';
 EXCEPTION WHEN exclusion_violation THEN NULL;
 END;
 BEGIN
  INSERT INTO allocations(invoice_id,payment_id,customer_id,amount_paise)
   SELECT i.id,p.id,i.customer_id,100 FROM invoices i JOIN payments p USING(customer_id);
  RAISE EXCEPTION 'allocated pending funds';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
 BEGIN
  UPDATE bookings SET confirmed_by=customer_id;
  RAISE EXCEPTION 'customer confirmation allowed';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
 BEGIN
  UPDATE payments SET state='verified',paid_at=now(),verified_at=now();
  RAISE EXCEPTION 'missing gateway validation allowed';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 BEGIN
  UPDATE payments SET method='offline',state='verified',paid_at=now(),verified_at=now();
  RAISE EXCEPTION 'missing offline evidence and owner allowed';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 INSERT INTO payment_events(payment_id,provider,external_id,currency,capture_ref,validated,amount_paise)
 SELECT id,provider,reference,'INR',reference,true,101 FROM payments;
 BEGIN
  UPDATE payments p SET state='verified',paid_at=now(),verified_at=now(),verification_event_id=e.id
    FROM payment_events e WHERE p.id=e.payment_id;
  RAISE EXCEPTION 'mismatched capture amount allowed';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
 BEGIN
  INSERT INTO payment_events(payment_id,provider,external_id,currency,capture_ref,validated,amount_paise)
   SELECT id,provider,reference||'-replay','INR',reference,true,101 FROM payments;
  RAISE EXCEPTION 'duplicate capture allowed';
 EXCEPTION WHEN unique_violation THEN NULL;
 END;
 UPDATE payment_events SET amount_paise=100;
 UPDATE payments p SET state='verified',paid_at=now(),verified_at=now(),verification_event_id=e.id
    FROM payment_events e WHERE p.id=e.payment_id;
 BEGIN
  INSERT INTO allocations(invoice_id,payment_id,customer_id,amount_paise)
   SELECT i.id,p.id,i.customer_id,100 FROM invoices i JOIN payments p ON p.customer_id<>i.customer_id;
  RAISE EXCEPTION 'cross customer allocation allowed';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
 INSERT INTO allocations(invoice_id,payment_id,customer_id,amount_paise)
  SELECT i.id,p.id,i.customer_id,100 FROM invoices i JOIN payments p USING(customer_id);
 INSERT INTO ledger_entries(invoice_id) SELECT id FROM invoices;
 INSERT INTO ledger_entries(invoice_id,allocation_id) SELECT invoice_id,id FROM allocations;
 IF (SELECT count(*) FROM ledger_entries)<>4 THEN RAISE EXCEPTION 'missing ledger entries'; END IF;
END
$negative$;

SET LOCAL ROLE cg_runtime;
SET LOCAL cg.user_id = '';
SET LOCAL cg.session_id = '';
DO $checks$
DECLARE r record; visible boolean; n integer := 0;
BEGIN
 FOR r IN SELECT oid,relname,relrowsecurity,relforcerowsecurity FROM pg_class
   WHERE relnamespace='cg'::regnamespace AND relkind='r'
 LOOP
  n:=n+1;
  IF NOT r.relrowsecurity OR NOT r.relforcerowsecurity
    OR has_table_privilege(r.oid,'INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
    OR has_any_column_privilege(r.oid,'INSERT,UPDATE,REFERENCES')
    OR NOT EXISTS(SELECT FROM pg_policy WHERE polrelid=r.oid AND polname='maintenance')
  THEN RAISE EXCEPTION 'unsafe permissions on %',r.relname; END IF;
  IF r.relname IN ('sessions','outbox','idempotency_keys','gps_devices','payment_events','settings') THEN
    IF has_any_column_privilege(r.oid,'SELECT') THEN RAISE EXCEPTION 'sensitive access on %',r.relname; END IF;
  ELSE
    EXECUTE format('SELECT EXISTS(SELECT 1 FROM cg.%I)',r.relname) INTO visible;
    IF visible THEN RAISE EXCEPTION 'anonymous access on %',r.relname; END IF;
  END IF;
 END LOOP;
 IF n<>49 THEN RAISE EXCEPTION 'expected 49 tables, checked %',n; END IF;
END
$checks$;
DO $scopes$
DECLARE i integer; expected integer;
BEGIN
 FOR i IN 1..6 LOOP
  PERFORM set_config('cg.user_id','10000000-0000-4000-8000-00000000000'||i,true);
  PERFORM set_config('cg.session_id','20000000-0000-4000-8000-00000000000'||i,true);
  expected := CASE WHEN i IN (2,3,4) THEN 1 ELSE 0 END;
  IF (SELECT count(*) FROM enquiries)<>expected OR (SELECT count(*) FROM bookings)<>expected
     OR (SELECT count(*) FROM invoices)<>(CASE WHEN i IN (3,4) THEN 1 ELSE 0 END)
     OR (SELECT count(*) FROM trips)<>(CASE WHEN i IN (2,3,4,5) THEN 1 ELSE 0 END)
     OR (SELECT count(*) FROM profiles)<>(CASE WHEN i=1 THEN 0 ELSE 1 END)
     OR (SELECT count(*) FROM ledger_entries)<>(CASE WHEN i IN (3,4) THEN 2 ELSE 0 END)
     OR EXISTS(SELECT FROM invoices WHERE customer_id<>actor())
     OR EXISTS(SELECT FROM bookings WHERE i IN (3,4) AND customer_id<>actor())
  THEN RAISE EXCEPTION 'wrong access for actor %',i; END IF;
 END LOOP;
 PERFORM set_config('cg.user_id','10000000-0000-4000-8000-000000000003',true);
 IF actor() IS NOT NULL THEN RAISE EXCEPTION 'subject mismatch allowed'; END IF;
END
$scopes$;
RESET ROLE;
UPDATE sessions SET mfa_at=issued_at;
UPDATE sessions SET revoked_at=now() WHERE user_id='10000000-0000-4000-8000-000000000003';
SET LOCAL ROLE cg_runtime;
SET LOCAL cg.user_id='10000000-0000-4000-8000-000000000001';
SET LOCAL cg.session_id='20000000-0000-4000-8000-000000000001';
DO $$ BEGIN IF (SELECT count(*) FROM invoices)<>2 THEN RAISE EXCEPTION 'owner MFA failure'; END IF; END $$;
SET LOCAL cg.user_id='10000000-0000-4000-8000-000000000003';
SET LOCAL cg.session_id='20000000-0000-4000-8000-000000000003';
DO $$ BEGIN IF actor() IS NOT NULL THEN RAISE EXCEPTION 'revoked session allowed'; END IF; END $$;
RESET ROLE;
UPDATE user_roles SET active=false WHERE role_code='driver';
SET LOCAL ROLE cg_runtime;
SET LOCAL cg.user_id='10000000-0000-4000-8000-000000000005';
SET LOCAL cg.session_id='20000000-0000-4000-8000-000000000005';
DO $$ BEGIN IF actor() IS NOT NULL OR EXISTS(SELECT FROM trips) THEN
 RAISE EXCEPTION 'deactivated role allowed'; END IF; END $$;
ROLLBACK;
