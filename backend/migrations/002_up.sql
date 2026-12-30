-- Synthetic fixtures: one independently random token per test session, digest only.
BEGIN;
CREATE TABLE cg.session_tokens (
 session_id uuid PRIMARY KEY REFERENCES cg.sessions ON DELETE CASCADE,
 digest bytea NOT NULL UNIQUE CHECK(octet_length(digest)=32)
);
ALTER TABLE cg.session_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE cg.session_tokens FORCE ROW LEVEL SECURITY;
CREATE POLICY maintenance ON cg.session_tokens TO CURRENT_USER USING(true) WITH CHECK(true);
REVOKE ALL ON cg.session_tokens FROM PUBLIC,cg_runtime;

CREATE FUNCTION cg.authenticate(token_digest bytea) RETURNS TABLE(user_id uuid, session_id uuid)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,cg,pg_temp AS $$
 SELECT s.user_id,s.id FROM cg.session_tokens t JOIN cg.sessions s ON s.id=t.session_id
 JOIN cg.users u ON u.id=s.user_id
 WHERE t.digest=token_digest AND u.active AND s.revoked_at IS NULL
 AND s.issued_at<=statement_timestamp() AND s.expires_at>statement_timestamp()
 AND EXISTS(SELECT FROM cg.user_roles r WHERE r.user_id=u.id AND r.active)
 AND (NOT EXISTS(SELECT FROM cg.user_roles r WHERE r.user_id=u.id AND r.active AND r.role_code='owner')
 OR s.mfa_at BETWEEN s.issued_at AND statement_timestamp())
$$;
REVOKE ALL ON FUNCTION cg.authenticate(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION cg.authenticate(bytea) TO cg_runtime;
CREATE POLICY wizard_read ON cg.vehicle_categories FOR SELECT TO cg_runtime USING(cg.actor() IS NOT NULL);

CREATE FUNCTION cg.workflow(op text, target uuid, token uuid, body jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,cg,pg_temp AS $$
DECLARE
 uid uuid := cg.actor();
 owner_ok boolean := cg.has_role('owner');
 customer_ok boolean := cg.has_role('customer');
 fingerprint text := encode(sha256(convert_to(jsonb_build_array(target,body)::text,'UTF8')),'hex');
 old_key cg.idempotency_keys;
 e cg.enquiries;
 q cg.quotation_versions;
 b cg.bookings;
 item jsonb;
 amount bigint;
 expected bigint := (body->>'expected_revision')::bigint;
 current_id uuid := target;
 event_id uuid := gen_random_uuid();
 previous text;
 phase text;
 rev bigint;
 kind text;
 receipt jsonb;
BEGIN
 IF uid IS NULL OR op IS NULL OR token IS NULL OR body IS NULL THEN RAISE insufficient_privilege; END IF;
 PERFORM 1 FROM cg.sessions WHERE id::text=current_setting('cg.session_id') AND user_id=uid
   AND revoked_at IS NULL AND expires_at>clock_timestamp() FOR SHARE;
 IF NOT FOUND THEN RAISE insufficient_privilege; END IF;
 -- Lock parent first and reauthorize before even an identical replay.
 IF op='create' THEN
   IF NOT customer_ok OR target IS NOT NULL THEN RAISE insufficient_privilege; END IF;
   current_id:=gen_random_uuid();
 ELSIF op IN ('submit','save','draft') THEN
   SELECT * INTO e FROM cg.enquiries WHERE id=target FOR UPDATE;
   IF NOT FOUND THEN RAISE NO_DATA_FOUND; END IF;
   IF op='draft' THEN
     IF NOT (owner_ok OR cg.assigned_work(e.id)) THEN RAISE insufficient_privilege; END IF;
   ELSIF NOT customer_ok OR e.customer_id<>uid THEN RAISE insufficient_privilege;
   END IF;
 ELSIF op IN ('send','accept','decline','request-revision','confirm') THEN
   SELECT * INTO e FROM cg.enquiries WHERE id=(SELECT enquiry_id FROM cg.quotation_versions WHERE id=target) FOR UPDATE;
   SELECT * INTO q FROM cg.quotation_versions WHERE id=target FOR UPDATE;
   IF NOT FOUND THEN RAISE NO_DATA_FOUND; END IF;
   IF op IN ('send','confirm') THEN
     IF NOT owner_ok THEN RAISE insufficient_privilege; END IF;
   ELSIF NOT customer_ok OR e.customer_id<>uid THEN RAISE insufficient_privilege;
   END IF;
 ELSIF op='request-cancellation' THEN
   SELECT * INTO b FROM cg.bookings WHERE id=target FOR UPDATE;
   IF NOT FOUND OR NOT customer_ok OR b.customer_id<>uid THEN RAISE insufficient_privilege; END IF;
 ELSE RAISE insufficient_privilege;
 END IF;

 INSERT INTO cg.idempotency_keys(actor_id,operation,request_key,request_digest,expires_at)
 VALUES(uid,op,token::text,fingerprint,now()+interval '7 days') ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN
   SELECT * INTO STRICT old_key FROM cg.idempotency_keys WHERE actor_id=uid AND operation=op AND request_key=token::text;
   IF old_key.request_digest<>fingerprint OR old_key.expires_at<=clock_timestamp() THEN RAISE SQLSTATE 'CG409'; END IF;
   RETURN old_key.response_snapshot;
 END IF;

 IF op IN ('create','save','submit') THEN
   kind:='enquiry';
   previous:=e.state;
   IF op='create' THEN
     INSERT INTO cg.enquiries(id,customer_id,reference,request_key,state)
     VALUES(current_id,uid,'CG-'||current_id,token::text,'draft');
   ELSIF e.state<>'draft' OR expected IS DISTINCT FROM e.revision THEN RAISE SQLSTATE 'CG409';
   END IF;
   IF op='submit' THEN
     IF body->>'consent' IS DISTINCT FROM 'accepted' OR e.pickup_at IS NULL OR e.pickup_at<=clock_timestamp()
       OR NOT EXISTS(SELECT FROM cg.cargo_items WHERE enquiry_id=e.id) THEN RAISE SQLSTATE 'CG422'; END IF;
     UPDATE cg.enquiries SET state='submitted',consent_at=now(),revision=revision+1 WHERE id=e.id RETURNING * INTO e;
   ELSE
     UPDATE cg.enquiries SET pickup=coalesce(body->'pickup',pickup), delivery=coalesce(body->'delivery',delivery),
       pickup_at=coalesce((body->>'pickup_at')::timestamptz,pickup_at),
       delivery_at=coalesce((body->>'delivery_at')::timestamptz,delivery_at),
       category_id=coalesce((body->>'category_id')::uuid,category_id),
       requirements=coalesce(body->>'requirements',requirements),
       revision=revision+CASE WHEN op='create' THEN 0 ELSE 1 END
       WHERE id=current_id RETURNING * INTO e;
     IF body ? 'cargo_items' THEN
       DELETE FROM cg.cargo_items WHERE enquiry_id=current_id;
       FOR item IN SELECT value FROM jsonb_array_elements(body->'cargo_items') LOOP
         INSERT INTO cg.cargo_items(enquiry_id,goods,packages,weight_g,dimensions_mm,handling)
         VALUES(current_id,item->>'goods',(item->>'packages')::int,(item->>'weight_g')::bigint,
           item-ARRAY['goods','packages','weight_g','handling'],item->>'handling');
       END LOOP;
     END IF;
   END IF;
   phase:=e.state; rev:=e.revision;
 ELSIF op='draft' THEN
   kind:='quotation';
   IF e.state NOT IN ('submitted','quoted') OR EXISTS(SELECT FROM cg.quotation_versions WHERE enquiry_id=e.id AND state='accepted')
     THEN RAISE SQLSTATE 'CG409'; END IF;
   SELECT sum((value->>'amount_paise')::bigint) INTO amount FROM jsonb_array_elements(body->'items');
   IF amount>9007199254740991 OR (body->>'expires_at')::timestamptz<=clock_timestamp() THEN RAISE SQLSTATE 'CG422'; END IF;
   INSERT INTO cg.quotation_versions(enquiry_id,version,total_paise,expires_at,state)
   SELECT e.id,coalesce(max(version),0)+1,amount,(body->>'expires_at')::timestamptz,'draft'
   FROM cg.quotation_versions WHERE enquiry_id=e.id RETURNING * INTO q;
   FOR item IN SELECT value FROM jsonb_array_elements(body->'items') LOOP
     -- Manual quotations only until approved rate engine integration.
     IF item ? 'pricing_rule_id' OR item ? 'distance_m' OR item ? 'distance_source' THEN RAISE SQLSTATE 'CG422'; END IF;
     INSERT INTO cg.quotation_items(quotation_id,description,amount_paise)
     VALUES(q.id,item->>'description',(item->>'amount_paise')::bigint);
   END LOOP;
   current_id:=q.id; phase:=q.state; rev:=q.revision;
 ELSIF op='request-cancellation' THEN
   kind:='booking'; previous:=b.state;
   IF expected IS DISTINCT FROM b.revision OR b.state NOT IN ('confirmed','assigned') OR b.cancellation_requested_at IS NOT NULL
     OR EXISTS(SELECT FROM cg.trips WHERE booking_id=b.id AND state NOT IN ('planned','assigned'))
     THEN RAISE SQLSTATE 'CG409'; END IF;
   UPDATE cg.bookings SET cancellation_requested_at=now(),cancellation_request_reason=body->>'reason',revision=revision+1
     WHERE id=b.id RETURNING * INTO b;
   phase:=b.state; rev:=b.revision;
 ELSE
   IF expected IS DISTINCT FROM q.revision OR (body->>'version')::int IS DISTINCT FROM q.version
     OR e.state NOT IN ('submitted','quoted') THEN RAISE SQLSTATE 'CG409'; END IF;
   kind:='quotation'; previous:=q.state;
   IF op='confirm' THEN
     IF q.state<>'accepted' THEN RAISE SQLSTATE 'CG409'; END IF;
     INSERT INTO cg.bookings(enquiry_id,quotation_id,customer_id,confirmed_by,state,terms_snapshot)
     VALUES(e.id,q.id,e.customer_id,uid,'confirmed',jsonb_build_object('quotation_id',q.id,'version',q.version))
     RETURNING * INTO b;
     INSERT INTO cg.trips(booking_id,state) VALUES(b.id,'planned');
     UPDATE cg.enquiries SET state='booked',revision=revision+1 WHERE id=e.id;
     kind:='booking'; current_id:=b.id; previous:=NULL; phase:=b.state; rev:=b.revision;
   ELSE
     IF q.expires_at<=clock_timestamp() THEN RAISE SQLSTATE 'CG409'; END IF;
     IF op='send' THEN
       IF q.state<>'draft' OR EXISTS(SELECT FROM cg.quotation_versions WHERE enquiry_id=e.id AND
         (state='accepted' OR version>q.version)) THEN RAISE SQLSTATE 'CG409'; END IF;
       WITH replaced AS (
         UPDATE cg.quotation_versions SET state='superseded',revision=revision+1
         WHERE enquiry_id=e.id AND state='sent' RETURNING id
       ) INSERT INTO cg.audit_events(actor_id,request_id,action,aggregate_type,aggregate_id,before_state,after_state)
         SELECT uid,event_id,'supersede','quotation',id::text,'sent','superseded' FROM replaced;
       UPDATE cg.enquiries SET state='quoted',revision=revision+1 WHERE id=e.id;
       UPDATE cg.quotation_versions SET approved_by=uid,approved_at=clock_timestamp(),state='sent',revision=revision+1
         WHERE id=q.id RETURNING * INTO q;
     ELSE
       IF q.state<>'sent' THEN RAISE SQLSTATE 'CG409'; END IF;
       UPDATE cg.quotation_versions SET state=CASE op WHEN 'accept' THEN 'accepted' WHEN 'decline' THEN 'declined'
         ELSE 'revision_requested' END,accepted_at=CASE WHEN op='accept' THEN clock_timestamp() END,revision=revision+1
         WHERE id=q.id RETURNING * INTO q;
     END IF;
     phase:=q.state; rev:=q.revision;
   END IF;
 END IF;
 receipt:=jsonb_build_object('id',current_id,'state',phase,'revision',rev,'request_id',event_id);
 INSERT INTO cg.audit_events(actor_id,request_id,action,aggregate_type,aggregate_id,before_state,after_state,reason)
 VALUES(uid,event_id,op,kind,current_id::text,previous,phase,body->>'reason');
 INSERT INTO cg.outbox(event_key,kind,payload,aggregate_key,aggregate_version,destination)
 VALUES(event_id::text,kind||'.'||op,receipt,current_id::text,rev,'notifications');
 UPDATE cg.idempotency_keys SET result_id=current_id,response_snapshot=receipt
 WHERE actor_id=uid AND operation=op AND request_key=token::text;
 RETURN receipt;
END $$;
REVOKE ALL ON FUNCTION cg.workflow(text,uuid,uuid,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION cg.workflow(text,uuid,uuid,jsonb) TO cg_runtime;
CREATE FUNCTION cg.trip_milestones(target uuid) RETURNS TABLE(kind text, occurred_at timestamptz)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,cg,pg_temp AS $$
 SELECT ev.kind,ev.occurred_at FROM cg.trip_events ev
 JOIN cg.assignments a ON a.id=ev.assignment_id JOIN cg.trips t ON t.id=a.trip_id
 JOIN cg.bookings b ON b.id=t.booking_id WHERE t.id=target AND
 (cg.has_role('owner') OR (cg.has_role('customer') AND b.customer_id=cg.actor())
 OR cg.assigned_work(b.enquiry_id) OR cg.assigned_trip(t.id))
 ORDER BY ev.occurred_at,ev.id LIMIT 100
$$;
REVOKE ALL ON FUNCTION cg.trip_milestones(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION cg.trip_milestones(uuid) TO cg_runtime;
COMMIT;
