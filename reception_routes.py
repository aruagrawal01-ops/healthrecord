from datetime import date

from flask import Blueprint, abort, flash, jsonify, redirect, render_template, request, session, url_for
from werkzeug.security import generate_password_hash

from auth import role_required
from db import DatabaseError, error_message, execute, query_all, query_one, today
from patient_routes import doctors_by_department

reception_bp = Blueprint("reception", __name__, url_prefix="/reception")

CHARGE_CATEGORIES = ["Procedure", "Other", "Room", "Pharmacy", "Lab", "Consultation"]
PAY_METHODS = ["Cash", "UPI", "Card", "Insurance"]


def _rid():
    return session["profile_id"]


def active_doctors():
    return query_all(
        """SELECT d.doctor_id, d.full_name, d.specialization, dep.name AS department FROM doctors d
           JOIN users u ON u.user_id = d.user_id LEFT JOIN departments dep ON dep.department_id = d.department_id
           WHERE u.is_active ORDER BY dep.name, d.full_name"""
    )


def wards_with_space():
    return query_all("SELECT * FROM view_bed_occupancy ORDER BY ward_id")


def admit(patient_id, doctor_id, ward_id, reason):
    """Shared by the front desk and doctors. Returns the new admission id or raises DatabaseError."""
    row = execute("CALL sp_admit_patient(%s, %s, %s, %s, NULL)", (patient_id, doctor_id, ward_id, reason))
    return row["p_admission_id"]


# ---------------------------------------------------------------- dashboard
@reception_bp.route("/dashboard")
@role_required("receptionist")
def dashboard():
    stats = query_one("SELECT * FROM view_hospital_stats")
    stats["opd_today"] = query_one("SELECT COUNT(*) AS n FROM appointments WHERE appointment_date = CURRENT_DATE AND status <> 'Cancelled'")["n"]
    wards = wards_with_space()
    movements = query_all(
        """SELECT * FROM (
               SELECT 'Admitted' AS kind, a.admitted_at AS at, p.full_name AS patient_name, w.name AS ward, b.bed_number, a.admission_id
               FROM admissions a JOIN patients p ON p.patient_id = a.patient_id JOIN beds b ON b.bed_id = a.bed_id JOIN wards w ON w.ward_id = b.ward_id
               WHERE a.admitted_at::date >= CURRENT_DATE - 1
               UNION ALL
               SELECT 'Discharged', a.discharged_at, p.full_name, w.name, b.bed_number, a.admission_id
               FROM admissions a JOIN patients p ON p.patient_id = a.patient_id JOIN beds b ON b.bed_id = a.bed_id JOIN wards w ON w.ward_id = b.ward_id
               WHERE a.discharged_at::date >= CURRENT_DATE - 1) m
           ORDER BY at DESC LIMIT 8"""
    )
    payments = query_all(
        """SELECT pm.*, p.full_name AS patient_name FROM payments pm JOIN invoices i ON i.invoice_id = pm.invoice_id
           JOIN patients p ON p.patient_id = i.patient_id ORDER BY pm.paid_at DESC LIMIT 6"""
    )
    collections = query_all(
        """SELECT to_char(day, 'DD Mon') AS label, COALESCE(SUM(pm.amount), 0) AS total
           FROM generate_series(CURRENT_DATE - 13, CURRENT_DATE, INTERVAL '1 day') AS day
           LEFT JOIN payments pm ON pm.paid_at::date = day::date GROUP BY day ORDER BY day"""
    )
    return render_template(
        "reception/dashboard.html", stats=stats, wards=wards, movements=movements, payments=payments,
        collections={"labels": [r["label"] for r in collections], "values": [float(r["total"]) for r in collections]},
    )


# ---------------------------------------------------------------- patients
@reception_bp.route("/patients", methods=["GET", "POST"])
@role_required("receptionist")
def patients():
    if request.method == "POST":
        f = request.form
        username, email = f["username"].strip(), f["email"].strip()
        if query_one("SELECT 1 AS x FROM users WHERE username = %s OR email = %s", (username, email)):
            flash("That username or email is already registered.", "danger")
            return redirect(url_for("reception.patients"))
        if len(f["password"]) < 6:
            flash("The password must be at least 6 characters.", "danger")
            return redirect(url_for("reception.patients"))
        user = execute(
            "INSERT INTO users (username, email, password_hash, role) VALUES (%s, %s, %s, 'patient') RETURNING user_id",
            (username, email, generate_password_hash(f["password"])),
        )
        p = execute(
            """INSERT INTO patients (user_id, full_name, dob, gender, blood_group, phone, address, emergency_contact)
               VALUES (%s, %s, %s, %s, %s, %s, %s, %s) RETURNING patient_id""",
            (user["user_id"], f["full_name"].strip(), f["dob"], f["gender"], f.get("blood_group", ""), f.get("phone", ""),
             f.get("address", ""), f.get("emergency_contact", "")),
        )
        flash(f"Registered {f['full_name'].strip()} (patient #{p['patient_id']}).", "success")
        return redirect(url_for("reception.patients", q=f["full_name"].strip()))

    q = request.args.get("q", "").strip()
    rows = query_all(
        """SELECT p.patient_id, p.full_name, p.phone, p.gender, p.blood_group, fn_patient_age(p.dob) AS age,
                  (SELECT ward || ' / ' || bed_number FROM view_current_inpatients ci WHERE ci.patient_id = p.patient_id) AS bed,
                  (SELECT COALESCE(SUM(balance), 0) FROM view_invoice_summary s WHERE s.patient_id = p.patient_id AND s.status <> 'Paid') AS due,
                  (SELECT MAX(appointment_date) FROM appointments a WHERE a.patient_id = p.patient_id AND a.status = 'Completed') AS last_visit
           FROM patients p
           WHERE %s = '' OR p.full_name ILIKE %s OR p.phone ILIKE %s OR p.patient_id::text = %s
           ORDER BY p.full_name LIMIT 200""",
        (q, f"%{q}%", f"%{q}%", q),
    )
    return render_template("reception/patients.html", patients=rows, q=q)


# ---------------------------------------------------------------- appointments (front desk booking)
@reception_bp.route("/appointments", methods=["GET", "POST"])
@role_required("receptionist")
def appointments():
    if request.method == "POST":
        f = request.form
        try:
            execute("CALL sp_book_appointment(%s, %s, %s, %s, %s)",
                    (f["patient_id"], f["doctor_id"], f["appointment_date"], f["appointment_time"], f.get("reason", "").strip()))
            flash("Appointment booked.", "success")
        except DatabaseError as e:
            flash(error_message(e), "danger")
        return redirect(url_for("reception.appointments"))

    day = request.args.get("date") or today().isoformat()
    rows = query_all(
        """SELECT a.*, p.full_name AS patient_name, p.phone, d.full_name AS doctor_name, dep.name AS department
           FROM appointments a JOIN patients p ON p.patient_id = a.patient_id JOIN doctors d ON d.doctor_id = a.doctor_id
           LEFT JOIN departments dep ON dep.department_id = d.department_id
           WHERE a.appointment_date = %s ORDER BY a.appointment_time, d.full_name""",
        (day,),
    )
    all_patients = query_all("SELECT patient_id, full_name, phone FROM patients ORDER BY full_name")
    return render_template("reception/appointments.html", rows=rows, day=day, patients=all_patients,
                           departments=doctors_by_department(), today=today().isoformat(),
                           preselect=request.args.get("patient_id", type=int))


@reception_bp.route("/api/slots")
@role_required("receptionist")
def slots():
    doctor_id = request.args.get("doctor_id", type=int)
    try:
        day = date.fromisoformat(request.args.get("date", ""))
    except ValueError:
        return jsonify({"slots": [], "closed": "Pick a valid date."})
    if day.weekday() == 6:
        return jsonify({"slots": [], "closed": "The clinic is closed on Sundays."})
    rows = query_all("SELECT slot_time, is_free FROM fn_free_slots(%s, %s)", (doctor_id, day))
    return jsonify({"slots": [{"time": r["slot_time"].strftime("%H:%M"), "free": r["is_free"]} for r in rows], "closed": None})


# ---------------------------------------------------------------- admissions and beds
@reception_bp.route("/admissions", methods=["GET", "POST"])
@role_required("receptionist")
def admissions():
    if request.method == "POST":
        f = request.form
        try:
            adm = admit(f["patient_id"], f["doctor_id"], f["ward_id"], f["reason"].strip())
            flash("Patient admitted. A bed has been assigned and an in-patient bill opened.", "success")
            return redirect(url_for("reception.admission_detail", admission_id=adm))
        except DatabaseError as e:
            flash(error_message(e), "danger")
        return redirect(url_for("reception.admissions"))

    current = query_all("SELECT * FROM view_current_inpatients ORDER BY ward_id, bed_number")
    recent = query_all(
        """SELECT a.*, p.full_name AS patient_name, w.name AS ward, b.bed_number, d.full_name AS doctor_name
           FROM admissions a JOIN patients p ON p.patient_id = a.patient_id JOIN beds b ON b.bed_id = a.bed_id
           JOIN wards w ON w.ward_id = b.ward_id JOIN doctors d ON d.doctor_id = a.doctor_id
           WHERE a.status = 'Discharged' ORDER BY a.discharged_at DESC LIMIT 25"""
    )
    candidates = query_all(
        """SELECT patient_id, full_name, phone FROM patients p
           WHERE NOT EXISTS (SELECT 1 FROM admissions a WHERE a.patient_id = p.patient_id AND a.status = 'Admitted')
           ORDER BY full_name"""
    )
    return render_template("reception/admissions.html", current=current, recent=recent, candidates=candidates,
                           doctors=active_doctors(), wards=wards_with_space(), preselect=request.args.get("patient_id", type=int))


def admission_context(admission_id):
    adm = query_one(
        """SELECT a.*, p.full_name AS patient_name, fn_patient_age(p.dob) AS age, p.gender, p.blood_group, p.phone,
                  p.emergency_contact, d.full_name AS doctor_name, w.ward_id, w.name AS ward, w.ward_type, w.daily_rate,
                  b.bed_number, fn_stay_days(a.admitted_at, COALESCE(a.discharged_at, LOCALTIMESTAMP)) AS days
           FROM admissions a JOIN patients p ON p.patient_id = a.patient_id JOIN doctors d ON d.doctor_id = a.doctor_id
           JOIN beds b ON b.bed_id = a.bed_id JOIN wards w ON w.ward_id = b.ward_id
           WHERE a.admission_id = %s""",
        (admission_id,),
    )
    if adm is None:
        abort(404)
    bill = query_one("SELECT * FROM view_invoice_summary WHERE admission_id = %s", (admission_id,))
    free_beds = query_all(
        """SELECT b.bed_id, b.bed_number, w.name AS ward, w.daily_rate FROM beds b JOIN wards w ON w.ward_id = b.ward_id
           WHERE b.status = 'Available' ORDER BY w.ward_id, b.bed_number"""
    )
    return adm, bill, free_beds


@reception_bp.route("/admissions/<int:admission_id>")
@role_required("receptionist")
def admission_detail(admission_id):
    adm, bill, free_beds = admission_context(admission_id)
    return render_template("reception/admission_detail.html", adm=adm, bill=bill, free_beds=free_beds)


@reception_bp.route("/admissions/<int:admission_id>/transfer", methods=["POST"])
@role_required("receptionist")
def transfer(admission_id):
    try:
        execute("CALL sp_transfer_bed(%s, %s)", (admission_id, request.form["bed_id"]))
        flash("Patient moved to the new bed.", "success")
    except DatabaseError as e:
        flash(error_message(e), "danger")
    return redirect(url_for("reception.admission_detail", admission_id=admission_id))


@reception_bp.route("/admissions/<int:admission_id>/discharge", methods=["POST"])
@role_required("receptionist")
def discharge(admission_id):
    try:
        execute("CALL sp_discharge_patient(%s, %s)", (admission_id, request.form.get("summary", "")))
        flash("Patient discharged. Room charges were added to the bill and the bed is free again.", "success")
    except DatabaseError as e:
        flash(error_message(e), "danger")
    return redirect(url_for("reception.admission_detail", admission_id=admission_id))


@reception_bp.route("/beds")
@role_required("receptionist")
def beds():
    wards = wards_with_space()
    bed_rows = query_all(
        """SELECT b.*, ci.patient_name, ci.admission_id, ci.days_in, ci.doctor_name FROM beds b
           LEFT JOIN view_current_inpatients ci ON ci.bed_id = b.bed_id ORDER BY b.ward_id, b.bed_number"""
    )
    by_ward = {}
    for b in bed_rows:
        by_ward.setdefault(b["ward_id"], []).append(b)
    return render_template("reception/beds.html", wards=wards, by_ward=by_ward)


# ---------------------------------------------------------------- billing
@reception_bp.route("/billing")
@role_required("receptionist")
def billing():
    status = request.args.get("status", "open")
    q = request.args.get("q", "").strip()
    where, params = [], []
    if status == "open":
        where.append("s.status <> 'Paid'")
    elif status in ("Unpaid", "Partially Paid", "Paid"):
        where.append("s.status = %s")
        params.append(status)
    if q:
        where.append("(s.patient_name ILIKE %s OR s.invoice_id::text = %s)")
        params += [f"%{q}%", q]
    rows = query_all(
        f"""SELECT s.*, CASE WHEN s.admission_id IS NULL THEN 'OPD' ELSE 'IPD' END AS kind FROM view_invoice_summary s
            {'WHERE ' + ' AND '.join(where) if where else ''} ORDER BY s.created_at DESC LIMIT 300""",
        tuple(params),
    )
    totals = query_one(
        """SELECT COALESCE(SUM(balance) FILTER (WHERE status <> 'Paid'), 0) AS outstanding,
                  COUNT(*) FILTER (WHERE status <> 'Paid') AS open_bills FROM view_invoice_summary"""
    )
    return render_template("reception/billing.html", rows=rows, status=status, q=q, totals=totals,
                           patients=query_all("SELECT patient_id, full_name FROM patients ORDER BY full_name"))


@reception_bp.route("/billing/new", methods=["POST"])
@role_required("receptionist")
def new_invoice():
    """Open a bill for a walk-in charge; reuses the patient's current bill when there is one."""
    row = execute("SELECT fn_current_invoice(%s) AS id", (request.form["patient_id"],))
    return redirect(url_for("reception.invoice", invoice_id=row["id"]))


def invoice_context(invoice_id):
    inv = query_one("SELECT * FROM view_invoice_summary WHERE invoice_id = %s", (invoice_id,))
    if inv is None:
        abort(404)
    patient = query_one("SELECT *, fn_patient_age(dob) AS age FROM patients WHERE patient_id = %s", (inv["patient_id"],))
    items = query_all("SELECT *, quantity * unit_price AS amount FROM invoice_items WHERE invoice_id = %s ORDER BY created_at, item_id", (invoice_id,))
    pays = query_all(
        """SELECT pm.*, r.full_name AS received_by_name FROM payments pm LEFT JOIN receptionists r ON r.receptionist_id = pm.received_by
           WHERE pm.invoice_id = %s ORDER BY pm.paid_at""",
        (invoice_id,),
    )
    adm = None
    if inv["admission_id"]:
        adm = query_one(
            """SELECT a.*, w.name AS ward, b.bed_number FROM admissions a JOIN beds b ON b.bed_id = a.bed_id
               JOIN wards w ON w.ward_id = b.ward_id WHERE a.admission_id = %s""",
            (inv["admission_id"],),
        )
    by_cat = {}
    for it in items:
        by_cat[it["category"]] = by_cat.get(it["category"], 0) + float(it["amount"])
    return {"inv": inv, "patient": patient, "items": items, "payments": pays, "adm": adm, "by_cat": by_cat}


@reception_bp.route("/billing/<int:invoice_id>")
@role_required("receptionist")
def invoice(invoice_id):
    return render_template("reception/invoice.html", **invoice_context(invoice_id), categories=CHARGE_CATEGORIES, methods=PAY_METHODS)


@reception_bp.route("/billing/<int:invoice_id>/print")
@role_required("receptionist")
def invoice_print(invoice_id):
    return render_template("billing_print.html", **invoice_context(invoice_id))


@reception_bp.route("/billing/<int:invoice_id>/charge", methods=["POST"])
@role_required("receptionist")
def add_charge(invoice_id):
    f = request.form
    try:
        execute(
            "INSERT INTO invoice_items (invoice_id, category, description, quantity, unit_price) VALUES (%s, %s, %s, %s, %s)",
            (invoice_id, f["category"], f["description"].strip(), f.get("quantity") or 1, f["unit_price"]),
        )
        flash("Charge added.", "success")
    except DatabaseError as e:
        flash(error_message(e), "danger")
    return redirect(url_for("reception.invoice", invoice_id=invoice_id))


@reception_bp.route("/billing/<int:invoice_id>/discount", methods=["POST"])
@role_required("receptionist")
def set_discount(invoice_id):
    try:
        execute("UPDATE invoices SET discount = %s WHERE invoice_id = %s", (request.form.get("discount") or 0, invoice_id))
        execute("SELECT fn_refresh_invoice_status(%s)", (invoice_id,))
        flash("Discount updated.", "success")
    except DatabaseError as e:
        flash(error_message(e), "danger")
    return redirect(url_for("reception.invoice", invoice_id=invoice_id))


@reception_bp.route("/billing/<int:invoice_id>/pay", methods=["POST"])
@role_required("receptionist")
def pay(invoice_id):
    f = request.form
    try:
        execute("CALL sp_record_payment(%s, %s, %s, %s, %s)",
                (invoice_id, f["amount"], f["method"], f.get("reference", "").strip(), _rid()))
        flash("Payment recorded.", "success")
    except DatabaseError as e:
        flash(error_message(e), "danger")
    return redirect(url_for("reception.invoice", invoice_id=invoice_id))
