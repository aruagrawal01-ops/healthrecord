-- ============================================================
-- Demo data for the hospital modules. Run after hospital_modules.sql.
-- Deterministic: the same input data always gives the same output,
-- dated relative to the day it runs.
--
-- New demo logins:
--   pharma    / pharma123     (pharmacist)
--   reception / reception123  (front desk and billing)
-- ============================================================

-- ------------------------------------------------------------
-- Accounts: 2 pharmacists, 2 receptionists
-- ------------------------------------------------------------
INSERT INTO users (username, email, password_hash, role) VALUES
    ('pharma', 'pharmacy@hospital.com',
     'scrypt:32768:8:1$ccM3IHC0fSmcG4v7$784b43a815fe13ae16ffd3ca3d75aed7e48bf82082c869691ff8f30c4a117e462c5d547a0a89016138872bcadec5839e1e4db53ad57d722e484b6ce70b1d9fa9', 'pharmacist'),
    ('pharmravi', 'ravi.pharmacy@hospital.com',
     'scrypt:32768:8:1$ccM3IHC0fSmcG4v7$784b43a815fe13ae16ffd3ca3d75aed7e48bf82082c869691ff8f30c4a117e462c5d547a0a89016138872bcadec5839e1e4db53ad57d722e484b6ce70b1d9fa9', 'pharmacist'),
    ('reception', 'frontdesk@hospital.com',
     'scrypt:32768:8:1$zjF7WD90DmxEcosM$d4e33d0947f8c884c19393e076b35f9b656fea32856b8b9dc1870e371457d3b5810d82f4dd0f925af10daa2baf834c3f96d010ec82f31c6adc70ae93771dc934', 'receptionist'),
    ('deskkiran', 'kiran.desk@hospital.com',
     'scrypt:32768:8:1$zjF7WD90DmxEcosM$d4e33d0947f8c884c19393e076b35f9b656fea32856b8b9dc1870e371457d3b5810d82f4dd0f925af10daa2baf834c3f96d010ec82f31c6adc70ae93771dc934', 'receptionist');

INSERT INTO pharmacists (user_id, full_name, license_no, phone)
SELECT user_id, v.full_name, v.license_no, v.phone FROM users u
JOIN (VALUES ('pharma', 'Meera Kulkarni', 'TN-PH-20417', '9840011221'),
             ('pharmravi', 'Ravi Shankar', 'TN-PH-19886', '9840011222')) v(username, full_name, license_no, phone)
  ON v.username = u.username;

INSERT INTO receptionists (user_id, full_name, desk, phone)
SELECT user_id, v.full_name, v.desk, v.phone FROM users u
JOIN (VALUES ('reception', 'Pallavi Desai', 'Main lobby', '9840022331'),
             ('deskkiran', 'Kiran Thomas', 'Emergency desk', '9840022332')) v(username, full_name, desk, phone)
  ON v.username = u.username;

-- ------------------------------------------------------------
-- Consultation fees by department
-- ------------------------------------------------------------
UPDATE doctors d SET consultation_fee = f.fee
FROM departments dep
JOIN (VALUES ('General Medicine', 400), ('Cardiology', 900), ('Orthopedics', 700), ('Pathology', 500),
             ('Pediatrics', 500), ('Dermatology', 600), ('Neurology', 900), ('ENT', 550),
             ('Gynecology', 700), ('Ophthalmology', 550), ('Psychiatry', 800)) f(name, fee) ON f.name = dep.name
WHERE d.department_id = dep.department_id;

-- ------------------------------------------------------------
-- Wards and beds (102 beds)
-- ------------------------------------------------------------
INSERT INTO wards (name, ward_type, department_id, floor, daily_rate)
SELECT v.name, v.ward_type, dep.department_id, v.floor, v.rate
FROM (VALUES ('General Ward A', 'General', 'General Medicine', 1, 900),
             ('General Ward B', 'General', 'General Medicine', 1, 900),
             ('Semi-Private Wing', 'Semi-Private', NULL, 2, 2200),
             ('Private Suites', 'Private', NULL, 3, 4500),
             ('Intensive Care Unit', 'ICU', NULL, 2, 9500),
             ('Cardiac Care Unit', 'ICU', 'Cardiology', 2, 8000),
             ('Maternity Ward', 'Maternity', 'Gynecology', 3, 2500),
             ('Pediatric Ward', 'Pediatric', 'Pediatrics', 1, 1500),
             ('Orthopedic Ward', 'General', 'Orthopedics', 1, 1200),
             ('Emergency Bay', 'Emergency', NULL, 0, 1800)) v(name, ward_type, dept, floor, rate)
LEFT JOIN departments dep ON dep.name = v.dept
ORDER BY array_position(ARRAY['General Ward A', 'General Ward B', 'Semi-Private Wing', 'Private Suites', 'Intensive Care Unit',
                              'Cardiac Care Unit', 'Maternity Ward', 'Pediatric Ward', 'Orthopedic Ward', 'Emergency Bay'], v.name::text);

INSERT INTO beds (ward_id, bed_number)
SELECT w.ward_id, v.prefix || '-' || lpad(n::text, 2, '0')
FROM (VALUES ('General Ward A', 'GA', 16), ('General Ward B', 'GB', 16), ('Semi-Private Wing', 'SP', 10),
             ('Private Suites', 'PR', 8), ('Intensive Care Unit', 'ICU', 8), ('Cardiac Care Unit', 'CCU', 6),
             ('Maternity Ward', 'MW', 10), ('Pediatric Ward', 'PD', 10), ('Orthopedic Ward', 'OR', 10),
             ('Emergency Bay', 'ER', 8)) v(ward, prefix, beds)
JOIN wards w ON w.name = v.ward
CROSS JOIN LATERAL generate_series(1, v.beds) AS n
ORDER BY w.ward_id, n;

UPDATE beds SET status = 'Maintenance' WHERE bed_number IN ('GB-16', 'SP-10');

-- ------------------------------------------------------------
-- Nursing and support staff (40)
-- ------------------------------------------------------------
INSERT INTO staff (full_name, staff_role, department_id, ward_id, shift, phone, joined_on)
SELECT
    fn || ' ' || ln,
    CASE WHEN i % 10 = 0 THEN 'Head Nurse' WHEN i % 10 IN (7, 8) THEN 'Ward Attendant' WHEN i % 10 = 9 THEN 'Technician'
         WHEN i % 20 = 5 THEN 'Housekeeping' WHEN i % 20 = 15 THEN 'Security' ELSE 'Nurse' END,
    w.department_id,
    w.ward_id,
    (ARRAY['Morning', 'Evening', 'Night'])[1 + i % 3],
    '98' || lpad((41000000 + i * 7919)::text, 8, '0'),
    CURRENT_DATE - (200 + (i * 97) % 2400)
FROM generate_series(1, 40) AS i
CROSS JOIN LATERAL (SELECT (ARRAY['Asha', 'Beena', 'Divya', 'Gowri', 'Jincy', 'Lalitha', 'Mary', 'Nisha', 'Reena', 'Sheela',
                                  'Tessy', 'Usha', 'Anil', 'Joseph', 'Manoj', 'Prakash', 'Salim', 'Vinod', 'Deepa', 'Kavya'])[1 + (i * 7) % 20] AS fn,
                           (ARRAY['Varghese', 'Pillai', 'Nair', 'Reddy', 'Kumar', 'Fernandes', 'Rao', 'Das', 'Mathew', 'Shetty',
                                  'Gupta', 'Iyer', 'Joseph', 'Menon'])[1 + (i * 5) % 14] AS ln) names
JOIN wards w ON w.ward_id = (SELECT ward_id FROM wards ORDER BY ward_id OFFSET (i % 10) LIMIT 1);

-- ------------------------------------------------------------
-- Medicines (42). A few are deliberately low, out of stock,
-- expired or expiring soon so the stock alerts have something to show.
-- ------------------------------------------------------------
INSERT INTO medicines (name, category, form, manufacturer, unit_price, stock_qty, reorder_level, expiry_date) VALUES
    ('Paracetamol 500 mg', 'Analgesic', 'Tablet', 'Micro Labs', 2.00, 1800, 300, CURRENT_DATE + 420),
    ('Paracetamol 650 mg', 'Analgesic', 'Tablet', 'Micro Labs', 2.50, 950, 200, CURRENT_DATE + 380),
    ('Paracetamol Syrup 120 mg/5 ml', 'Analgesic', 'Syrup', 'GSK', 48.00, 60, 40, CURRENT_DATE + 210),
    ('Ibuprofen 400 mg', 'NSAID', 'Tablet', 'Abbott', 3.50, 640, 150, CURRENT_DATE + 300),
    ('Naproxen 250 mg', 'NSAID', 'Tablet', 'Sun Pharma', 5.00, 220, 100, CURRENT_DATE + 260),
    ('Diclofenac Gel 1%', 'NSAID', 'Ointment', 'Novartis', 95.00, 35, 25, CURRENT_DATE + 330),
    ('Aspirin 75 mg', 'Antiplatelet', 'Tablet', 'Bayer', 1.20, 1500, 300, CURRENT_DATE + 500),
    ('Atorvastatin 20 mg', 'Statin', 'Tablet', 'Pfizer', 6.50, 820, 200, CURRENT_DATE + 450),
    ('Amlodipine 5 mg', 'Antihypertensive', 'Tablet', 'Cipla', 3.00, 1100, 250, CURRENT_DATE + 400),
    ('Propranolol 10 mg', 'Beta blocker', 'Tablet', 'Abbott', 2.20, 520, 150, CURRENT_DATE + 360),
    ('Propranolol 20 mg', 'Beta blocker', 'Tablet', 'Abbott', 3.10, 18, 80, CURRENT_DATE + 340),
    ('Metformin 500 mg', 'Antidiabetic', 'Tablet', 'USV', 2.40, 1600, 300, CURRENT_DATE + 410),
    ('Salbutamol Syrup 2 mg/5 ml', 'Bronchodilator', 'Syrup', 'Cipla', 42.00, 90, 30, CURRENT_DATE + 190),
    ('Salbutamol Inhaler 100 mcg', 'Bronchodilator', 'Inhaler', 'Cipla', 160.00, 24, 20, CURRENT_DATE + 280),
    ('Azithromycin 500 mg', 'Antibiotic', 'Tablet', 'Alembic', 22.00, 300, 80, CURRENT_DATE + 240),
    ('Amoxicillin 500 mg', 'Antibiotic', 'Capsule', 'Ranbaxy', 7.50, 480, 120, CURRENT_DATE + 230),
    ('Nitrofurantoin 100 mg', 'Antibiotic', 'Capsule', 'Sun Pharma', 9.00, 0, 60, CURRENT_DATE + 260),
    ('Doxycycline 100 mg', 'Antibiotic', 'Capsule', 'Dr. Reddy''s', 6.00, 210, 60, CURRENT_DATE + 45),
    ('Ceftriaxone 1 g', 'Antibiotic', 'Injection', 'Lupin', 68.00, 140, 40, CURRENT_DATE + 300),
    ('Cetirizine 10 mg', 'Antihistamine', 'Tablet', 'Dr. Reddy''s', 1.80, 900, 200, CURRENT_DATE + 520),
    ('Montelukast 10 mg', 'Anti-allergic', 'Tablet', 'Sun Pharma', 11.00, 260, 80, CURRENT_DATE + 310),
    ('Fluticasone Nasal Spray', 'Corticosteroid', 'Drops', 'GSK', 210.00, 28, 15, CURRENT_DATE + 200),
    ('Hydrocortisone Cream 1%', 'Corticosteroid', 'Ointment', 'Glenmark', 55.00, 44, 20, CURRENT_DATE + 290),
    ('Escitalopram 10 mg', 'Antidepressant', 'Tablet', 'Sun Pharma', 7.00, 380, 100, CURRENT_DATE + 330),
    ('Sertraline 50 mg', 'Antidepressant', 'Tablet', 'Pfizer', 8.50, 240, 80, CURRENT_DATE + 350),
    ('Melatonin 3 mg', 'Sleep aid', 'Tablet', 'Sun Pharma', 6.00, 160, 50, CURRENT_DATE + 270),
    ('Sumatriptan 50 mg', 'Antimigraine', 'Tablet', 'Cipla', 32.00, 75, 30, CURRENT_DATE + 260),
    ('Vitamin D3 60000 IU', 'Supplement', 'Capsule', 'Mankind', 28.00, 400, 100, CURRENT_DATE + 380),
    ('Vitamin B12 1500 mcg', 'Supplement', 'Tablet', 'Mankind', 9.00, 350, 100, CURRENT_DATE + 360),
    ('Folic Acid 5 mg', 'Supplement', 'Tablet', 'Zydus', 1.50, 700, 150, CURRENT_DATE + 440),
    ('Iron + Calcium', 'Supplement', 'Tablet', 'Zydus', 4.00, 520, 150, CURRENT_DATE + 30),
    ('Glucosamine 1500 mg', 'Supplement', 'Tablet', 'Healthvit', 18.00, 120, 40, CURRENT_DATE + 300),
    ('Biotin 10 mg', 'Supplement', 'Tablet', 'Healthvit', 12.00, 150, 40, CURRENT_DATE + 330),
    ('Minoxidil 5% Solution', 'Dermatological', 'Drops', 'Dr. Reddy''s', 650.00, 14, 10, CURRENT_DATE + 260),
    ('Adapalene Gel 0.1%', 'Dermatological', 'Ointment', 'Galderma', 340.00, 26, 15, CURRENT_DATE + 240),
    ('Olopatadine 0.1% Eye Drops', 'Ophthalmic', 'Drops', 'Sun Pharma', 185.00, 32, 15, CURRENT_DATE + 210),
    ('Pantoprazole 40 mg', 'Antacid', 'Tablet', 'Alkem', 5.50, 980, 200, CURRENT_DATE + 390),
    ('Ondansetron 4 mg', 'Antiemetic', 'Injection', 'Cipla', 14.00, 160, 50, CURRENT_DATE + 280),
    ('Insulin Glargine 100 IU/ml', 'Antidiabetic', 'Injection', 'Biocon', 620.00, 22, 15, CURRENT_DATE + 150),
    ('Normal Saline 500 ml', 'IV fluid', 'Injection', 'Baxter', 32.00, 450, 100, CURRENT_DATE + 600),
    ('Enoxaparin 40 mg', 'Anticoagulant', 'Injection', 'Sanofi', 380.00, 40, 20, CURRENT_DATE + 180),
    ('Oral Rehydration Salts', 'Electrolyte', 'Syrup', 'FDC', 21.00, 300, 80, CURRENT_DATE - 10);

-- ------------------------------------------------------------
-- Lab test price list
-- ------------------------------------------------------------
INSERT INTO lab_test_catalog (test_name, price) VALUES
    ('Complete Blood Count', 350), ('Lipid Profile', 650), ('HbA1c', 550), ('Fasting Blood Sugar', 120),
    ('Thyroid Profile (TSH)', 450), ('Vitamin D (25-OH)', 1400), ('Vitamin B12', 900), ('ECG', 300),
    ('2D Echo', 2200), ('Chest X-Ray', 450), ('MRI Brain', 6500), ('Urine Culture', 600), ('Serum IgE', 800),
    ('Hemoglobin', 150), ('Pelvic Ultrasound', 1500), ('Absolute Eosinophil Count', 250),
    ('Throat Swab Culture', 700), ('X-Ray Lumbar Spine', 600), ('X-Ray Knee', 500);

-- ------------------------------------------------------------
-- Structured prescription lines for recent visits (last 45 days),
-- matched from the free-text prescription. Older ones are Dispensed;
-- the last two days' lines are still Pending for the pharmacy queue.
-- ------------------------------------------------------------
CREATE TEMP TABLE rx_map (pattern TEXT, medicine TEXT, dosage TEXT, frequency TEXT, days INT, qty INT);
INSERT INTO rx_map VALUES
    ('Paracetamol 500%', 'Paracetamol 500 mg', '500 mg', 'Thrice daily', 3, 9),
    ('Paracetamol syrup%', 'Paracetamol Syrup 120 mg/5 ml', '15 mg/kg', 'Every 6 hours', 3, 1),
    ('Paracetamol 650%', 'Paracetamol 650 mg', '650 mg', 'As needed', 5, 10),
    ('%glucosamine%', 'Glucosamine 1500 mg', '1500 mg', 'Once daily', 30, 30),
    ('Aspirin%', 'Aspirin 75 mg', '75 mg', 'Once daily', 30, 30),
    ('%atorvastatin%', 'Atorvastatin 20 mg', '20 mg', 'At night', 30, 30),
    ('Amlodipine%', 'Amlodipine 5 mg', '5 mg', 'Once daily', 30, 30),
    ('Propranolol 10%', 'Propranolol 10 mg', '10 mg', 'As needed', 10, 10),
    ('%propranolol 20%', 'Propranolol 20 mg', '20 mg', 'Once daily', 30, 30),
    ('Sumatriptan%', 'Sumatriptan 50 mg', '50 mg', 'At onset', 5, 4),
    ('Metformin%', 'Metformin 500 mg', '500 mg', 'Twice daily', 30, 60),
    ('Salbutamol%', 'Salbutamol Syrup 2 mg/5 ml', '2 mg', 'Thrice daily', 5, 1),
    ('Azithromycin%', 'Azithromycin 500 mg', '500 mg', 'Once daily', 3, 3),
    ('Amoxicillin%', 'Amoxicillin 500 mg', '500 mg', 'Thrice daily', 5, 15),
    ('Nitrofurantoin%', 'Nitrofurantoin 100 mg', '100 mg', 'Twice daily', 5, 10),
    ('%doxycycline%', 'Doxycycline 100 mg', '100 mg', 'Once daily', 14, 14),
    ('Adapalene%', 'Adapalene Gel 0.1%', 'Thin layer', 'At night', 30, 1),
    ('Cetirizine%', 'Cetirizine 10 mg', '10 mg', 'At night', 7, 7),
    ('%hydrocortisone%', 'Hydrocortisone Cream 1%', 'Thin layer', 'Twice daily', 7, 1),
    ('Fluticasone%', 'Fluticasone Nasal Spray', '2 puffs', 'Twice daily', 30, 1),
    ('%montelukast%', 'Montelukast 10 mg', '10 mg', 'At night', 30, 30),
    ('Escitalopram%', 'Escitalopram 10 mg', '10 mg', 'Once daily', 30, 30),
    ('Sertraline%', 'Sertraline 50 mg', '50 mg', 'Once daily', 30, 30),
    ('Melatonin%', 'Melatonin 3 mg', '3 mg', 'At night', 14, 14),
    ('Vitamin D3%', 'Vitamin D3 60000 IU', '60000 IU', 'Once weekly', 56, 8),
    ('%vitamin B12%', 'Vitamin B12 1500 mcg', '1500 mcg', 'Once daily', 30, 30),
    ('Folic acid%', 'Folic Acid 5 mg', '5 mg', 'Once daily', 30, 30),
    ('%iron and calcium%', 'Iron + Calcium', '1 tablet', 'Once daily', 30, 30),
    ('Biotin%', 'Biotin 10 mg', '10 mg', 'Once daily', 30, 30),
    ('%minoxidil%', 'Minoxidil 5% Solution', '1 ml', 'Twice daily', 30, 1),
    ('Naproxen%', 'Naproxen 250 mg', '250 mg', 'As needed', 7, 10),
    ('Ibuprofen%', 'Ibuprofen 400 mg', '400 mg', 'Twice daily', 5, 10),
    ('%diclofenac gel%', 'Diclofenac Gel 1%', 'Apply locally', 'Thrice daily', 7, 1),
    ('Olopatadine%', 'Olopatadine 0.1% Eye Drops', '1 drop', 'Twice daily', 14, 1);

INSERT INTO prescription_items (record_id, medicine_id, dosage, frequency, duration_days, quantity, status, dispensed_by, dispensed_at)
SELECT mr.record_id, m.medicine_id, x.dosage, x.frequency, x.days, x.qty,
       CASE WHEN mr.created_at::date >= CURRENT_DATE - 1 THEN 'Pending' ELSE 'Dispensed' END,
       CASE WHEN mr.created_at::date >= CURRENT_DATE - 1 THEN NULL
            ELSE (SELECT pharmacist_id FROM pharmacists ORDER BY pharmacist_id OFFSET mr.record_id % 2 LIMIT 1) END,
       CASE WHEN mr.created_at::date >= CURRENT_DATE - 1 THEN NULL ELSE mr.created_at + INTERVAL '25 minutes' END
FROM medical_records mr
JOIN rx_map x ON mr.prescription ILIKE x.pattern
JOIN medicines m ON m.name = x.medicine
WHERE mr.created_at >= CURRENT_DATE - 45;

-- ------------------------------------------------------------
-- Past stays: up to three per bed, a month apart, so no bed is
-- double-booked and no patient is in two beds at once.
-- ------------------------------------------------------------
CREATE TEMP TABLE bed_rank AS
SELECT b.bed_id, b.ward_id, w.department_id, ROW_NUMBER() OVER (ORDER BY b.bed_id) AS rk
FROM beds b JOIN wards w ON w.ward_id = b.ward_id WHERE b.status <> 'Maintenance';

CREATE TEMP TABLE patient_rank AS
SELECT patient_id, ROW_NUMBER() OVER (ORDER BY patient_id) AS rk, COUNT(*) OVER () AS n FROM patients;

CREATE TEMP TABLE doctor_rank AS
SELECT d.doctor_id, d.department_id, ROW_NUMBER() OVER (ORDER BY d.doctor_id) AS rk, COUNT(*) OVER () AS n
FROM doctors d JOIN users u ON u.user_id = d.user_id WHERE u.is_active;

CREATE TEMP TABLE reasons (rk INT, reason TEXT, summary TEXT);
INSERT INTO reasons VALUES
    (0, 'Dengue fever with low platelets', 'Platelets recovered to 1.4 lakh. Fluids stopped. Review in OPD after 1 week.'),
    (1, 'Community-acquired pneumonia', 'Completed IV antibiotics, switched to oral. Chest clear on discharge.'),
    (2, 'Acute gastroenteritis with dehydration', 'Rehydrated, tolerating oral diet. ORS and probiotics advised.'),
    (3, 'Unstable angina, observation', 'Troponin negative x2. Started on aspirin and statin. TMT planned.'),
    (4, 'Fracture right radius, ORIF', 'Plate fixation done. Sutures dry. Removal of sutures on day 12.'),
    (5, 'Uncontrolled type 2 diabetes', 'Sugars stable on basal insulin. Diet counselling given.'),
    (6, 'Normal delivery', 'Mother and baby stable. Breastfeeding well. Postnatal review in 6 weeks.'),
    (7, 'Bronchiolitis (child)', 'Off oxygen for 24 hours. Feeding well. Nebulisation at home if needed.'),
    (8, 'Road traffic accident, head injury observation', 'CT normal. GCS 15/15 throughout. Head injury advice explained.'),
    (9, 'Urinary tract infection with fever', 'Afebrile for 48 hours. Oral antibiotics for 5 more days.');

CREATE TEMP TABLE past_stays AS
SELECT b.bed_id, b.ward_id, k,
       (CURRENT_DATE - (k * 30 + (b.rk * 7) % 9)::int)::timestamp + TIME '10:00' + (b.rk % 6) * INTERVAL '1 hour' AS admitted_at,
       2 + (b.rk + k) % 6 AS stay_days,
       (SELECT patient_id FROM patient_rank p WHERE p.rk = 1 + (b.rk + k * 23) % p.n) AS patient_id,
       COALESCE((SELECT doctor_id FROM doctor_rank d WHERE d.department_id = b.department_id ORDER BY (d.rk + b.rk) % 7, d.rk LIMIT 1),
                (SELECT doctor_id FROM doctor_rank d WHERE d.rk = 1 + (b.rk * 3) % d.n)) AS doctor_id,
       (b.rk + k) % 10 AS reason_rk
FROM bed_rank b CROSS JOIN generate_series(1, 3) AS k
WHERE b.rk <= (SELECT MAX(n) FROM patient_rank) - 2 AND (b.rk + k) % 4 <> 0;

INSERT INTO admissions (patient_id, doctor_id, bed_id, admitted_at, discharged_at, reason, status, discharge_summary)
SELECT s.patient_id, s.doctor_id, s.bed_id, s.admitted_at, s.admitted_at + s.stay_days * INTERVAL '1 day' + INTERVAL '2 hours',
       r.reason, 'Discharged', r.summary
FROM past_stays s JOIN reasons r ON r.rk = s.reason_rk
ORDER BY s.admitted_at;

-- Current in-patients: roughly 55% of beds, each a different patient
INSERT INTO admissions (patient_id, doctor_id, bed_id, admitted_at, reason)
SELECT p.patient_id,
       COALESCE((SELECT doctor_id FROM doctor_rank d WHERE d.department_id = b.department_id ORDER BY (d.rk + b.rk) % 5, d.rk LIMIT 1),
                (SELECT doctor_id FROM doctor_rank d WHERE d.rk = 1 + (b.rk * 5) % d.n)),
       b.bed_id,
       (CURRENT_DATE - ((b.rk * 3) % 7)::int)::timestamp + TIME '08:30' + (b.rk % 9) * INTERVAL '1 hour',
       r.reason
FROM (SELECT *, ROW_NUMBER() OVER (ORDER BY (rk * 37) % 101) AS pick FROM bed_rank WHERE (rk * 7) % 10 < 6) b
JOIN patient_rank p ON p.rk = 1 + (b.pick * 2 + 3) % p.n
JOIN reasons r ON r.rk = b.rk % 10
WHERE b.pick <= (SELECT MAX(n) FROM patient_rank) / 2;

-- ------------------------------------------------------------
-- Billing history
-- ------------------------------------------------------------
-- One invoice per completed OPD visit, with its consultation fee
CREATE TEMP TABLE visit_invoice AS
SELECT a.appointment_id, a.patient_id, a.doctor_id, (a.appointment_date + a.appointment_time) AS at,
       nextval('invoices_invoice_id_seq') AS invoice_id
FROM appointments a WHERE a.status = 'Completed' ORDER BY a.appointment_date, a.appointment_time;

INSERT INTO invoices (invoice_id, patient_id, created_at)
SELECT invoice_id, patient_id, at FROM visit_invoice;

INSERT INTO invoice_items (invoice_id, category, description, unit_price, created_at)
SELECT v.invoice_id, 'Consultation', 'Consultation with ' || d.full_name || ' (appointment #' || v.appointment_id || ')',
       d.consultation_fee, v.at
FROM visit_invoice v JOIN doctors d ON d.doctor_id = v.doctor_id;

-- Lab tests go on the same-day visit invoice
INSERT INTO invoice_items (invoice_id, category, description, unit_price, created_at)
SELECT DISTINCT ON (lt.lab_test_id) v.invoice_id, 'Lab', lt.test_name || ' (test #' || lt.lab_test_id || ')',
       COALESCE(c.price, 400), lt.requested_at
FROM lab_tests lt
JOIN visit_invoice v ON v.patient_id = lt.patient_id AND v.at::date = lt.requested_at::date
LEFT JOIN lab_test_catalog c ON c.test_name = lt.test_name
ORDER BY lt.lab_test_id, v.at;

-- Dispensed medicines go on the visit's invoice
INSERT INTO invoice_items (invoice_id, category, description, quantity, unit_price, created_at)
SELECT v.invoice_id, 'Pharmacy', m.name, pi.quantity, m.unit_price, pi.dispensed_at
FROM prescription_items pi
JOIN medical_records mr ON mr.record_id = pi.record_id
JOIN visit_invoice v ON v.appointment_id = mr.appointment_id
JOIN medicines m ON m.medicine_id = pi.medicine_id
WHERE pi.status = 'Dispensed';

-- One invoice per admission
INSERT INTO invoices (patient_id, admission_id, created_at)
SELECT patient_id, admission_id, admitted_at FROM admissions ORDER BY admitted_at;

-- Room charges for finished stays (current stays are billed at discharge)
INSERT INTO invoice_items (invoice_id, category, description, quantity, unit_price, created_at)
SELECT i.invoice_id, 'Room', w.name || ' stay', fn_stay_days(a.admitted_at, a.discharged_at), w.daily_rate, a.discharged_at
FROM admissions a JOIN invoices i ON i.admission_id = a.admission_id
JOIN beds b ON b.bed_id = a.bed_id JOIN wards w ON w.ward_id = b.ward_id
WHERE a.status = 'Discharged';

-- In-patient medicines, nursing and procedures
INSERT INTO invoice_items (invoice_id, category, description, quantity, unit_price, created_at)
SELECT i.invoice_id, x.category, x.description, x.qty, x.price, a.admitted_at + INTERVAL '3 hours'
FROM admissions a JOIN invoices i ON i.admission_id = a.admission_id
JOIN beds b ON b.bed_id = a.bed_id JOIN wards w ON w.ward_id = b.ward_id
CROSS JOIN LATERAL (VALUES
    ('Pharmacy', 'Normal Saline 500 ml', 2 + a.admission_id % 5, 32.00),
    ('Pharmacy', 'Ceftriaxone 1 g', 1 + a.admission_id % 4, 68.00),
    ('Pharmacy', 'Pantoprazole 40 mg', 3 + a.admission_id % 4, 5.50),
    ('Procedure', 'Nursing care', 1, 600.00)) x(category, description, qty, price)
UNION ALL
SELECT i.invoice_id, 'Procedure',
       CASE w.ward_type WHEN 'ICU' THEN 'Ventilator / monitor support' WHEN 'Maternity' THEN 'Delivery charges'
            ELSE 'Minor procedure' END,
       1, CASE w.ward_type WHEN 'ICU' THEN 6500 WHEN 'Maternity' THEN 18000 ELSE 2500 END, a.admitted_at + INTERVAL '6 hours'
FROM admissions a JOIN invoices i ON i.admission_id = a.admission_id
JOIN beds b ON b.bed_id = a.bed_id JOIN wards w ON w.ward_id = b.ward_id
WHERE w.ward_type IN ('ICU', 'Maternity') OR a.reason LIKE '%ORIF%';

-- Payments: older bills are settled, a few are left unpaid or half paid
-- so the outstanding list is realistic. Today's and yesterday's stay open.
CREATE TEMP TABLE bill_state AS
SELECT s.invoice_id, s.total, s.created_at, s.admission_id,
       CASE WHEN s.admission_id IS NOT NULL AND EXISTS (SELECT 1 FROM admissions a WHERE a.admission_id = s.admission_id AND a.status = 'Admitted')
                THEN 'deposit'
            WHEN s.created_at::date >= CURRENT_DATE - 1 THEN 'open'
            WHEN s.invoice_id % 23 = 0 THEN 'open'
            WHEN s.invoice_id % 31 = 0 THEN 'half'
            ELSE 'paid' END AS plan
FROM view_invoice_summary s WHERE s.total > 0;

INSERT INTO payments (invoice_id, amount, method, reference, received_by, paid_at)
SELECT b.invoice_id,
       CASE b.plan WHEN 'paid' THEN b.total WHEN 'half' THEN ROUND(b.total / 2, 0)
                   ELSE LEAST(b.total, 5000 + (b.invoice_id % 4) * 2500) END,
       CASE WHEN b.admission_id IS NOT NULL AND b.invoice_id % 3 = 0 THEN 'Insurance'
            ELSE (ARRAY['UPI', 'Cash', 'Card', 'UPI', 'Cash'])[1 + b.invoice_id % 5] END,
       CASE WHEN b.invoice_id % 5 IN (0, 3) THEN 'UPI-' || (40000000 + b.invoice_id * 7)::text END,
       (SELECT receptionist_id FROM receptionists ORDER BY receptionist_id OFFSET b.invoice_id % 2 LIMIT 1),
       CASE b.plan WHEN 'deposit' THEN b.created_at + INTERVAL '40 minutes' ELSE b.created_at + INTERVAL '1 hour' END
FROM bill_state b WHERE b.plan <> 'open'
ORDER BY b.created_at;

-- A small number of admission invoices also get a goodwill discount
UPDATE invoices SET discount = 500 WHERE admission_id IS NOT NULL AND invoice_id % 11 = 0 AND status = 'Unpaid';

-- ------------------------------------------------------------
-- Announcements for the new roles
-- ------------------------------------------------------------
INSERT INTO announcements (title, body, audience, is_pinned) VALUES
    ('Stock audit on Saturday', 'Count all Schedule H medicines before 6 pm. Expired stock goes to the returns shelf.', 'pharmacist', TRUE),
    ('Insurance desk timings', 'TPA approvals are handled 9 am to 7 pm. Ask families to bring the policy card at admission.', 'receptionist', TRUE);

-- Keep sequences in step after the explicit invoice ids above
SELECT setval('invoices_invoice_id_seq', (SELECT MAX(invoice_id) FROM invoices));
