-- Equipment-supplier machine system locks.
-- Passwords are stored only as authenticated ciphertext plus an HMAC fingerprint.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.profiles') IS NULL
    OR to_regclass('public.organizations') IS NULL
    OR to_regclass('public.commercial_suppliers') IS NULL
    OR to_regclass('public.commercial_supplier_products') IS NULL
    OR to_regclass('public.commercial_supplier_audit_events') IS NULL
    OR to_regprocedure('public.commercial_supplier_immutable_record()') IS NULL
  THEN
    RAISE EXCEPTION 'COMMERCIAL_MACHINE_LOCK_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

CREATE UNIQUE INDEX IF NOT EXISTS commercial_supplier_products_id_supplier_org_uq
  ON public.commercial_supplier_products(id, supplier_id, org_id);

CREATE TABLE IF NOT EXISTS public.commercial_supplier_machines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_id uuid NOT NULL,
  supplier_product_id uuid,
  machine_no text NOT NULL,
  name text NOT NULL,
  model text NOT NULL DEFAULT '',
  serial_no text NOT NULL DEFAULT '',
  purchase_order_ref text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  lock_enabled boolean NOT NULL DEFAULT false,
  version integer NOT NULL DEFAULT 1 CHECK (version >= 1),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, machine_no),
  UNIQUE (id, org_id, supplier_id),
  FOREIGN KEY (supplier_id, org_id)
    REFERENCES public.commercial_suppliers(id, org_id),
  FOREIGN KEY (supplier_product_id, supplier_id, org_id)
    REFERENCES public.commercial_supplier_products(id, supplier_id, org_id)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_machines_supplier_idx
  ON public.commercial_supplier_machines(
    org_id, supplier_id, updated_at DESC
  );

CREATE TABLE IF NOT EXISTS public.commercial_supplier_machine_locks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_id uuid NOT NULL,
  machine_id uuid NOT NULL,
  lock_sequence smallint NOT NULL CHECK (lock_sequence BETWEEN 1 AND 3),
  locked_at timestamptz NOT NULL,
  note text NOT NULL DEFAULT '',
  status text NOT NULL DEFAULT 'active'
    CHECK (status IN ('active','disabled')),
  active_password_id uuid,
  version integer NOT NULL DEFAULT 1 CHECK (version >= 1),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (machine_id, lock_sequence),
  UNIQUE (id, org_id, machine_id),
  FOREIGN KEY (machine_id, org_id, supplier_id)
    REFERENCES public.commercial_supplier_machines(id, org_id, supplier_id)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_machine_locks_machine_idx
  ON public.commercial_supplier_machine_locks(
    org_id, machine_id, status, lock_sequence
  );

CREATE TABLE IF NOT EXISTS public.commercial_supplier_machine_lock_passwords (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_id uuid NOT NULL,
  machine_id uuid NOT NULL,
  lock_id uuid NOT NULL,
  password_version integer NOT NULL CHECK (password_version >= 1),
  ciphertext text NOT NULL CHECK (
    length(ciphertext) BETWEEN 24 AND 2000
    AND ciphertext ~ '^[A-Za-z0-9_-]+$'
  ),
  iv text NOT NULL CHECK (iv ~ '^[A-Za-z0-9_-]{16}$'),
  gcm_tag text NOT NULL CHECK (gcm_tag ~ '^[A-Za-z0-9_-]{22}$'),
  key_version text NOT NULL CHECK (length(key_version) BETWEEN 1 AND 50),
  fingerprint text NOT NULL CHECK (fingerprint ~ '^[0-9a-f]{64}$'),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (lock_id, password_version),
  UNIQUE (machine_id, fingerprint),
  UNIQUE (id, org_id, machine_id),
  FOREIGN KEY (lock_id, org_id, machine_id)
    REFERENCES public.commercial_supplier_machine_locks(id, org_id, machine_id),
  FOREIGN KEY (machine_id, org_id, supplier_id)
    REFERENCES public.commercial_supplier_machines(id, org_id, supplier_id)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_machine_password_lock_idx
  ON public.commercial_supplier_machine_lock_passwords(
    org_id, machine_id, lock_id, password_version DESC
  );

ALTER TABLE public.commercial_supplier_machine_locks
  ADD CONSTRAINT commercial_supplier_machine_locks_active_password_fk
  FOREIGN KEY (active_password_id, org_id, machine_id)
  REFERENCES public.commercial_supplier_machine_lock_passwords(
    id, org_id, machine_id
  ) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.commercial_supplier_audit_events
  ADD COLUMN IF NOT EXISTS machine_id uuid,
  ADD COLUMN IF NOT EXISTS lock_id uuid;

ALTER TABLE public.commercial_supplier_audit_events
  DROP CONSTRAINT IF EXISTS commercial_supplier_audit_events_action_check;
ALTER TABLE public.commercial_supplier_audit_events
  ADD CONSTRAINT commercial_supplier_audit_events_action_check CHECK (
    action IN (
      'SUPPLIER_CREATED','SUPPLIER_UPDATED','PRODUCT_CREATED',
      'PRODUCT_UPDATED','PRICE_CHANGED','MACHINE_LOCK_CONFIG_SAVED',
      'MACHINE_LOCK_PASSWORD_REVEALED','MACHINE_LOCK_PASSWORD_COPIED'
    )
  );

CREATE INDEX IF NOT EXISTS commercial_supplier_audit_machine_idx
  ON public.commercial_supplier_audit_events(
    org_id, machine_id, created_at DESC
  )
  WHERE machine_id IS NOT NULL;

ALTER TABLE public.commercial_supplier_machines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_machine_locks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_machine_lock_passwords
  ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  public.commercial_supplier_machines,
  public.commercial_supplier_machine_locks,
  public.commercial_supplier_machine_lock_passwords
FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON
  public.commercial_supplier_machines,
  public.commercial_supplier_machine_locks
TO authenticated;

CREATE POLICY commercial_supplier_machines_read
ON public.commercial_supplier_machines FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_machines.org_id
      AND p.role IN ('admin','manager','sales')
  )
);

CREATE POLICY commercial_supplier_machine_locks_read
ON public.commercial_supplier_machine_locks FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.profiles p
    JOIN public.commercial_supplier_machines m
      ON m.id = commercial_supplier_machine_locks.machine_id
      AND m.org_id = commercial_supplier_machine_locks.org_id
      AND m.supplier_id = commercial_supplier_machine_locks.supplier_id
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_machine_locks.org_id
      AND p.role IN ('admin','manager','sales')
  )
);

CREATE OR REPLACE FUNCTION public.commercial_supplier_machine_lock_list(
  p_supplier_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $list$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_supplier public.commercial_suppliers%ROWTYPE;
  v_machines jsonb;
  v_history jsonb := '[]'::jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_supplier_id IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_supplier
  FROM public.commercial_suppliers s
  WHERE s.id = p_supplier_id
    AND s.org_id = v_actor.org_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SUPPLIER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(jsonb_agg(row_value ORDER BY sort_at DESC), '[]'::jsonb)
  INTO v_machines
  FROM (
    SELECT
      m.updated_at AS sort_at,
      jsonb_build_object(
        'id', m.id,
        'supplierId', m.supplier_id,
        'supplierProductId', m.supplier_product_id,
        'machineNo', m.machine_no,
        'name', m.name,
        'model', m.model,
        'serialNo', m.serial_no,
        'purchaseOrderRef', m.purchase_order_ref,
        'notes', m.notes,
        'lockEnabled', m.lock_enabled,
        'version', m.version,
        'createdAt', m.created_at,
        'updatedAt', m.updated_at,
        'locks', COALESCE((
          SELECT jsonb_agg(
            jsonb_build_object(
              'id', l.id,
              'sequence', l.lock_sequence,
              'lockedAt', l.locked_at,
              'note', l.note,
              'status', l.status,
              'version', l.version,
              'hasPassword', l.active_password_id IS NOT NULL,
              'passwordVersion', password.password_version
            ) ORDER BY l.lock_sequence
          )
          FROM public.commercial_supplier_machine_locks l
          LEFT JOIN public.commercial_supplier_machine_lock_passwords password
            ON password.id = l.active_password_id
            AND password.org_id = l.org_id
            AND password.machine_id = l.machine_id
          WHERE l.org_id = m.org_id
            AND l.machine_id = m.id
            AND l.status = 'active'
        ), '[]'::jsonb),
        'passwordHistoryCount', (
          SELECT count(*)
          FROM public.commercial_supplier_machine_lock_passwords password
          WHERE password.org_id = m.org_id
            AND password.machine_id = m.id
        )
      ) AS row_value
    FROM public.commercial_supplier_machines m
    WHERE m.org_id = v_actor.org_id
      AND m.supplier_id = p_supplier_id
  ) machine_rows;

  IF v_actor.role IN ('admin','manager') THEN
    SELECT COALESCE(jsonb_agg(
      jsonb_build_object(
        'id', e.id,
        'machineId', e.machine_id,
        'lockId', e.lock_id,
        'action', e.action,
        'actorProfileId', e.actor_profile_id,
        'actorName', actor.full_name,
        'metadata', e.metadata - 'requestPayload' - 'response',
        'createdAt', e.created_at
      ) ORDER BY e.created_at DESC
    ), '[]'::jsonb)
    INTO v_history
    FROM (
      SELECT *
      FROM public.commercial_supplier_audit_events e
      WHERE e.org_id = v_actor.org_id
        AND e.supplier_id = p_supplier_id
        AND e.machine_id IS NOT NULL
      ORDER BY e.created_at DESC
      LIMIT 200
    ) e
    JOIN public.profiles actor ON actor.id = e.actor_profile_id;
  END IF;

  RETURN jsonb_build_object(
    'supplierId', v_supplier.id,
    'supplierCategory', v_supplier.category,
    'canManage', v_actor.role IN ('admin','manager'),
    'canViewPasswords', v_actor.role IN ('admin','manager'),
    'machines', v_machines,
    'history', v_history
  );
END;
$list$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_machine_lock_password_index(
  p_machine_id uuid
) RETURNS TABLE(
  lock_id uuid,
  password_version integer,
  fingerprint text
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $password_index$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_machine public.commercial_supplier_machines%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager');
  IF NOT FOUND OR p_machine_id IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_machine
  FROM public.commercial_supplier_machines m
  WHERE m.id = p_machine_id
    AND m.org_id = v_actor.org_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MACHINE_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT password.lock_id, password.password_version, password.fingerprint
  FROM public.commercial_supplier_machine_lock_passwords password
  WHERE password.org_id = v_actor.org_id
    AND password.machine_id = p_machine_id;
END;
$password_index$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_machine_lock_save(
  p_machine_id uuid,
  p_supplier_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_machine jsonb,
  p_locks jsonb
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $save$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_supplier public.commercial_suppliers%ROWTYPE;
  v_machine public.commercial_supplier_machines%ROWTYPE;
  v_lock public.commercial_supplier_machine_locks%ROWTYPE;
  v_event public.commercial_supplier_audit_events%ROWTYPE;
  v_lock_item jsonb;
  v_envelope jsonb;
  v_safe_locks jsonb := '[]'::jsonb;
  v_safe_lock jsonb;
  v_response jsonb;
  v_machine_no text;
  v_name text;
  v_model text;
  v_serial_no text;
  v_purchase_order_ref text;
  v_notes text;
  v_product_id uuid;
  v_lock_enabled boolean;
  v_sequence integer;
  v_previous_at timestamptz;
  v_locked_at timestamptz;
  v_lock_note text;
  v_password_id uuid;
  v_password_version integer;
  v_ciphertext text;
  v_iv text;
  v_gcm_tag text;
  v_key_version text;
  v_fingerprint text;
  v_payload_locks jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_supplier_id IS NULL
    OR p_machine IS NULL OR jsonb_typeof(p_machine) <> 'object'
    OR p_locks IS NULL OR jsonb_typeof(p_locks) <> 'array'
    OR p_expected_version IS NULL OR p_expected_version < 0
    OR jsonb_array_length(p_locks) > 3
  THEN
    RAISE EXCEPTION 'INVALID_MACHINE_LOCK_INPUT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_supplier
  FROM public.commercial_suppliers s
  WHERE s.id = p_supplier_id
    AND s.org_id = v_actor.org_id
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SUPPLIER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  IF v_supplier.category <> '设备供应商' OR v_supplier.status <> 'active' THEN
    RAISE EXCEPTION 'EQUIPMENT_SUPPLIER_REQUIRED' USING ERRCODE = '42501';
  END IF;

  v_name := btrim(COALESCE(p_machine->>'name',''));
  v_model := btrim(COALESCE(p_machine->>'model',''));
  v_serial_no := btrim(COALESCE(p_machine->>'serialNo',''));
  v_purchase_order_ref := btrim(
    COALESCE(p_machine->>'purchaseOrderRef','')
  );
  v_notes := btrim(COALESCE(p_machine->>'notes',''));
  v_product_id := NULLIF(p_machine->>'supplierProductId','')::uuid;
  IF jsonb_typeof(COALESCE(p_machine->'lockEnabled','false'::jsonb))
      IS DISTINCT FROM 'boolean'
  THEN
    RAISE EXCEPTION 'INVALID_LOCK_ENABLED' USING ERRCODE = '22023';
  END IF;
  v_lock_enabled := (p_machine->>'lockEnabled')::boolean;
  IF length(v_name) NOT BETWEEN 1 AND 300
    OR length(v_model) > 300
    OR length(v_serial_no) > 200
    OR length(v_purchase_order_ref) > 200
    OR length(v_notes) > 3000
    OR (NOT v_lock_enabled AND jsonb_array_length(p_locks) > 0)
    OR (v_lock_enabled AND jsonb_array_length(p_locks) = 0)
  THEN
    RAISE EXCEPTION 'INVALID_MACHINE_LOCK_INPUT' USING ERRCODE = '22023';
  END IF;

  IF v_product_id IS NOT NULL AND NOT EXISTS (
    SELECT 1
    FROM public.commercial_supplier_products sp
    WHERE sp.id = v_product_id
      AND sp.org_id = v_actor.org_id
      AND sp.supplier_id = p_supplier_id
  ) THEN
    RAISE EXCEPTION 'SUPPLIER_PRODUCT_REFERENCE_INVALID'
      USING ERRCODE = '42501';
  END IF;

  FOR v_lock_item IN
    SELECT value FROM jsonb_array_elements(p_locks)
  LOOP
    IF jsonb_typeof(v_lock_item) <> 'object' THEN
      RAISE EXCEPTION 'INVALID_LOCK_ITEM' USING ERRCODE = '22023';
    END IF;
    v_sequence := NULLIF(v_lock_item->>'sequence','')::integer;
    v_locked_at := NULLIF(v_lock_item->>'lockedAt','')::timestamptz;
    v_lock_note := btrim(COALESCE(v_lock_item->>'note',''));
    IF v_sequence NOT BETWEEN 1 AND 3
      OR v_sequence <> jsonb_array_length(v_safe_locks) + 1
      OR v_locked_at IS NULL
      OR length(v_lock_note) > 1000
      OR (v_previous_at IS NOT NULL AND v_locked_at <= v_previous_at)
      OR EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_safe_locks) prior
        WHERE (prior->>'sequence')::integer = v_sequence
      )
    THEN
      RAISE EXCEPTION 'INVALID_LOCK_SEQUENCE_OR_DATETIME'
        USING ERRCODE = '22023';
    END IF;
    v_envelope := v_lock_item->'passwordEnvelope';
    IF v_envelope IS NOT NULL
      AND jsonb_typeof(v_envelope) <> 'null'
    THEN
      IF jsonb_typeof(v_envelope) <> 'object'
        OR length(COALESCE(v_envelope->>'ciphertext','')) NOT BETWEEN 24 AND 2000
        OR COALESCE(v_envelope->>'ciphertext','') !~ '^[A-Za-z0-9_-]+$'
        OR COALESCE(v_envelope->>'iv','') !~ '^[A-Za-z0-9_-]{16}$'
        OR COALESCE(v_envelope->>'tag','') !~ '^[A-Za-z0-9_-]{22}$'
        OR length(COALESCE(v_envelope->>'keyVersion','')) NOT BETWEEN 1 AND 50
        OR COALESCE(v_envelope->>'fingerprint','') !~ '^[0-9a-f]{64}$'
      THEN
        RAISE EXCEPTION 'INVALID_PASSWORD_ENVELOPE'
          USING ERRCODE = '22023';
      END IF;
    ELSE
      v_envelope := NULL;
    END IF;
    v_safe_lock := jsonb_build_object(
      'id', NULLIF(v_lock_item->>'id','')::uuid,
      'sequence', v_sequence,
      'lockedAt', v_locked_at,
      'note', v_lock_note,
      'hasNewPassword', v_envelope IS NOT NULL
    );
    v_safe_locks := v_safe_locks || jsonb_build_array(v_safe_lock);
    v_previous_at := v_locked_at;
  END LOOP;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-machine-lock-request:' || p_request_id::text, 0)
  );
  SELECT * INTO v_event
  FROM public.commercial_supplier_audit_events e
  WHERE e.org_id = v_actor.org_id
    AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_event.actor_profile_id <> v_actor.id
      OR v_event.action <> 'MACHINE_LOCK_CONFIG_SAVED'
      OR v_event.supplier_id <> p_supplier_id
      OR (v_event.metadata->'requestMachine') IS DISTINCT FROM p_machine
      OR (v_event.metadata->'requestLocks') IS DISTINCT FROM v_safe_locks
    THEN
      RAISE EXCEPTION 'REQUEST_MISMATCH' USING ERRCODE = '23505';
    END IF;
    RETURN v_event.metadata->'response';
  END IF;

  IF p_machine_id IS NULL THEN
    IF p_expected_version <> 0 THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_machine_no := 'HD-MACH-'
      || to_char(clock_timestamp() AT TIME ZONE 'Asia/Shanghai','YYMM')
      || '-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
    INSERT INTO public.commercial_supplier_machines (
      org_id, supplier_id, supplier_product_id, machine_no, name, model,
      serial_no, purchase_order_ref, notes, lock_enabled, version,
      created_by_profile_id, updated_by_profile_id
    ) VALUES (
      v_actor.org_id, p_supplier_id, v_product_id, v_machine_no,
      v_name, v_model, v_serial_no, v_purchase_order_ref, v_notes,
      v_lock_enabled, 1, v_actor.id, v_actor.id
    ) RETURNING * INTO v_machine;
  ELSE
    SELECT * INTO v_machine
    FROM public.commercial_supplier_machines m
    WHERE m.id = p_machine_id
      AND m.org_id = v_actor.org_id
      AND m.supplier_id = p_supplier_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'MACHINE_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    IF v_machine.version <> p_expected_version THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    UPDATE public.commercial_supplier_machines m
    SET supplier_product_id = v_product_id,
        name = v_name,
        model = v_model,
        serial_no = v_serial_no,
        purchase_order_ref = v_purchase_order_ref,
        notes = v_notes,
        lock_enabled = v_lock_enabled,
        version = version + 1,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp()
    WHERE m.id = v_machine.id
    RETURNING * INTO v_machine;
  END IF;

  UPDATE public.commercial_supplier_machine_locks l
  SET status = 'disabled',
      active_password_id = NULL,
      version = version + 1,
      updated_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE l.org_id = v_actor.org_id
    AND l.machine_id = v_machine.id
    AND l.status = 'active'
    AND l.lock_sequence NOT IN (
      SELECT (value->>'sequence')::integer
      FROM jsonb_array_elements(v_safe_locks)
    );

  FOR v_lock_item IN
    SELECT value FROM jsonb_array_elements(p_locks)
  LOOP
    v_sequence := (v_lock_item->>'sequence')::integer;
    v_locked_at := (v_lock_item->>'lockedAt')::timestamptz;
    v_lock_note := btrim(COALESCE(v_lock_item->>'note',''));
    v_envelope := v_lock_item->'passwordEnvelope';
    IF v_envelope IS NOT NULL
      AND jsonb_typeof(v_envelope) = 'null'
    THEN
      v_envelope := NULL;
    END IF;

    SELECT * INTO v_lock
    FROM public.commercial_supplier_machine_locks l
    WHERE l.org_id = v_actor.org_id
      AND l.machine_id = v_machine.id
      AND l.lock_sequence = v_sequence
    FOR UPDATE;
    IF NOT FOUND THEN
      INSERT INTO public.commercial_supplier_machine_locks (
        org_id, supplier_id, machine_id, lock_sequence, locked_at, note,
        status, version, created_by_profile_id, updated_by_profile_id
      ) VALUES (
        v_actor.org_id, p_supplier_id, v_machine.id, v_sequence, v_locked_at,
        v_lock_note, 'active', 1, v_actor.id, v_actor.id
      ) RETURNING * INTO v_lock;
    END IF;

    IF v_envelope IS NOT NULL THEN
      v_ciphertext := v_envelope->>'ciphertext';
      v_iv := v_envelope->>'iv';
      v_gcm_tag := v_envelope->>'tag';
      v_key_version := v_envelope->>'keyVersion';
      v_fingerprint := v_envelope->>'fingerprint';
      IF EXISTS (
        SELECT 1
        FROM public.commercial_supplier_machine_lock_passwords password
        WHERE password.org_id = v_actor.org_id
          AND password.machine_id = v_machine.id
          AND password.fingerprint = v_fingerprint
      ) THEN
        RAISE EXCEPTION 'MACHINE_LOCK_PASSWORD_DUPLICATE'
          USING ERRCODE = '23505';
      END IF;
      SELECT COALESCE(max(password.password_version),0) + 1
      INTO v_password_version
      FROM public.commercial_supplier_machine_lock_passwords password
      WHERE password.org_id = v_actor.org_id
        AND password.lock_id = v_lock.id;
      INSERT INTO public.commercial_supplier_machine_lock_passwords (
        org_id, supplier_id, machine_id, lock_id, password_version,
        ciphertext, iv, gcm_tag, key_version, fingerprint,
        created_by_profile_id
      ) VALUES (
        v_actor.org_id, p_supplier_id, v_machine.id, v_lock.id,
        v_password_version, v_ciphertext, v_iv, v_gcm_tag, v_key_version,
        v_fingerprint, v_actor.id
      ) RETURNING id INTO v_password_id;
    ELSE
      SELECT password.id INTO v_password_id
      FROM public.commercial_supplier_machine_lock_passwords password
      WHERE password.id = v_lock.active_password_id
        AND password.org_id = v_actor.org_id
        AND password.machine_id = v_machine.id
        AND password.lock_id = v_lock.id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'MACHINE_LOCK_PASSWORD_REQUIRED'
          USING ERRCODE = '22023';
      END IF;
    END IF;

    UPDATE public.commercial_supplier_machine_locks l
    SET locked_at = v_locked_at,
        note = v_lock_note,
        status = 'active',
        active_password_id = v_password_id,
        version = CASE WHEN l.status = 'active' THEN l.version ELSE l.version + 1 END,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp()
    WHERE l.id = v_lock.id
    RETURNING * INTO v_lock;
  END LOOP;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', l.id,
      'sequence', l.lock_sequence,
      'lockedAt', l.locked_at,
      'note', l.note,
      'status', l.status,
      'version', l.version,
      'hasPassword', l.active_password_id IS NOT NULL,
      'passwordVersion', password.password_version
    ) ORDER BY l.lock_sequence
  ), '[]'::jsonb)
  INTO v_payload_locks
  FROM public.commercial_supplier_machine_locks l
  LEFT JOIN public.commercial_supplier_machine_lock_passwords password
    ON password.id = l.active_password_id
  WHERE l.org_id = v_actor.org_id
    AND l.machine_id = v_machine.id
    AND l.status = 'active';

  v_response := jsonb_build_object(
    'id', v_machine.id,
    'supplierId', v_machine.supplier_id,
    'supplierProductId', v_machine.supplier_product_id,
    'machineNo', v_machine.machine_no,
    'name', v_machine.name,
    'model', v_machine.model,
    'serialNo', v_machine.serial_no,
    'purchaseOrderRef', v_machine.purchase_order_ref,
    'notes', v_machine.notes,
    'lockEnabled', v_machine.lock_enabled,
    'version', v_machine.version,
    'createdAt', v_machine.created_at,
    'updatedAt', v_machine.updated_at,
    'locks', v_payload_locks,
    'passwordHistoryCount', (
      SELECT count(*)
      FROM public.commercial_supplier_machine_lock_passwords password
      WHERE password.org_id = v_actor.org_id
        AND password.machine_id = v_machine.id
    )
  );

  INSERT INTO public.commercial_supplier_audit_events (
    org_id, supplier_id, machine_id, request_id, action,
    actor_profile_id, metadata
  ) VALUES (
    v_actor.org_id, p_supplier_id, v_machine.id, p_request_id,
    'MACHINE_LOCK_CONFIG_SAVED', v_actor.id,
    jsonb_build_object(
      'response', v_response,
      'requestMachine', p_machine,
      'requestLocks', v_safe_locks,
      'lockCount', jsonb_array_length(v_payload_locks)
    )
  );
  RETURN v_response;
END;
$save$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_machine_lock_password_access(
  p_machine_id uuid,
  p_lock_id uuid,
  p_request_id uuid,
  p_action text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $access$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_machine public.commercial_supplier_machines%ROWTYPE;
  v_lock public.commercial_supplier_machine_locks%ROWTYPE;
  v_password public.commercial_supplier_machine_lock_passwords%ROWTYPE;
  v_event public.commercial_supplier_audit_events%ROWTYPE;
  v_action text;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager');
  IF NOT FOUND OR p_machine_id IS NULL OR p_lock_id IS NULL
    OR p_request_id IS NULL OR p_action NOT IN ('REVEAL','COPY')
  THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_machine
  FROM public.commercial_supplier_machines m
  WHERE m.id = p_machine_id
    AND m.org_id = v_actor.org_id
    AND m.lock_enabled;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MACHINE_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_lock
  FROM public.commercial_supplier_machine_locks l
  WHERE l.id = p_lock_id
    AND l.org_id = v_actor.org_id
    AND l.machine_id = p_machine_id
    AND l.status = 'active'
    AND l.active_password_id IS NOT NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MACHINE_LOCK_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_password
  FROM public.commercial_supplier_machine_lock_passwords password
  WHERE password.id = v_lock.active_password_id
    AND password.org_id = v_actor.org_id
    AND password.machine_id = p_machine_id
    AND password.lock_id = p_lock_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MACHINE_LOCK_PASSWORD_NOT_FOUND' USING ERRCODE = '42501';
  END IF;

  v_action := CASE p_action
    WHEN 'REVEAL' THEN 'MACHINE_LOCK_PASSWORD_REVEALED'
    ELSE 'MACHINE_LOCK_PASSWORD_COPIED'
  END;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-machine-lock-request:' || p_request_id::text, 0)
  );
  SELECT * INTO v_event
  FROM public.commercial_supplier_audit_events e
  WHERE e.org_id = v_actor.org_id
    AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_event.actor_profile_id <> v_actor.id
      OR v_event.action <> v_action
      OR v_event.machine_id <> p_machine_id
      OR v_event.lock_id <> p_lock_id
    THEN
      RAISE EXCEPTION 'REQUEST_MISMATCH' USING ERRCODE = '23505';
    END IF;
  ELSE
    INSERT INTO public.commercial_supplier_audit_events (
      org_id, supplier_id, machine_id, lock_id, request_id, action,
      actor_profile_id, metadata
    ) VALUES (
      v_actor.org_id, v_machine.supplier_id, v_machine.id, v_lock.id,
      p_request_id, v_action, v_actor.id,
      jsonb_build_object(
        'lockSequence', v_lock.lock_sequence,
        'passwordVersion', v_password.password_version
      )
    );
  END IF;

  RETURN jsonb_build_object(
    'machineId', v_machine.id,
    'machineNo', v_machine.machine_no,
    'machineName', v_machine.name,
    'lockId', v_lock.id,
    'sequence', v_lock.lock_sequence,
    'passwordVersion', v_password.password_version,
    'ciphertext', v_password.ciphertext,
    'iv', v_password.iv,
    'tag', v_password.gcm_tag,
    'keyVersion', v_password.key_version
  );
END;
$access$;

REVOKE ALL ON FUNCTION public.commercial_supplier_machine_lock_list(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.commercial_supplier_machine_lock_password_index(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.commercial_supplier_machine_lock_save(
  uuid,uuid,integer,uuid,jsonb,jsonb
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.commercial_supplier_machine_lock_password_access(
  uuid,uuid,uuid,text
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.commercial_supplier_machine_lock_list(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_machine_lock_password_index(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_machine_lock_save(
  uuid,uuid,integer,uuid,jsonb,jsonb
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_machine_lock_password_access(
  uuid,uuid,uuid,text
) TO authenticated;

DROP TRIGGER IF EXISTS commercial_supplier_machine_passwords_immutable
  ON public.commercial_supplier_machine_lock_passwords;
CREATE TRIGGER commercial_supplier_machine_passwords_immutable
BEFORE UPDATE OR DELETE ON public.commercial_supplier_machine_lock_passwords
FOR EACH ROW EXECUTE FUNCTION public.commercial_supplier_immutable_record();

COMMIT;
