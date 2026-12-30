BEGIN;
CREATE FUNCTION cg.record_trip_milestone(target uuid, operation text, token uuid, body jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,cg,pg_temp AS $$
DECLARE
 driver uuid := cg.actor();
 booking cg.bookings%ROWTYPE;
 trip cg.trips%ROWTYPE;
 assignment cg.assignments%ROWTYPE;
 previous_key cg.idempotency_keys%ROWTYPE;
 captured_at timestamptz := (body->>'occurred_at')::timestamptz;
 event_key_value uuid := (body->>'event_key')::uuid;
 evidence uuid := (body->>'evidence_id')::uuid;
 expected_trip text;
 expected_booking text;
 new_trip text;
 new_booking text;
 command_name text := 'trip.' || operation;
 request_id_value uuid := gen_random_uuid();
 fingerprint text := encode(sha256(convert_to(jsonb_build_array(target,body)::text,'UTF8')),'hex');
 receipt jsonb;
 details jsonb;
BEGIN
 IF NOT cg.has_role('driver') OR token IS NULL THEN RAISE insufficient_privilege; END IF;
 PERFORM 1 FROM cg.sessions WHERE id::text=current_setting('cg.session_id') AND user_id=driver
   AND revoked_at IS NULL AND expires_at>clock_timestamp() FOR SHARE;
 IF NOT FOUND THEN RAISE insufficient_privilege; END IF;
 -- Use the same lock order as dispatch. Recheck assignment even on a replay.
 SELECT * INTO booking FROM cg.bookings
 WHERE id=(SELECT booking_id FROM cg.trips WHERE id=target) FOR UPDATE;
 IF NOT FOUND THEN RAISE NO_DATA_FOUND; END IF;
 SELECT * INTO STRICT trip FROM cg.trips WHERE id=target FOR UPDATE;
 SELECT a.* INTO assignment FROM cg.assignments a JOIN cg.drivers d ON d.user_id=a.driver_id
 WHERE a.id=(body->>'assignment_id')::uuid AND a.trip_id=target AND a.driver_id=driver
 AND a.revoked_at IS NULL AND d.active FOR SHARE OF a,d;
 IF NOT FOUND THEN RAISE NO_DATA_FOUND; END IF;

 CASE operation
 WHEN 'pickup' THEN
   expected_trip:='assigned'; expected_booking:='assigned'; new_trip:='picked_up';
   details:=jsonb_build_object('checklist',body->'checklist');
 WHEN 'start' THEN
   expected_trip:='picked_up'; expected_booking:='assigned'; new_trip:='in_transit'; new_booking:='in_transit';
   details:='{}';
 WHEN 'deliver' THEN
   expected_trip:='in_transit'; expected_booking:='in_transit'; new_trip:='delivered'; new_booking:='delivered';
   details:=jsonb_build_object('recipient',body->'recipient','exceptions',body->'exceptions');
 ELSE RAISE SQLSTATE 'CG422';
 END CASE;

 INSERT INTO cg.idempotency_keys(actor_id,operation,request_key,request_digest,expires_at)
 VALUES(driver,command_name,token::text,fingerprint,now()+interval '7 days') ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN
   SELECT * INTO STRICT previous_key FROM cg.idempotency_keys
   WHERE actor_id=driver AND idempotency_keys.operation=command_name AND request_key=token::text;
   IF previous_key.request_digest<>fingerprint OR previous_key.expires_at<=clock_timestamp()
   THEN RAISE SQLSTATE 'CG409'; END IF;
   RETURN previous_key.response_snapshot;
 END IF;
 IF trip.state<>expected_trip OR booking.state<>expected_booking
    OR trip.revision IS DISTINCT FROM (body->>'expected_revision')::bigint
 THEN RAISE SQLSTATE 'CG409'; END IF;
 IF captured_at IS NULL OR captured_at<lower(assignment.slot) OR captured_at>clock_timestamp()+interval '2 minutes'
    OR EXISTS(SELECT FROM cg.trip_events WHERE assignment_id=assignment.id AND occurred_at>captured_at)
    OR event_key_value IS NULL
 THEN RAISE SQLSTATE 'CG422'; END IF;

 IF operation='pickup' THEN
   IF jsonb_typeof(details->'checklist') IS DISTINCT FROM 'array'
     OR jsonb_array_length(details->'checklist') NOT BETWEEN 1 AND 100
     OR EXISTS(SELECT FROM jsonb_array_elements(details->'checklist') AS item
         WHERE jsonb_typeof(item)<>'string' OR length(trim(item#>>'{}')) NOT BETWEEN 1 AND 512)
   THEN RAISE SQLSTATE 'CG422'; END IF;
   PERFORM 1 FROM cg.media_versions m JOIN cg.media_assets a ON a.id=m.asset_id
   WHERE m.id=evidence AND m.scan_state='clean' AND a.purpose='proof' AND a.uploader_id=driver
   FOR SHARE OF m,a;
   IF NOT FOUND THEN RAISE SQLSTATE 'CG422'; END IF;
 ELSE
   IF evidence IS NOT NULL THEN RAISE SQLSTATE 'CG422'; END IF;
   IF operation='deliver' AND
      (jsonb_typeof(details->'recipient') IS DISTINCT FROM 'string'
       OR length(trim(details->>'recipient')) NOT BETWEEN 1 AND 512
       OR jsonb_typeof(details->'exceptions') IS DISTINCT FROM 'array'
       OR jsonb_array_length(details->'exceptions')>100
       OR EXISTS(SELECT FROM jsonb_array_elements(details->'exceptions') AS item
           WHERE jsonb_typeof(item)<>'string' OR length(trim(item#>>'{}')) NOT BETWEEN 1 AND 512))
   THEN RAISE SQLSTATE 'CG422'; END IF;
 END IF;

 INSERT INTO cg.trip_events(assignment_id,driver_id,event_key,kind,occurred_at,details,evidence_id)
 VALUES(assignment.id,driver,event_key_value::text,new_trip,captured_at,details,evidence);
 UPDATE cg.trips SET state=new_trip,revision=revision+1 WHERE id=trip.id RETURNING * INTO trip;
 IF new_booking IS NOT NULL THEN
   UPDATE cg.bookings SET state=new_booking,revision=revision+1 WHERE id=booking.id;
   INSERT INTO cg.audit_events(actor_id,request_id,action,aggregate_type,aggregate_id,before_state,after_state)
   VALUES(driver,request_id_value,operation,'booking',booking.id::text,expected_booking,new_booking);
 END IF;
 INSERT INTO cg.audit_events(actor_id,request_id,action,aggregate_type,aggregate_id,before_state,after_state)
 VALUES(driver,request_id_value,operation,'trip',trip.id::text,expected_trip,new_trip);
 receipt:=jsonb_build_object('id',trip.id,'state',trip.state,'revision',trip.revision,'request_id',request_id_value);
 INSERT INTO cg.outbox(event_key,kind,payload,aggregate_key,aggregate_version,destination)
 VALUES(request_id_value::text,command_name,receipt,trip.id::text,trip.revision,'notifications');
 UPDATE cg.idempotency_keys SET result_id=trip.id,response_snapshot=receipt
 WHERE actor_id=driver AND idempotency_keys.operation=command_name AND request_key=token::text;
 RETURN receipt;
END $$;
REVOKE ALL ON FUNCTION cg.record_trip_milestone(uuid,text,uuid,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION cg.record_trip_milestone(uuid,text,uuid,jsonb) TO cg_runtime;
COMMIT;
