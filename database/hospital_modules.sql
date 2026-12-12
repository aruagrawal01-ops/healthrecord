-- ============================================================
-- Hospital modules (Review 3): in-patient care, pharmacy, billing, staff
-- Run after bulk_demo_data.sql, then hospital_demo_data.sql.
-- Full order:
--   schema.sql -> advanced_features.sql -> seed_data.sql -> bulk_demo_data.sql
--   -> hospital_modules.sql -> hospital_demo_data.sql
--
-- New roles:     pharmacist, receptionist (front desk + billing)
-- New tables:    pharmacists, receptionists, wards, beds, admissions, staff,
--                medicines, prescription_items, lab_test_catalog,
--                invoices, invoice_items, payments
-- Procedures:    sp_admit_patient, sp_transfer_bed, sp_discharge_patient,
--                sp_dispense_item, sp_record_payment
-- Functions:     fn_current_invoice, fn_invoice_total, fn_invoice_paid,
--                fn_refresh_invoice_status, fn_stay_days
-- Triggers:      trg_admission_bed, trg_visit_billing, trg_lab_billing,
--                trg_invoice_item_status, trg_payment_check, trg_payment_status
-- Views:         view_bed_occupancy, view_current_inpatients, view_invoice_summary,
--                view_pharmacy_queue, view_stock_alerts
-- ============================================================

DROP TABLE IF EXISTS payments CASCADE;
DROP TABLE IF EXISTS invoice_items CASCADE;
DROP TABLE IF EXISTS invoices CASCADE;
DROP TABLE IF EXISTS prescription_items CASCADE;
DROP TABLE IF EXISTS medicines CASCADE;
DROP TABLE IF EXISTS lab_test_catalog CASCADE;
DROP TABLE IF EXISTS admissions CASCADE;
DROP TABLE IF EXISTS staff CASCADE;
DROP TABLE IF EXISTS beds CASCADE;
DROP TABLE IF EXISTS wards CASCADE;
DROP TABLE IF EXISTS receptionists CASCADE;
DROP TABLE IF EXISTS pharmacists CASCADE;

-- ------------------------------------------------------------
-- Two more login roles
-- ------------------------------------------------------------
ALTER TABLE users DROP CONSTRAINT IF EXISTS users_role_check;
ALTER TABLE users ADD CONSTRAINT users_role_check
    CHECK (role IN ('patient', 'doctor', 'lab_assistant', 'admin', 'pharmacist', 'receptionist'));

ALTER TABLE announcements DROP CONSTRAINT IF EXISTS announcements_audience_check;
ALTER TABLE announcements ADD CONSTRAINT announcements_audience_check
    CHECK (audience IN ('all', 'patient', 'doctor', 'lab_assistant', 'pharmacist', 'receptionist'));

ALTER TABLE doctors ADD COLUMN IF NOT EXISTS consultation_fee NUMERIC(8,2) NOT NULL DEFAULT 500
    CHECK (consultation_fee >= 0);

CREATE TABLE pharmacists (
    pharmacist_id SERIAL PRIMARY KEY,
    user_id INTEGER UNIQUE NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    full_name VARCHAR(100) NOT NULL,
    license_no VARCHAR(30) UNIQUE,
    phone VARCHAR(15)
);

CREATE TABLE receptionists (
    receptionist_id SERIAL PRIMARY KEY,
    user_id INTEGER UNIQUE NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    full_name VARCHAR(100) NOT NULL,
    desk VARCHAR(50),
    phone VARCHAR(15)
);

-- ------------------------------------------------------------
-- In-patient department: wards -> beds -> admissions
-- ------------------------------------------------------------
CREATE TABLE wards (
    ward_id SERIAL PRIMARY KEY,
    name VARCHAR(80) NOT NULL UNIQUE,
    ward_type VARCHAR(20) NOT NULL
        CHECK (ward_type IN ('General', 'Semi-Private', 'Private', 'ICU', 'Maternity', 'Pediatric', 'Emergency')),
    department_id INTEGER REFERENCES departments(department_id) ON DELETE SET NULL,
    floor SMALLINT NOT NULL DEFAULT 0 CHECK (floor BETWEEN 0 AND 20),
    daily_rate NUMERIC(8,2) NOT NULL CHECK (daily_rate >= 0)
);

CREATE TABLE beds (
    bed_id SERIAL PRIMARY KEY,
    ward_id INTEGER NOT NULL REFERENCES wards(ward_id) ON DELETE CASCADE,
    bed_number VARCHAR(10) NOT NULL,
    status VARCHAR(15) NOT NULL DEFAULT 'Available'
        CHECK (status IN ('Available', 'Occupied', 'Maintenance')),
    UNIQUE (ward_id, bed_number)
);

CREATE TABLE admissions (
    admission_id SERIAL PRIMARY KEY,
    patient_id INTEGER NOT NULL REFERENCES patients(patient_id) ON DELETE CASCADE,
    doctor_id INTEGER NOT NULL REFERENCES doctors(doctor_id) ON DELETE RESTRICT,
    bed_id INTEGER NOT NULL REFERENCES beds(bed_id) ON DELETE RESTRICT,
    admitted_at TIMESTAMP NOT NULL DEFAULT LOCALTIMESTAMP,
    discharged_at TIMESTAMP,
    reason VARCHAR(255) NOT NULL,
    status VARCHAR(15) NOT NULL DEFAULT 'Admitted' CHECK (status IN ('Admitted', 'Discharged')),
    discharge_summary TEXT,
    CHECK (discharged_at IS NULL OR discharged_at >= admitted_at),
    CHECK ((status = 'Admitted') = (discharged_at IS NULL))
);
-- A patient can hold only one live admission, and a bed only one live patient.
CREATE UNIQUE INDEX uq_active_admission_patient ON admissions(patient_id) WHERE status = 'Admitted';
CREATE UNIQUE INDEX uq_active_admission_bed ON admissions(bed_id) WHERE status = 'Admitted';
CREATE INDEX idx_admissions_doctor ON admissions(doctor_id);

-- Nurses and support staff (no login of their own; managed by admin)
CREATE TABLE staff (
    staff_id SERIAL PRIMARY KEY,
    full_name VARCHAR(100) NOT NULL,
    staff_role VARCHAR(30) NOT NULL
        CHECK (staff_role IN ('Nurse', 'Head Nurse', 'Ward Attendant', 'Technician', 'Housekeeping', 'Security')),
    department_id INTEGER REFERENCES departments(department_id) ON DELETE SET NULL,
    ward_id INTEGER REFERENCES wards(ward_id) ON DELETE SET NULL,
    shift VARCHAR(10) NOT NULL CHECK (shift IN ('Morning', 'Evening', 'Night')),
    phone VARCHAR(15),
    joined_on DATE NOT NULL DEFAULT CURRENT_DATE,
    is_active BOOLEAN NOT NULL DEFAULT TRUE
);

-- ------------------------------------------------------------
-- Pharmacy: medicine stock and structured prescription lines
-- ------------------------------------------------------------
CREATE TABLE medicines (
    medicine_id SERIAL PRIMARY KEY,
    name VARCHAR(120) NOT NULL UNIQUE,
    category VARCHAR(50) NOT NULL,
    form VARCHAR(15) NOT NULL
        CHECK (form IN ('Tablet', 'Capsule', 'Syrup', 'Injection', 'Ointment', 'Drops', 'Inhaler')),
    manufacturer VARCHAR(80),
    unit_price NUMERIC(8,2) NOT NULL CHECK (unit_price >= 0),
    stock_qty INTEGER NOT NULL DEFAULT 0 CHECK (stock_qty >= 0),
    reorder_level INTEGER NOT NULL DEFAULT 50 CHECK (reorder_level >= 0),
    expiry_date DATE NOT NULL
);

-- One medical record (visit) prescribes many medicines; this is the M:N bridge.
CREATE TABLE prescription_items (
    item_id SERIAL PRIMARY KEY,
    record_id INTEGER NOT NULL REFERENCES medical_records(record_id) ON DELETE CASCADE,
    medicine_id INTEGER NOT NULL REFERENCES medicines(medicine_id) ON DELETE RESTRICT,
    dosage VARCHAR(50) NOT NULL,
    frequency VARCHAR(50) NOT NULL,
    duration_days SMALLINT NOT NULL CHECK (duration_days BETWEEN 1 AND 365),
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    status VARCHAR(12) NOT NULL DEFAULT 'Pending' CHECK (status IN ('Pending', 'Dispensed', 'Cancelled')),
    dispensed_by INTEGER REFERENCES pharmacists(pharmacist_id) ON DELETE SET NULL,
    dispensed_at TIMESTAMP,
    CHECK ((status = 'Dispensed') = (dispensed_at IS NOT NULL))
);
CREATE INDEX idx_rx_status ON prescription_items(status);
CREATE INDEX idx_rx_record ON prescription_items(record_id);

-- Price list for lab tests; a test not in the list is billed at 400
CREATE TABLE lab_test_catalog (
    test_name VARCHAR(150) PRIMARY KEY,
    price NUMERIC(8,2) NOT NULL CHECK (price >= 0)
);

-- ------------------------------------------------------------
-- Billing: invoice -> items, invoice -> payments
-- An admission has exactly one invoice; out-patient charges raised
-- on the same day share one invoice.
-- ------------------------------------------------------------
CREATE TABLE invoices (
    invoice_id SERIAL PRIMARY KEY,
    patient_id INTEGER NOT NULL REFERENCES patients(patient_id) ON DELETE CASCADE,
    admission_id INTEGER UNIQUE REFERENCES admissions(admission_id) ON DELETE SET NULL,
    created_at TIMESTAMP NOT NULL DEFAULT LOCALTIMESTAMP,
    discount NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (discount >= 0),
    status VARCHAR(15) NOT NULL DEFAULT 'Unpaid' CHECK (status IN ('Unpaid', 'Partially Paid', 'Paid'))
);
CREATE INDEX idx_invoices_patient ON invoices(patient_id);
CREATE INDEX idx_invoices_status ON invoices(status);

CREATE TABLE invoice_items (
    item_id SERIAL PRIMARY KEY,
    invoice_id INTEGER NOT NULL REFERENCES invoices(invoice_id) ON DELETE CASCADE,
    category VARCHAR(15) NOT NULL
        CHECK (category IN ('Consultation', 'Lab', 'Pharmacy', 'Room', 'Procedure', 'Other')),
    description VARCHAR(200) NOT NULL,
    quantity INTEGER NOT NULL DEFAULT 1 CHECK (quantity > 0),
    unit_price NUMERIC(10,2) NOT NULL CHECK (unit_price >= 0),
    created_at TIMESTAMP NOT NULL DEFAULT LOCALTIMESTAMP
);
CREATE INDEX idx_invoice_items_invoice ON invoice_items(invoice_id);

CREATE TABLE payments (
    payment_id SERIAL PRIMARY KEY,
    invoice_id INTEGER NOT NULL REFERENCES invoices(invoice_id) ON DELETE CASCADE,
    amount NUMERIC(10,2) NOT NULL CHECK (amount > 0),
    method VARCHAR(12) NOT NULL CHECK (method IN ('Cash', 'Card', 'UPI', 'Insurance')),
    reference VARCHAR(60),
    received_by INTEGER REFERENCES receptionists(receptionist_id) ON DELETE SET NULL,
    paid_at TIMESTAMP NOT NULL DEFAULT LOCALTIMESTAMP
);
CREATE INDEX idx_payments_invoice ON payments(invoice_id);

-- ============================================================
-- Functions
-- ============================================================

-- Sum of an invoice's lines less its discount (never negative)
CREATE OR REPLACE FUNCTION fn_invoice_total(p_invoice_id INTEGER)
RETURNS NUMERIC
LANGUAGE sql STABLE AS $$
    SELECT GREATEST(COALESCE((SELECT SUM(quantity * unit_price) FROM invoice_items WHERE invoice_id = p_invoice_id), 0)
                    - (SELECT discount FROM invoices WHERE invoice_id = p_invoice_id), 0);
$$;

CREATE OR REPLACE FUNCTION fn_invoice_paid(p_invoice_id INTEGER)
RETURNS NUMERIC
LANGUAGE sql STABLE AS $$
    SELECT COALESCE(SUM(amount), 0) FROM payments WHERE invoice_id = p_invoice_id;
$$;

-- Recompute Unpaid / Partially Paid / Paid from the items and payments
CREATE OR REPLACE FUNCTION fn_refresh_invoice_status(p_invoice_id INTEGER)
RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE
    v_total NUMERIC := fn_invoice_total(p_invoice_id);
    v_paid NUMERIC := fn_invoice_paid(p_invoice_id);
BEGIN
    UPDATE invoices SET status = CASE
            WHEN v_paid = 0 THEN 'Unpaid'
            WHEN v_paid >= v_total THEN 'Paid'
            ELSE 'Partially Paid' END
    WHERE invoice_id = p_invoice_id;
END;
$$;

-- The invoice a new charge for this patient belongs on:
--   1. the invoice of the patient's live admission (created if missing), else
--   2. today's unsettled out-patient invoice, else
--   3. a fresh out-patient invoice.
CREATE OR REPLACE FUNCTION fn_current_invoice(p_patient_id INTEGER)
RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE
    v_admission_id INTEGER;
    v_invoice_id INTEGER;
BEGIN
    SELECT admission_id INTO v_admission_id FROM admissions
    WHERE patient_id = p_patient_id AND status = 'Admitted';

    IF FOUND THEN
        SELECT invoice_id INTO v_invoice_id FROM invoices WHERE admission_id = v_admission_id;
        IF NOT FOUND THEN
            INSERT INTO invoices (patient_id, admission_id) VALUES (p_patient_id, v_admission_id)
            RETURNING invoice_id INTO v_invoice_id;
        END IF;
        RETURN v_invoice_id;
    END IF;

    SELECT invoice_id INTO v_invoice_id FROM invoices
    WHERE patient_id = p_patient_id AND admission_id IS NULL AND status <> 'Paid'
      AND created_at::date = CURRENT_DATE
    ORDER BY created_at DESC LIMIT 1;

    IF NOT FOUND THEN
        INSERT INTO invoices (patient_id) VALUES (p_patient_id) RETURNING invoice_id INTO v_invoice_id;
    END IF;
    RETURN v_invoice_id;
END;
$$;

-- Billable days for a stay: calendar days, minimum one
CREATE OR REPLACE FUNCTION fn_stay_days(p_from TIMESTAMP, p_to TIMESTAMP)
RETURNS INTEGER
LANGUAGE sql IMMUTABLE AS $$
    SELECT GREATEST(p_to::date - p_from::date, 1);
$$;

-- ============================================================
-- Triggers
-- ============================================================

-- Bed status follows admissions: admit -> Occupied, discharge -> Available,
-- transfer -> old bed Available and new bed Occupied.
CREATE OR REPLACE FUNCTION sync_bed_status()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status = 'Admitted' THEN
            UPDATE beds SET status = 'Occupied' WHERE bed_id = NEW.bed_id;
        END IF;
    ELSIF OLD.status = 'Admitted' AND NEW.status = 'Discharged' THEN
        UPDATE beds SET status = 'Available' WHERE bed_id = OLD.bed_id;
    ELSIF NEW.status = 'Admitted' AND NEW.bed_id <> OLD.bed_id THEN
        UPDATE beds SET status = 'Available' WHERE bed_id = OLD.bed_id;
        UPDATE beds SET status = 'Occupied' WHERE bed_id = NEW.bed_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_admission_bed
AFTER INSERT OR UPDATE ON admissions
FOR EACH ROW EXECUTE FUNCTION sync_bed_status();

-- Completing an OPD visit bills the doctor's consultation fee
CREATE OR REPLACE FUNCTION bill_completed_visit()
RETURNS TRIGGER AS $$
DECLARE
    v_fee NUMERIC;
    v_doctor VARCHAR;
BEGIN
    SELECT consultation_fee, full_name INTO v_fee, v_doctor FROM doctors WHERE doctor_id = NEW.doctor_id;
    INSERT INTO invoice_items (invoice_id, category, description, unit_price)
    VALUES (fn_current_invoice(NEW.patient_id), 'Consultation',
            'Consultation with ' || v_doctor || ' (appointment #' || NEW.appointment_id || ')', v_fee);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_visit_billing
AFTER UPDATE OF status ON appointments
FOR EACH ROW WHEN (NEW.status = 'Completed' AND OLD.status <> 'Completed')
EXECUTE FUNCTION bill_completed_visit();

-- Ordering a lab test bills its catalogue price
CREATE OR REPLACE FUNCTION bill_lab_test()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO invoice_items (invoice_id, category, description, unit_price)
    VALUES (fn_current_invoice(NEW.patient_id), 'Lab', NEW.test_name || ' (test #' || NEW.lab_test_id || ')',
            COALESCE((SELECT price FROM lab_test_catalog WHERE test_name = NEW.test_name), 400));
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_lab_billing
AFTER INSERT ON lab_tests
FOR EACH ROW EXECUTE FUNCTION bill_lab_test();

-- A new charge on a settled invoice reopens it
CREATE OR REPLACE FUNCTION refresh_status_after_item()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM fn_refresh_invoice_status(COALESCE(NEW.invoice_id, OLD.invoice_id));
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_invoice_item_status
AFTER INSERT OR UPDATE OR DELETE ON invoice_items
FOR EACH ROW EXECUTE FUNCTION refresh_status_after_item();

-- No overpaying: a payment may not exceed the balance due
CREATE OR REPLACE FUNCTION check_payment_amount()
RETURNS TRIGGER AS $$
DECLARE
    v_balance NUMERIC := fn_invoice_total(NEW.invoice_id) - fn_invoice_paid(NEW.invoice_id);
BEGIN
    IF NEW.amount > v_balance THEN
        RAISE EXCEPTION 'Payment of Rs % is more than the balance due (Rs %).', ROUND(NEW.amount, 2), ROUND(v_balance, 2);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_payment_check
BEFORE INSERT ON payments
FOR EACH ROW EXECUTE FUNCTION check_payment_amount();

CREATE OR REPLACE FUNCTION refresh_status_after_payment()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM fn_refresh_invoice_status(NEW.invoice_id);
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_payment_status
AFTER INSERT ON payments
FOR EACH ROW EXECUTE FUNCTION refresh_status_after_payment();

-- ============================================================
-- Procedures
-- ============================================================

-- Admit a patient to the first free bed of a ward. FOR UPDATE SKIP LOCKED
-- keeps two front-desk clerks from handing out the same bed at once.
CREATE OR REPLACE PROCEDURE sp_admit_patient(
    p_patient_id INTEGER,
    p_doctor_id INTEGER,
    p_ward_id INTEGER,
    p_reason VARCHAR,
    INOUT p_admission_id INTEGER DEFAULT NULL
)
LANGUAGE plpgsql AS $$
DECLARE
    v_bed_id INTEGER;
BEGIN
    IF EXISTS (SELECT 1 FROM admissions WHERE patient_id = p_patient_id AND status = 'Admitted') THEN
        RAISE EXCEPTION 'This patient is already admitted. Discharge or transfer them instead.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM doctors d JOIN users u ON u.user_id = d.user_id
                   WHERE d.doctor_id = p_doctor_id AND u.is_active) THEN
        RAISE EXCEPTION 'The selected doctor is not available.';
    END IF;

    SELECT bed_id INTO v_bed_id FROM beds
    WHERE ward_id = p_ward_id AND status = 'Available'
    ORDER BY bed_id LIMIT 1
    FOR UPDATE SKIP LOCKED;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No free bed in this ward. Choose another ward.';
    END IF;

    INSERT INTO admissions (patient_id, doctor_id, bed_id, reason)
    VALUES (p_patient_id, p_doctor_id, v_bed_id, p_reason)
    RETURNING admission_id INTO p_admission_id;

    INSERT INTO invoices (patient_id, admission_id) VALUES (p_patient_id, p_admission_id);
END;
$$;

-- Move a live admission to another free bed (any ward). Room charges for
-- the part of the stay already spent are billed at the old ward's rate.
CREATE OR REPLACE PROCEDURE sp_transfer_bed(p_admission_id INTEGER, p_new_bed_id INTEGER)
LANGUAGE plpgsql AS $$
DECLARE
    v_adm admissions%ROWTYPE;
    v_rate NUMERIC;
    v_ward VARCHAR;
    v_days INTEGER;
BEGIN
    SELECT * INTO v_adm FROM admissions WHERE admission_id = p_admission_id AND status = 'Admitted' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Admission % is not active.', p_admission_id;
    END IF;

    PERFORM 1 FROM beds WHERE bed_id = p_new_bed_id AND status = 'Available' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'That bed is not free.';
    END IF;

    SELECT w.daily_rate, w.name INTO v_rate, v_ward FROM beds b JOIN wards w ON w.ward_id = b.ward_id WHERE b.bed_id = v_adm.bed_id;
    v_days := LOCALTIMESTAMP::date - v_adm.admitted_at::date;
    IF v_days > 0 THEN
        INSERT INTO invoice_items (invoice_id, category, description, quantity, unit_price)
        VALUES (fn_current_invoice(v_adm.patient_id), 'Room', v_ward || ' stay before transfer', v_days, v_rate);
    END IF;

    -- Restart the room clock for the new ward
    UPDATE admissions SET bed_id = p_new_bed_id, admitted_at = LOCALTIMESTAMP
    WHERE admission_id = p_admission_id;
END;
$$;

-- Discharge: bill the room for the stay, close the admission, free the bed (trigger)
CREATE OR REPLACE PROCEDURE sp_discharge_patient(p_admission_id INTEGER, p_summary TEXT)
LANGUAGE plpgsql AS $$
DECLARE
    v_adm admissions%ROWTYPE;
    v_rate NUMERIC;
    v_ward VARCHAR;
BEGIN
    SELECT * INTO v_adm FROM admissions WHERE admission_id = p_admission_id AND status = 'Admitted' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Admission % is not active.', p_admission_id;
    END IF;

    IF COALESCE(TRIM(p_summary), '') = '' THEN
        RAISE EXCEPTION 'A discharge summary is required.';
    END IF;

    SELECT w.daily_rate, w.name INTO v_rate, v_ward FROM beds b JOIN wards w ON w.ward_id = b.ward_id WHERE b.bed_id = v_adm.bed_id;

    INSERT INTO invoice_items (invoice_id, category, description, quantity, unit_price)
    VALUES (fn_current_invoice(v_adm.patient_id), 'Room', v_ward || ' stay',
            fn_stay_days(v_adm.admitted_at, LOCALTIMESTAMP), v_rate);

    UPDATE admissions SET status = 'Discharged', discharged_at = LOCALTIMESTAMP, discharge_summary = p_summary
    WHERE admission_id = p_admission_id;
END;
$$;

-- Dispense one prescription line: checks stock and expiry, reduces stock,
-- bills the medicine. All or nothing.
CREATE OR REPLACE PROCEDURE sp_dispense_item(p_item_id INTEGER, p_pharmacist_id INTEGER)
LANGUAGE plpgsql AS $$
DECLARE
    v_item prescription_items%ROWTYPE;
    v_med medicines%ROWTYPE;
    v_patient INTEGER;
BEGIN
    SELECT * INTO v_item FROM prescription_items WHERE item_id = p_item_id FOR UPDATE;
    IF NOT FOUND OR v_item.status <> 'Pending' THEN
        RAISE EXCEPTION 'This prescription line is not waiting to be dispensed.';
    END IF;

    SELECT * INTO v_med FROM medicines WHERE medicine_id = v_item.medicine_id FOR UPDATE;
    IF v_med.expiry_date <= CURRENT_DATE THEN
        RAISE EXCEPTION '% has expired (%). Restock before dispensing.', v_med.name, to_char(v_med.expiry_date, 'DD Mon YYYY');
    END IF;
    IF v_med.stock_qty < v_item.quantity THEN
        RAISE EXCEPTION 'Only % unit(s) of % in stock; % needed.', v_med.stock_qty, v_med.name, v_item.quantity;
    END IF;

    UPDATE medicines SET stock_qty = stock_qty - v_item.quantity WHERE medicine_id = v_med.medicine_id;
    UPDATE prescription_items SET status = 'Dispensed', dispensed_by = p_pharmacist_id, dispensed_at = LOCALTIMESTAMP
    WHERE item_id = p_item_id;

    SELECT patient_id INTO v_patient FROM medical_records WHERE record_id = v_item.record_id;
    INSERT INTO invoice_items (invoice_id, category, description, quantity, unit_price)
    VALUES (fn_current_invoice(v_patient), 'Pharmacy', v_med.name, v_item.quantity, v_med.unit_price);
END;
$$;

-- Take a payment at the front desk (trg_payment_check rejects overpayment)
CREATE OR REPLACE PROCEDURE sp_record_payment(
    p_invoice_id INTEGER,
    p_amount NUMERIC,
    p_method VARCHAR,
    p_reference VARCHAR,
    p_receptionist_id INTEGER
)
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM invoices WHERE invoice_id = p_invoice_id) THEN
        RAISE EXCEPTION 'Invoice % does not exist.', p_invoice_id;
    END IF;
    INSERT INTO payments (invoice_id, amount, method, reference, received_by)
    VALUES (p_invoice_id, p_amount, p_method, NULLIF(p_reference, ''), p_receptionist_id);
END;
$$;

-- ============================================================
-- Views
-- ============================================================

CREATE OR REPLACE VIEW view_bed_occupancy AS
SELECT
    w.ward_id,
    w.name AS ward,
    w.ward_type,
    w.floor,
    w.daily_rate,
    dep.name AS department,
    COUNT(b.bed_id) AS total_beds,
    COUNT(*) FILTER (WHERE b.status = 'Occupied') AS occupied,
    COUNT(*) FILTER (WHERE b.status = 'Available') AS available,
    COUNT(*) FILTER (WHERE b.status = 'Maintenance') AS maintenance,
    ROUND(100.0 * COUNT(*) FILTER (WHERE b.status = 'Occupied') / NULLIF(COUNT(b.bed_id), 0), 1) AS occupancy_pct
FROM wards w
LEFT JOIN departments dep ON dep.department_id = w.department_id
LEFT JOIN beds b ON b.ward_id = w.ward_id
GROUP BY w.ward_id, w.name, w.ward_type, w.floor, w.daily_rate, dep.name;

CREATE OR REPLACE VIEW view_current_inpatients AS
SELECT
    a.admission_id,
    a.patient_id,
    p.full_name AS patient_name,
    fn_patient_age(p.dob) AS age,
    p.gender,
    a.doctor_id,
    d.full_name AS doctor_name,
    w.ward_id,
    w.name AS ward,
    b.bed_id,
    b.bed_number,
    a.admitted_at,
    a.reason,
    (CURRENT_DATE - a.admitted_at::date) AS days_in
FROM admissions a
JOIN patients p ON p.patient_id = a.patient_id
JOIN doctors d ON d.doctor_id = a.doctor_id
JOIN beds b ON b.bed_id = a.bed_id
JOIN wards w ON w.ward_id = b.ward_id
WHERE a.status = 'Admitted';

CREATE OR REPLACE VIEW view_invoice_summary AS
SELECT
    i.invoice_id,
    i.patient_id,
    p.full_name AS patient_name,
    i.admission_id,
    i.created_at,
    i.status,
    i.discount,
    COALESCE(it.gross, 0) AS gross,
    GREATEST(COALESCE(it.gross, 0) - i.discount, 0) AS total,
    COALESCE(pm.paid, 0) AS paid,
    GREATEST(COALESCE(it.gross, 0) - i.discount, 0) - COALESCE(pm.paid, 0) AS balance,
    COALESCE(it.lines, 0) AS lines
FROM invoices i
JOIN patients p ON p.patient_id = i.patient_id
LEFT JOIN (SELECT invoice_id, SUM(quantity * unit_price) AS gross, COUNT(*) AS lines FROM invoice_items GROUP BY invoice_id) it
       ON it.invoice_id = i.invoice_id
LEFT JOIN (SELECT invoice_id, SUM(amount) AS paid FROM payments GROUP BY invoice_id) pm
       ON pm.invoice_id = i.invoice_id;

CREATE OR REPLACE VIEW view_pharmacy_queue AS
SELECT
    pi.item_id,
    pi.record_id,
    mr.created_at AS prescribed_at,
    p.patient_id,
    p.full_name AS patient_name,
    d.full_name AS doctor_name,
    m.medicine_id,
    m.name AS medicine,
    m.form,
    pi.dosage,
    pi.frequency,
    pi.duration_days,
    pi.quantity,
    m.stock_qty,
    m.expiry_date,
    (m.stock_qty >= pi.quantity AND m.expiry_date > CURRENT_DATE) AS can_dispense
FROM prescription_items pi
JOIN medical_records mr ON mr.record_id = pi.record_id
JOIN patients p ON p.patient_id = mr.patient_id
JOIN doctors d ON d.doctor_id = mr.doctor_id
JOIN medicines m ON m.medicine_id = pi.medicine_id
WHERE pi.status = 'Pending';

CREATE OR REPLACE VIEW view_stock_alerts AS
SELECT
    medicine_id, name, category, form, stock_qty, reorder_level, expiry_date,
    CASE WHEN expiry_date <= CURRENT_DATE THEN 'Expired'
         WHEN stock_qty = 0 THEN 'Out of stock'
         WHEN stock_qty <= reorder_level THEN 'Low stock'
         ELSE 'Expiring soon' END AS alert
FROM medicines
WHERE stock_qty <= reorder_level OR expiry_date <= CURRENT_DATE + 60;

-- Admin stats now include beds and money
CREATE OR REPLACE VIEW view_hospital_stats AS
SELECT
    (SELECT COUNT(*) FROM beds) AS total_beds,
    (SELECT COUNT(*) FROM beds WHERE status = 'Occupied') AS occupied_beds,
    (SELECT COUNT(*) FROM admissions WHERE status = 'Admitted') AS inpatients,
    (SELECT COUNT(*) FROM admissions WHERE admitted_at::date = CURRENT_DATE) AS admitted_today,
    (SELECT COUNT(*) FROM admissions WHERE discharged_at::date = CURRENT_DATE) AS discharged_today,
    (SELECT COALESCE(SUM(amount), 0) FROM payments WHERE paid_at::date = CURRENT_DATE) AS collected_today,
    (SELECT COALESCE(SUM(amount), 0) FROM payments WHERE paid_at >= date_trunc('month', CURRENT_DATE)) AS collected_month,
    (SELECT COALESCE(SUM(balance), 0) FROM view_invoice_summary WHERE status <> 'Paid') AS outstanding,
    (SELECT COUNT(*) FROM prescription_items WHERE status = 'Pending') AS pending_rx,
    (SELECT COUNT(*) FROM view_stock_alerts) AS stock_alerts,
    (SELECT COUNT(*) FROM staff WHERE is_active) AS active_staff;
