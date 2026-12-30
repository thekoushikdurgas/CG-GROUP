BEGIN;
CREATE FUNCTION cg.assign_booking(target uuid, token uuid, body jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,cg,pg_temp AS $$
DECLARE
 actor_id_value uuid := cg.actor();
 reservation tstzrange;
 booking cg.bookings%ROWTYPE;
 trip cg.trips%ROWTYPE;
 enquiry cg.enquiries%ROWTYPE;
 vehicle cg.vehicles%ROWTYPE;
 driver uuid := (body->>'driver_id')::uuid;
 start_at timestamptz := (body->>'start_at')::timestamptz;
 end_at timestamptz := (body->>'end_at')::timestamptz;
 existing cg.idempotency_keys%ROWTYPE;
 fingerprint text := jsonb_build_array(target,body)::text;
 request_id_value uuid := gen_random_uuid();
 receipt jsonb;
 assignment_id_value uuid;
 driver_name uuid;
BEGIN
 IF NOT cg.has_role('owner') OR token IS NULL THEN RAISE insufficient_privilege; END IF;
 SELECT * INTO STRICT booking FROM cg.bookings WHERE id=target FOR UPDATE;
 INSERT INTO cg.idempotency_keys(actor_id,operation,request_key,request_digest,expires_at)
 VALUES(actor_id_value,'assign',token::text,fingerprint,now()+interval '7 days')
 ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN
   SELECT * INTO STRICT existing FROM cg.idempotency_keys
   WHERE actor_id=actor_id_value AND operation='assign' AND request_key=token::text;
   IF existing.request_digest<>fingerprint OR existing.expires_at<=clock_timestamp()
   THEN RAISE SQLSTATE 'CG409'; END IF;
   RETURN existing.response_snapshot;
 END IF;
 IF booking.state<>'confirmed' OR booking.cancellation_requested_at IS NOT NULL
    OR booking.revision IS DISTINCT FROM (body->>'expected_revision')::bigint
 THEN RAISE SQLSTATE 'CG409'; END IF;
 SELECT * INTO STRICT trip FROM cg.trips WHERE booking_id=target AND state='planned' FOR UPDATE;
 SELECT * INTO STRICT enquiry FROM cg.enquiries WHERE id=booking.enquiry_id;
 IF start_at IS NULL OR end_at IS NULL OR start_at>=end_at OR start_at<=clock_timestamp()
    OR start_at>enquiry.pickup_at OR end_at<enquiry.delivery_at
 THEN RAISE SQLSTATE 'CG422'; END IF;
 reservation:=tstzrange(start_at,end_at,'[)');
 SELECT * INTO vehicle FROM cg.vehicles WHERE id=(body->>'vehicle_id')::uuid FOR UPDATE;
 IF NOT FOUND OR NOT vehicle.active OR NOT vehicle.own_fleet
    OR vehicle.category_id IS DISTINCT FROM enquiry.category_id
    OR NOT EXISTS(SELECT FROM cg.cargo_items WHERE enquiry_id=enquiry.id)
    OR (SELECT sum(weight_g) FROM cg.cargo_items WHERE enquiry_id=enquiry.id)>vehicle.capacity_kg::bigint*1000
    OR EXISTS(SELECT FROM cg.maintenance_records WHERE vehicle_id=vehicle.id AND service_window && reservation)
    OR NOT EXISTS(SELECT FROM cg.vehicle_documents WHERE vehicle_id=vehicle.id)
    OR EXISTS(SELECT FROM cg.vehicle_documents doc JOIN cg.media_versions m ON m.id=doc.media_version_id
        WHERE doc.vehicle_id=vehicle.id AND (m.scan_state<>'clean' OR doc.expires_on IS NULL
           OR doc.expires_on<(end_at AT TIME ZONE 'Asia/Kolkata')::date))
 THEN RAISE SQLSTATE 'CG422'; END IF;
 SELECT d.user_id INTO driver_name FROM cg.drivers d JOIN cg.users u ON u.id=d.user_id
 JOIN cg.user_roles r ON r.user_id=d.user_id AND r.role_code='driver'
 WHERE d.user_id=driver AND d.active AND u.active AND r.active
   AND d.valid_until>=(end_at AT TIME ZONE 'Asia/Kolkata')::date FOR UPDATE OF d,u,r;
 IF driver_name IS NULL THEN RAISE SQLSTATE 'CG422'; END IF;
 INSERT INTO cg.assignments(trip_id,driver_id,vehicle_id,slot)
 VALUES(trip.id,driver,vehicle.id,reservation) RETURNING id INTO assignment_id_value;
 UPDATE cg.trips SET state='assigned',revision=revision+1 WHERE id=trip.id;
 UPDATE cg.bookings SET state='assigned',revision=revision+1 WHERE id=booking.id
 RETURNING * INTO booking;
 receipt:=jsonb_build_object('id',assignment_id_value,'state','assigned','revision',booking.revision,'request_id',request_id_value);
 INSERT INTO cg.audit_events(actor_id,request_id,action,aggregate_type,aggregate_id,before_state,after_state)
 VALUES(actor_id_value,request_id_value,'assign','booking',booking.id::text,'confirmed','assigned');
 INSERT INTO cg.outbox(event_key,kind,payload,aggregate_key,aggregate_version,destination)
 VALUES(request_id_value::text,'booking.assign',receipt,booking.id::text,booking.revision,'notifications');
 UPDATE cg.idempotency_keys SET result_id=assignment_id_value,response_snapshot=receipt
 WHERE actor_id=actor_id_value AND operation='assign' AND request_key=token::text;
 RETURN receipt;
END $$;
REVOKE ALL ON FUNCTION cg.assign_booking(uuid,uuid,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION cg.assign_booking(uuid,uuid,jsonb) TO cg_runtime;
COMMIT;
