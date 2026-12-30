-- PostgreSQL 16+. Apply in a dedicated database as a trusted migration owner.
BEGIN;
CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;
CREATE ROLE cg_runtime NOLOGIN NOSUPERUSER NOBYPASSRLS NOINHERIT;
CREATE SCHEMA cg;
REVOKE ALL ON SCHEMA cg FROM PUBLIC;
SET LOCAL search_path = cg, pg_catalog, public;

CREATE TABLE persona_types (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), label text NOT NULL UNIQUE
);
CREATE TABLE roles (
 code text PRIMARY KEY CHECK (code IN ('owner','staff','customer','driver'))
);
CREATE TABLE permissions (code text PRIMARY KEY CHECK (code <> ''));
CREATE TABLE role_permissions (
 role_code text REFERENCES roles, permission_code text REFERENCES permissions,
 PRIMARY KEY (role_code, permission_code)
);
CREATE TABLE users (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subject text NOT NULL UNIQUE,
 persona_id uuid REFERENCES persona_types, active boolean NOT NULL DEFAULT false
);
CREATE TABLE user_roles (
 user_id uuid REFERENCES users, role_code text REFERENCES roles,
 active boolean NOT NULL DEFAULT true, PRIMARY KEY (user_id,role_code)
);
CREATE TABLE sessions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL REFERENCES users,
 issued_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL,
 mfa_at timestamptz, revoked_at timestamptz, CHECK (expires_at > issued_at)
);
CREATE TABLE profiles (
 user_id uuid PRIMARY KEY REFERENCES users, display_name text NOT NULL,
 phone text, email text, business_name text, locale text NOT NULL
);
CREATE TABLE addresses (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), customer_id uuid NOT NULL REFERENCES users,
 address_line text NOT NULL, contact_name text NOT NULL, phone text NOT NULL,
 UNIQUE(id,customer_id)
);
CREATE TABLE media_assets (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), uploader_id uuid NOT NULL REFERENCES users,
 purpose text NOT NULL CHECK (purpose IN ('branding','proof','document','attachment','receipt'))
);
CREATE TABLE media_versions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), asset_id uuid NOT NULL REFERENCES media_assets,
 version integer NOT NULL CHECK(version > 0), object_key text NOT NULL UNIQUE,
 mime text NOT NULL, bytes bigint NOT NULL CHECK(bytes > 0), alt_text text,
 scan_state text NOT NULL CHECK(scan_state IN ('pending','clean','blocked')),
 UNIQUE(asset_id,version)
);
CREATE TABLE vehicle_categories (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), name text NOT NULL UNIQUE, body_type text NOT NULL
);
CREATE TABLE vehicles (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), registration text NOT NULL UNIQUE,
 category_id uuid NOT NULL REFERENCES vehicle_categories,
 capacity_kg integer NOT NULL CHECK(capacity_kg > 0), active boolean NOT NULL DEFAULT false,
 own_fleet boolean NOT NULL CHECK(own_fleet)
);
CREATE TABLE vehicle_documents (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), vehicle_id uuid NOT NULL REFERENCES vehicles,
 kind text NOT NULL, media_version_id uuid NOT NULL REFERENCES media_versions, expires_on date
);
CREATE TABLE maintenance_records (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), vehicle_id uuid NOT NULL REFERENCES vehicles,
 service_window tstzrange NOT NULL CHECK(NOT isempty(service_window)), description text NOT NULL
);
CREATE TABLE drivers (
 user_id uuid PRIMARY KEY REFERENCES users, license_ref text NOT NULL UNIQUE,
 valid_until date NOT NULL, active boolean NOT NULL DEFAULT false,
 role_code text GENERATED ALWAYS AS ('driver'::text) STORED,
 FOREIGN KEY(user_id,role_code) REFERENCES user_roles
);
CREATE TABLE pricing_rules (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), category_id uuid NOT NULL REFERENCES vehicle_categories,
 kind text NOT NULL CHECK(kind IN ('fixed','per_km','manual','extra')),
 route_key text, rate_paise bigint CHECK(rate_paise >= 0), valid_during tstzrange NOT NULL,
 CHECK(kind = 'manual' OR rate_paise IS NOT NULL), CHECK(NOT isempty(valid_during))
);
CREATE TABLE enquiries (
 revision bigint NOT NULL DEFAULT 1 CHECK(revision>0),
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), customer_id uuid NOT NULL REFERENCES users,
 customer_role text GENERATED ALWAYS AS ('customer'::text) STORED,
 FOREIGN KEY(customer_id, customer_role) REFERENCES user_roles,
 reference text NOT NULL UNIQUE, request_key text NOT NULL,
 state text NOT NULL CHECK(state IN ('draft','submitted','quoted','booked','cancelled','rejected')),
 pickup jsonb, delivery jsonb, pickup_at timestamptz, delivery_at timestamptz,
 category_id uuid REFERENCES vehicle_categories, requirements text, consent_at timestamptz,
 CHECK(state IN ('draft','cancelled') OR (pickup IS NOT NULL AND delivery IS NOT NULL
   AND pickup_at IS NOT NULL AND delivery_at IS NOT NULL AND category_id IS NOT NULL AND consent_at IS NOT NULL)),
 CHECK(delivery_at > pickup_at), UNIQUE(customer_id,request_key), UNIQUE(id,customer_id)
);
CREATE TABLE cargo_items (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), enquiry_id uuid NOT NULL REFERENCES enquiries,
 goods text NOT NULL, packages integer NOT NULL CHECK(packages > 0),
 weight_g bigint NOT NULL CHECK(weight_g > 0), dimensions_mm jsonb NOT NULL, handling text
);
CREATE TABLE staff_assignments (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), enquiry_id uuid NOT NULL REFERENCES enquiries,
 staff_id uuid NOT NULL REFERENCES users, revoked_at timestamptz,
 staff_role text GENERATED ALWAYS AS ('staff'::text) STORED,
 FOREIGN KEY(staff_id,staff_role) REFERENCES user_roles
);
CREATE UNIQUE INDEX staff_active ON staff_assignments(staff_id,enquiry_id) WHERE revoked_at IS NULL;
CREATE TABLE quotation_versions (
 revision bigint NOT NULL DEFAULT 1 CHECK(revision>0),
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), enquiry_id uuid NOT NULL REFERENCES enquiries,
 version integer NOT NULL CHECK(version > 0), total_paise bigint NOT NULL CHECK(total_paise > 0),
 expires_at timestamptz NOT NULL, approved_by uuid REFERENCES users, approved_at timestamptz,
 owner_role text GENERATED ALWAYS AS ('owner'::text) STORED,
 FOREIGN KEY(approved_by,owner_role) REFERENCES user_roles,
 state text NOT NULL CHECK(state IN ('draft','sent','accepted','declined','revision_requested','superseded','expired')),
 accepted_at timestamptz, CHECK((state = 'accepted') = (accepted_at IS NOT NULL)),
 CHECK(accepted_at >= approved_at AND accepted_at < expires_at),
 CHECK(state = 'draft' OR (approved_by IS NOT NULL AND approved_at IS NOT NULL AND approved_at < expires_at)),
 UNIQUE(enquiry_id,version), UNIQUE(id,enquiry_id,state)
);
CREATE UNIQUE INDEX one_open_quote ON quotation_versions(enquiry_id) WHERE state IN ('sent','accepted');
CREATE TABLE quotation_items (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), quotation_id uuid NOT NULL REFERENCES quotation_versions,
 pricing_rule_id uuid REFERENCES pricing_rules, description text NOT NULL,
 distance_m integer CHECK(distance_m >= 0), distance_source text,
 amount_paise bigint NOT NULL CHECK(amount_paise >= 0), CHECK(distance_m IS NULL OR distance_source IS NOT NULL)
);
CREATE TABLE bookings (
 revision bigint NOT NULL DEFAULT 1 CHECK(revision>0),
 terms_snapshot jsonb NOT NULL CHECK(jsonb_typeof(terms_snapshot)='object'),
 cancellation_requested_at timestamptz, cancellation_request_reason text,
 CHECK((cancellation_requested_at IS NULL)=(cancellation_request_reason IS NULL)),
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), enquiry_id uuid NOT NULL UNIQUE REFERENCES enquiries,
 quotation_id uuid NOT NULL UNIQUE, accepted_state text GENERATED ALWAYS AS ('accepted'::text) STORED,
 FOREIGN KEY(quotation_id,enquiry_id,accepted_state) REFERENCES quotation_versions(id,enquiry_id,state),
 customer_id uuid NOT NULL REFERENCES users, FOREIGN KEY(enquiry_id,customer_id) REFERENCES enquiries(id,customer_id),
 confirmed_by uuid NOT NULL REFERENCES users, owner_role text GENERATED ALWAYS AS ('owner'::text) STORED,
 FOREIGN KEY(confirmed_by,owner_role) REFERENCES user_roles,
 confirmed_at timestamptz NOT NULL DEFAULT now(), cancellation_reason text,
 state text NOT NULL CHECK(state IN ('confirmed','assigned','in_transit','delivered','completed','cancelled')),
 CHECK(state <> 'cancelled' OR nullif(trim(cancellation_reason),'') IS NOT NULL), UNIQUE(id,customer_id)
);
CREATE TABLE trips (
 revision bigint NOT NULL DEFAULT 1 CHECK(revision>0),
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), booking_id uuid NOT NULL REFERENCES bookings,
 state text NOT NULL CHECK(state IN ('planned','assigned','picked_up','in_transit','delivered','completed','cancelled'))
);
CREATE TABLE assignments (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), trip_id uuid NOT NULL REFERENCES trips,
 driver_id uuid NOT NULL REFERENCES drivers, vehicle_id uuid NOT NULL REFERENCES vehicles,
 slot tstzrange NOT NULL CHECK(NOT isempty(slot) AND lower_inc(slot) AND NOT upper_inc(slot)
   AND NOT upper_inf(slot)), revoked_at timestamptz,
 EXCLUDE USING gist (driver_id WITH =, slot WITH &&) WHERE (revoked_at IS NULL),
 EXCLUDE USING gist (vehicle_id WITH =, slot WITH &&) WHERE (revoked_at IS NULL),
 UNIQUE(id,vehicle_id), UNIQUE(id,driver_id)
);
CREATE UNIQUE INDEX one_trip_assignment ON assignments(trip_id) WHERE revoked_at IS NULL;
CREATE TABLE trip_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), assignment_id uuid NOT NULL REFERENCES assignments,
 driver_id uuid NOT NULL, FOREIGN KEY(assignment_id,driver_id) REFERENCES assignments(id,driver_id),
 event_key text NOT NULL, kind text NOT NULL, occurred_at timestamptz NOT NULL,
 details jsonb NOT NULL, evidence_id uuid REFERENCES media_versions, UNIQUE(assignment_id,event_key)
);
CREATE TABLE delivery_proofs (
 revision bigint NOT NULL DEFAULT 1 CHECK(revision>0),
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), assignment_id uuid NOT NULL REFERENCES assignments,
 media_version_id uuid NOT NULL UNIQUE REFERENCES media_versions,
 state text NOT NULL CHECK(state IN ('pending','verified','rejected')),
 reviewed_by uuid REFERENCES users, reviewed_at timestamptz, rejection_reason text,
 owner_role text GENERATED ALWAYS AS ('owner'::text) STORED,
 FOREIGN KEY(reviewed_by,owner_role) REFERENCES user_roles,
 CHECK(state <> 'rejected' OR nullif(trim(rejection_reason),'') IS NOT NULL),
 CHECK(state = 'pending' OR (reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL))
);
CREATE TABLE gps_devices (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), vehicle_id uuid NOT NULL REFERENCES vehicles,
 credential_ref text NOT NULL UNIQUE, active boolean NOT NULL DEFAULT false, UNIQUE(id,vehicle_id)
);
CREATE TABLE tracking_points (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), device_id uuid NOT NULL, vehicle_id uuid NOT NULL,
 assignment_id uuid NOT NULL REFERENCES assignments,
 FOREIGN KEY(device_id,vehicle_id) REFERENCES gps_devices(id,vehicle_id),
 FOREIGN KEY(assignment_id,vehicle_id) REFERENCES assignments(id,vehicle_id),
 sequence_no bigint NOT NULL CHECK(sequence_no >= 0), captured_at timestamptz NOT NULL,
 received_at timestamptz NOT NULL DEFAULT now(), accuracy_m integer NOT NULL CHECK(accuracy_m >= 0),
 latitude_e7 integer NOT NULL CHECK(latitude_e7 BETWEEN -900000000 AND 900000000),
 longitude_e7 integer NOT NULL CHECK(longitude_e7 BETWEEN -1800000000 AND 1800000000),
 UNIQUE(device_id,sequence_no)
);
CREATE INDEX latest_point ON tracking_points(assignment_id,captured_at DESC);

CREATE TABLE invoices (
 billing_snapshot jsonb NOT NULL CHECK(jsonb_typeof(billing_snapshot)='object'),
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), booking_id uuid NOT NULL REFERENCES bookings,
 customer_id uuid NOT NULL REFERENCES users,
 FOREIGN KEY(booking_id,customer_id) REFERENCES bookings(id,customer_id),
 number text NOT NULL UNIQUE, issued_at timestamptz NOT NULL,
 total_paise bigint NOT NULL CHECK(total_paise > 0), pdf_id uuid REFERENCES media_versions, UNIQUE(id,customer_id)
);
CREATE TABLE invoice_items (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), invoice_id uuid NOT NULL REFERENCES invoices,
 description text NOT NULL, amount_paise bigint NOT NULL CHECK(amount_paise >= 0)
);
CREATE TABLE payments (
 revision bigint NOT NULL DEFAULT 1 CHECK(revision>0),
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), customer_id uuid NOT NULL REFERENCES users,
 method text NOT NULL CHECK(method IN ('online','offline')), provider text NOT NULL, reference text NOT NULL,
 amount_paise bigint NOT NULL CHECK(amount_paise > 0), state text NOT NULL CHECK(state IN ('pending','failed','verified')),
 intended_invoice_id uuid NOT NULL, paid_at timestamptz,
 FOREIGN KEY(intended_invoice_id,customer_id) REFERENCES invoices(id,customer_id),
 verified_at timestamptz, verified_by uuid REFERENCES users, evidence_id uuid REFERENCES media_versions,
 owner_role text GENERATED ALWAYS AS ('owner'::text) STORED,
 FOREIGN KEY(verified_by,owner_role) REFERENCES user_roles, verification_event_id uuid,
 CHECK((state='verified')=(verified_at IS NOT NULL)),
 CHECK(state <> 'verified' OR (paid_at IS NOT NULL AND paid_at <= verified_at)),
 CHECK(state <> 'verified' OR CASE WHEN method='offline' THEN verified_by IS NOT NULL AND evidence_id IS NOT NULL
                                  ELSE verification_event_id IS NOT NULL END),
 UNIQUE(provider,reference), UNIQUE(id,customer_id,state), UNIQUE(id,provider)
);
CREATE UNIQUE INDEX one_offline_evidence ON payments(evidence_id) WHERE method='offline';
CREATE TABLE payment_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), payment_id uuid NOT NULL REFERENCES payments,
 provider text NOT NULL, external_id text NOT NULL, received_at timestamptz NOT NULL DEFAULT now(),
 capture_ref text, currency text NOT NULL CHECK(currency='INR'),
 validated boolean NOT NULL, CHECK(NOT validated OR nullif(trim(capture_ref),'') IS NOT NULL), amount_paise bigint NOT NULL CHECK(amount_paise > 0),
 FOREIGN KEY(payment_id,provider) REFERENCES payments(id,provider),
 UNIQUE(provider,external_id), UNIQUE(id,payment_id,amount_paise,validated)
);
CREATE UNIQUE INDEX validated_capture ON payment_events(provider,capture_ref) WHERE validated;
ALTER TABLE payments ADD COLUMN valid_event boolean GENERATED ALWAYS AS (true) STORED;
ALTER TABLE payments ADD FOREIGN KEY(verification_event_id,id,amount_paise,valid_event)
 REFERENCES payment_events(id,payment_id,amount_paise,validated);
CREATE TABLE allocations (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), customer_id uuid NOT NULL REFERENCES users,
 invoice_id uuid NOT NULL REFERENCES invoices, payment_id uuid NOT NULL REFERENCES payments,
 verified text GENERATED ALWAYS AS ('verified'::text) STORED,
 FOREIGN KEY(payment_id,customer_id,verified) REFERENCES payments(id,customer_id,state),
 FOREIGN KEY(invoice_id,customer_id) REFERENCES invoices(id,customer_id),
 amount_paise bigint NOT NULL CHECK(amount_paise > 0), UNIQUE(invoice_id,payment_id),
 UNIQUE(id,invoice_id)
);
CREATE TABLE adjustments (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), invoice_id uuid NOT NULL REFERENCES invoices,
 delta_paise bigint NOT NULL CHECK(delta_paise <> 0), reason text NOT NULL CHECK(trim(reason)<>''),
 approved_by uuid NOT NULL REFERENCES users, owner_role text GENERATED ALWAYS AS ('owner'::text) STORED,
 FOREIGN KEY(approved_by,owner_role) REFERENCES user_roles, UNIQUE(id,invoice_id)
);
-- Each invoice gets exactly one initial debit at posting. Subsequent rows reference immutable sources.
CREATE TABLE ledger_entries (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), invoice_id uuid NOT NULL REFERENCES invoices,
 allocation_id uuid UNIQUE, adjustment_id uuid UNIQUE, CHECK(num_nonnulls(allocation_id,adjustment_id)<=1),
 FOREIGN KEY(allocation_id,invoice_id) REFERENCES allocations(id,invoice_id),
 FOREIGN KEY(adjustment_id,invoice_id) REFERENCES adjustments(id,invoice_id),
 posted_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX invoice_debit ON ledger_entries(invoice_id) WHERE allocation_id IS NULL AND adjustment_id IS NULL;

CREATE TABLE threads (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), enquiry_id uuid NOT NULL REFERENCES enquiries,
 booking_id uuid REFERENCES bookings
);
ALTER TABLE bookings ADD UNIQUE(id,enquiry_id);
ALTER TABLE threads ADD FOREIGN KEY(booking_id,enquiry_id) REFERENCES bookings(id,enquiry_id);
CREATE TABLE messages (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), thread_id uuid NOT NULL REFERENCES threads,
 sender_id uuid NOT NULL REFERENCES users, body text NOT NULL, attachment_id uuid REFERENCES media_versions,
 sent_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE notifications (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), recipient_id uuid NOT NULL REFERENCES users,
 kind text NOT NULL, body text NOT NULL, read_at timestamptz
);
CREATE TABLE cms_pages (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), slug text NOT NULL UNIQUE
);
CREATE TABLE cms_versions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), page_id uuid NOT NULL REFERENCES cms_pages,
 version integer NOT NULL CHECK(version>0), body jsonb NOT NULL, media_version_id uuid REFERENCES media_versions,
 author_id uuid NOT NULL REFERENCES users, published_at timestamptz, withdrawn_at timestamptz,
 UNIQUE(page_id,version)
);
CREATE UNIQUE INDEX current_publication ON cms_versions(page_id) WHERE published_at IS NOT NULL AND withdrawn_at IS NULL;
CREATE TABLE translations (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), cms_version_id uuid NOT NULL REFERENCES cms_versions,
 locale text NOT NULL, content jsonb NOT NULL, UNIQUE(cms_version_id,locale)
);
CREATE TABLE ai_knowledge (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), cms_version_id uuid NOT NULL REFERENCES cms_versions,
 approved_by uuid NOT NULL REFERENCES users, owner_role text GENERATED ALWAYS AS ('owner'::text) STORED,
 FOREIGN KEY(approved_by,owner_role) REFERENCES user_roles, revoked_at timestamptz
);
CREATE TABLE ai_conversations (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL REFERENCES users,
 started_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE ai_messages (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), conversation_id uuid NOT NULL REFERENCES ai_conversations,
 role text NOT NULL CHECK(role IN ('user','assistant')), body text NOT NULL,
 knowledge_id uuid REFERENCES ai_knowledge, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE settings (
 key text PRIMARY KEY, value jsonb NOT NULL, updated_by uuid NOT NULL REFERENCES users
);
CREATE TABLE audit_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), actor_id uuid REFERENCES users, action text NOT NULL,
 request_id uuid NOT NULL, aggregate_type text NOT NULL, aggregate_id text NOT NULL, before_state text, after_state text, reason text,
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE outbox (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), event_key text NOT NULL UNIQUE, kind text NOT NULL,
 payload jsonb NOT NULL, attempts integer NOT NULL DEFAULT 0 CHECK(attempts >= 0),
 available_at timestamptz NOT NULL DEFAULT now(), leased_until timestamptz, lease_token uuid, delivered_at timestamptz,
 aggregate_key text NOT NULL, aggregate_version bigint NOT NULL CHECK(aggregate_version>0),
 destination text NOT NULL, quarantined_at timestamptz,
 UNIQUE(aggregate_key,aggregate_version,destination,kind),
 CHECK((leased_until IS NULL)=(lease_token IS NULL)),
 CHECK(num_nonnulls(leased_until,delivered_at,quarantined_at)<=1)
);
CREATE INDEX outbox_pending ON outbox(available_at) WHERE delivered_at IS NULL AND quarantined_at IS NULL;
CREATE TABLE idempotency_keys (
 actor_id uuid REFERENCES users, operation text, request_key text, request_digest text NOT NULL,
 result_id uuid, response_snapshot jsonb, expires_at timestamptz NOT NULL, PRIMARY KEY(actor_id,operation,request_key)
);

-- Session IDs are private server capabilities. Never expose them in a result or log.
-- Missing, malformed, inactive, expired and revoked contexts resolve to NULL.
CREATE FUNCTION cg.actor() RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path = pg_catalog,cg,pg_temp AS $$
  SELECT s.user_id FROM sessions s JOIN users u ON u.id=s.user_id
  WHERE s.id::text = current_setting('cg.session_id',true)
    AND s.user_id::text = current_setting('cg.user_id',true)
    AND EXISTS (SELECT FROM user_roles r WHERE r.user_id=u.id AND r.active) AND u.active AND s.revoked_at IS NULL AND s.issued_at <= statement_timestamp()
    AND s.expires_at > statement_timestamp()
    AND (NOT EXISTS (SELECT FROM user_roles r WHERE r.user_id=u.id AND r.active AND r.role_code='owner')
         OR s.mfa_at BETWEEN s.issued_at AND statement_timestamp())
$$;
CREATE FUNCTION cg.has_role(wanted text) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path = pg_catalog,cg,pg_temp AS $$
  SELECT EXISTS(SELECT FROM user_roles WHERE user_id=cg.actor() AND active AND role_code=wanted)
$$;
CREATE FUNCTION cg.assigned_trip(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path = pg_catalog,cg,pg_temp AS $$
  SELECT cg.has_role('driver') AND EXISTS(
    SELECT FROM assignments a JOIN drivers d ON d.user_id=a.driver_id
    WHERE a.trip_id=target AND a.driver_id=cg.actor() AND d.active AND a.revoked_at IS NULL)
$$;
CREATE FUNCTION cg.assigned_work(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path = pg_catalog,cg,pg_temp AS $$
  SELECT cg.has_role('staff') AND EXISTS(
    SELECT FROM staff_assignments WHERE enquiry_id=target AND staff_id=cg.actor() AND revoked_at IS NULL)
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA cg FROM PUBLIC;
GRANT USAGE ON SCHEMA cg TO cg_runtime;
GRANT EXECUTE ON FUNCTION cg.actor(),cg.has_role(text),cg.assigned_trip(uuid),cg.assigned_work(uuid) TO cg_runtime;

-- FORCE applies even to non-superuser table owners. Only the trusted migrator
-- has a maintenance policy. No application login may inherit that role.
DO $policy$
DECLARE t text;
BEGIN
 FOR t IN SELECT tablename FROM pg_tables WHERE schemaname='cg' LOOP
  EXECUTE format('ALTER TABLE cg.%I ENABLE ROW LEVEL SECURITY',t);
  EXECUTE format('ALTER TABLE cg.%I FORCE ROW LEVEL SECURITY',t);
  EXECUTE format('CREATE POLICY maintenance ON cg.%I TO %I USING(true) WITH CHECK(true)',t,current_user);
  IF t NOT IN ('sessions','outbox','idempotency_keys','gps_devices','payment_events','settings') THEN
   EXECUTE format('GRANT SELECT ON cg.%I TO cg_runtime',t);
   EXECUTE format('CREATE POLICY owner_read ON cg.%I FOR SELECT TO cg_runtime USING ((SELECT cg.has_role(''owner'')))',t);
  END IF;
 END LOOP;
END
$policy$;
CREATE POLICY self_read ON profiles FOR SELECT TO cg_runtime USING(user_id=(SELECT cg.actor()));
CREATE POLICY self_read ON addresses FOR SELECT TO cg_runtime USING(customer_id=(SELECT cg.actor()) AND cg.has_role('customer'));
CREATE POLICY self_read ON notifications FOR SELECT TO cg_runtime USING(recipient_id=(SELECT cg.actor()));
CREATE POLICY self_read ON ai_conversations FOR SELECT TO cg_runtime USING(user_id=(SELECT cg.actor()));
CREATE POLICY self_read ON ai_messages FOR SELECT TO cg_runtime USING(conversation_id IN (SELECT id FROM ai_conversations));
CREATE POLICY scoped_read ON enquiries FOR SELECT TO cg_runtime USING(
 (customer_id=(SELECT cg.actor()) AND cg.has_role('customer')) OR (state<>'draft' AND cg.assigned_work(id)));
CREATE POLICY scoped_read ON cargo_items FOR SELECT TO cg_runtime USING(enquiry_id IN (SELECT id FROM enquiries));
CREATE POLICY scoped_read ON quotation_versions FOR SELECT TO cg_runtime USING(
 enquiry_id IN (SELECT id FROM enquiries WHERE customer_id=cg.actor() AND cg.has_role('customer')) AND state<>'draft'
 OR (state='draft' AND cg.assigned_work(enquiry_id)));
CREATE POLICY scoped_read ON quotation_items FOR SELECT TO cg_runtime USING(quotation_id IN (SELECT id FROM quotation_versions));
CREATE POLICY scoped_read ON bookings FOR SELECT TO cg_runtime USING(
 (customer_id=(SELECT cg.actor()) AND cg.has_role('customer')) OR cg.assigned_work(enquiry_id));
CREATE POLICY scoped_read ON trips FOR SELECT TO cg_runtime USING(
 booking_id IN (SELECT id FROM bookings) OR cg.assigned_trip(id));
CREATE POLICY scoped_read ON assignments FOR SELECT TO cg_runtime USING(
 driver_id=(SELECT cg.actor()) AND revoked_at IS NULL AND cg.assigned_trip(trip_id));
CREATE POLICY scoped_read ON trip_events FOR SELECT TO cg_runtime USING(assignment_id IN (SELECT id FROM assignments));
CREATE POLICY scoped_read ON delivery_proofs FOR SELECT TO cg_runtime USING(assignment_id IN (SELECT id FROM assignments));
-- No raw telemetry for customers or drivers. A scoped projection will supply
-- authorized trip location and timeline without device IDs or private details.
CREATE POLICY self_read ON invoices FOR SELECT TO cg_runtime USING(customer_id=(SELECT cg.actor()) AND cg.has_role('customer'));
CREATE POLICY self_read ON payments FOR SELECT TO cg_runtime USING(customer_id=(SELECT cg.actor()) AND cg.has_role('customer'));
CREATE POLICY self_read ON allocations FOR SELECT TO cg_runtime USING(customer_id=(SELECT cg.actor()) AND cg.has_role('customer'));
CREATE POLICY self_read ON ledger_entries FOR SELECT TO cg_runtime USING(invoice_id IN (SELECT id FROM invoices));
CREATE POLICY self_read ON adjustments FOR SELECT TO cg_runtime USING(invoice_id IN (SELECT id FROM invoices));
CREATE POLICY self_read ON invoice_items FOR SELECT TO cg_runtime USING(invoice_id IN (SELECT id FROM invoices));
CREATE POLICY scoped_read ON threads FOR SELECT TO cg_runtime USING(enquiry_id IN (SELECT id FROM enquiries));
CREATE POLICY scoped_read ON messages FOR SELECT TO cg_runtime USING(thread_id IN (SELECT id FROM threads));
COMMIT;
