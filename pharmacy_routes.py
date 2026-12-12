from flask import Blueprint, flash, redirect, render_template, request, session, url_for

from auth import role_required
from db import DatabaseError, error_message, execute, get_db, query_all, query_one

pharmacy_bp = Blueprint("pharmacy", __name__, url_prefix="/pharmacy")

FORMS = ["Tablet", "Capsule", "Syrup", "Injection", "Ointment", "Drops", "Inhaler"]


def _phid():
    return session["profile_id"]


@pharmacy_bp.route("/dashboard")
@role_required("pharmacist")
def dashboard():
    stats = query_one(
        """SELECT
               (SELECT COUNT(*) FROM prescription_items WHERE status = 'Pending') AS pending,
               (SELECT COUNT(DISTINCT record_id) FROM prescription_items WHERE status = 'Pending') AS pending_patients,
               (SELECT COUNT(*) FROM prescription_items WHERE status = 'Dispensed' AND dispensed_at::date = CURRENT_DATE) AS today,
               (SELECT COUNT(*) FROM view_stock_alerts) AS alerts,
               (SELECT COALESCE(SUM(stock_qty * unit_price), 0) FROM medicines WHERE expiry_date > CURRENT_DATE) AS stock_value,
               (SELECT COUNT(*) FROM medicines) AS medicines"""
    )
    daily = query_all(
        """SELECT to_char(day, 'DD Mon') AS label, COUNT(pi.item_id) AS n,
                  COALESCE(SUM(pi.quantity * m.unit_price), 0) AS value
           FROM generate_series(CURRENT_DATE - 13, CURRENT_DATE, INTERVAL '1 day') AS day
           LEFT JOIN prescription_items pi ON pi.dispensed_at::date = day::date
           LEFT JOIN medicines m ON m.medicine_id = pi.medicine_id
           GROUP BY day ORDER BY day"""
    )
    top = query_all(
        """SELECT m.name, SUM(pi.quantity) AS units FROM prescription_items pi JOIN medicines m ON m.medicine_id = pi.medicine_id
           WHERE pi.status = 'Dispensed' AND pi.dispensed_at > CURRENT_DATE - 30
           GROUP BY m.name ORDER BY units DESC LIMIT 7"""
    )
    alerts = query_all("SELECT * FROM view_stock_alerts ORDER BY expiry_date <= CURRENT_DATE DESC, stock_qty ASC LIMIT 6")
    queue = query_all(
        """SELECT record_id, patient_name, doctor_name, MIN(prescribed_at) AS prescribed_at, COUNT(*) AS lines,
                  BOOL_AND(can_dispense) AS ready
           FROM view_pharmacy_queue GROUP BY record_id, patient_name, doctor_name ORDER BY MIN(prescribed_at) LIMIT 6"""
    )
    return render_template(
        "pharmacy/dashboard.html", stats=stats, alerts=alerts, queue=queue,
        daily={"labels": [r["label"] for r in daily], "n": [r["n"] for r in daily], "value": [float(r["value"]) for r in daily]},
        top={"labels": [r["name"] for r in top], "values": [r["units"] for r in top]},
    )


@pharmacy_bp.route("/queue")
@role_required("pharmacist")
def queue():
    rows = query_all("SELECT * FROM view_pharmacy_queue ORDER BY prescribed_at, record_id, item_id")
    groups = {}
    for r in rows:
        groups.setdefault(r["record_id"], {"record_id": r["record_id"], "patient_name": r["patient_name"], "doctor_name": r["doctor_name"],
                                           "prescribed_at": r["prescribed_at"], "lines": []})["lines"].append(r)
    return render_template("pharmacy/queue.html", groups=list(groups.values()), total=len(rows))


@pharmacy_bp.route("/dispense/<int:item_id>", methods=["POST"])
@role_required("pharmacist")
def dispense(item_id):
    try:
        execute("CALL sp_dispense_item(%s, %s)", (item_id, _phid()))
        flash("Dispensed and added to the patient's bill.", "success")
    except DatabaseError as e:
        flash(error_message(e), "danger")
    return redirect(request.form.get("back") or url_for("pharmacy.queue"))


@pharmacy_bp.route("/dispense-record/<int:record_id>", methods=["POST"])
@role_required("pharmacist")
def dispense_record(record_id):
    """Dispense every pending line of one prescription in a single transaction: all lines or none."""
    items = query_all("SELECT item_id FROM prescription_items WHERE record_id = %s AND status = 'Pending' ORDER BY item_id", (record_id,))
    conn = get_db()
    cur = conn.cursor()
    try:
        for it in items:
            cur.execute("CALL sp_dispense_item(%s, %s)", (it["item_id"], _phid()))
        conn.commit()
        flash(f"Dispensed {len(items)} item{'s' if len(items) != 1 else ''}.", "success")
    except DatabaseError as e:
        conn.rollback()
        flash(error_message(e) + " Nothing from this prescription was dispensed.", "danger")
    finally:
        cur.close()
    return redirect(url_for("pharmacy.queue"))


@pharmacy_bp.route("/cancel/<int:item_id>", methods=["POST"])
@role_required("pharmacist")
def cancel(item_id):
    execute("UPDATE prescription_items SET status = 'Cancelled' WHERE item_id = %s AND status = 'Pending'", (item_id,))
    flash("Prescription line cancelled.", "info")
    return redirect(url_for("pharmacy.queue"))


@pharmacy_bp.route("/inventory", methods=["GET", "POST"])
@role_required("pharmacist")
def inventory():
    if request.method == "POST":
        f = request.form
        try:
            execute(
                """INSERT INTO medicines (name, category, form, manufacturer, unit_price, stock_qty, reorder_level, expiry_date)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s)""",
                (f["name"].strip(), f["category"].strip(), f["form"], f.get("manufacturer", "").strip() or None,
                 f["unit_price"], f["stock_qty"], f["reorder_level"], f["expiry_date"]),
            )
            flash("Medicine added to the formulary.", "success")
        except DatabaseError as e:
            msg = error_message(e)
            flash("A medicine with that name already exists." if "unique" in msg.lower() else msg, "danger")
        return redirect(url_for("pharmacy.inventory"))

    medicines = query_all(
        """SELECT m.*, a.alert,
                  (SELECT COALESCE(SUM(quantity), 0) FROM prescription_items pi
                   WHERE pi.medicine_id = m.medicine_id AND pi.status = 'Dispensed' AND pi.dispensed_at > CURRENT_DATE - 30) AS used_30
           FROM medicines m LEFT JOIN view_stock_alerts a ON a.medicine_id = m.medicine_id ORDER BY m.name"""
    )
    categories = sorted({m["category"] for m in medicines})
    return render_template("pharmacy/inventory.html", medicines=medicines, categories=categories, forms=FORMS)


@pharmacy_bp.route("/inventory/<int:medicine_id>/restock", methods=["POST"])
@role_required("pharmacist")
def restock(medicine_id):
    qty = request.form.get("quantity", type=int)
    if not qty or qty <= 0:
        flash("Enter how many units arrived.", "danger")
        return redirect(url_for("pharmacy.inventory"))
    expiry = request.form.get("expiry_date") or None
    execute(
        """UPDATE medicines SET stock_qty = stock_qty + %s, expiry_date = COALESCE(%s, expiry_date),
                  unit_price = COALESCE(%s, unit_price) WHERE medicine_id = %s""",
        (qty, expiry, request.form.get("unit_price") or None, medicine_id),
    )
    flash("Stock updated.", "success")
    return redirect(url_for("pharmacy.inventory"))


@pharmacy_bp.route("/history")
@role_required("pharmacist")
def history():
    rows = query_all(
        """SELECT pi.*, m.name AS medicine, m.unit_price, p.full_name AS patient_name, d.full_name AS doctor_name,
                  ph.full_name AS pharmacist_name
           FROM prescription_items pi
           JOIN medicines m ON m.medicine_id = pi.medicine_id
           JOIN medical_records mr ON mr.record_id = pi.record_id
           JOIN patients p ON p.patient_id = mr.patient_id
           JOIN doctors d ON d.doctor_id = mr.doctor_id
           LEFT JOIN pharmacists ph ON ph.pharmacist_id = pi.dispensed_by
           WHERE pi.status = 'Dispensed' ORDER BY pi.dispensed_at DESC LIMIT 400"""
    )
    return render_template("pharmacy/history.html", rows=rows)
