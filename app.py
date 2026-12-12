from flask import Flask, render_template, session

import db
from admin_routes import admin_bp
from auth import auth_bp
from config import Config
from doctor_routes import doctor_bp
from lab_routes import lab_bp
from patient_routes import patient_bp
from pharmacy_routes import pharmacy_bp
from reception_routes import reception_bp


def create_app():
    app = Flask(__name__)
    app.config.from_object(Config)

    db.init_app(app)

    app.register_blueprint(auth_bp)
    app.register_blueprint(patient_bp)
    app.register_blueprint(doctor_bp)
    app.register_blueprint(lab_bp)
    app.register_blueprint(admin_bp)
    app.register_blueprint(pharmacy_bp)
    app.register_blueprint(reception_bp)

    @app.context_processor
    def inject_session():
        role = session.get("role")
        ctx = {"current_role": role, "current_name": session.get("full_name"), "notices": [], "nav_counts": {}}
        if role:
            ctx["notices"] = db.query_all(
                """SELECT title, body, is_pinned FROM announcements
                   WHERE audience IN ('all', %s) ORDER BY is_pinned DESC, created_at DESC LIMIT 5""",
                (role,),
            )
            if role == "lab_assistant":
                ctx["nav_counts"]["pending_tests"] = db.query_one("SELECT COUNT(*) AS n FROM lab_tests WHERE status = 'Pending'")["n"]
            elif role == "doctor":
                ctx["nav_counts"]["today"] = db.query_one(
                    "SELECT fn_doctor_load(%s, CURRENT_DATE) AS n", (session["profile_id"],)
                )["n"]
                ctx["nav_counts"]["inpatients"] = db.query_one(
                    "SELECT COUNT(*) AS n FROM admissions WHERE doctor_id = %s AND status = 'Admitted'", (session["profile_id"],)
                )["n"]
            elif role == "pharmacist":
                ctx["nav_counts"]["pending_rx"] = db.query_one("SELECT COUNT(*) AS n FROM prescription_items WHERE status = 'Pending'")["n"]
                ctx["nav_counts"]["stock_alerts"] = db.query_one("SELECT COUNT(*) AS n FROM view_stock_alerts")["n"]
            elif role == "receptionist":
                ctx["nav_counts"]["unpaid"] = db.query_one("SELECT COUNT(*) AS n FROM invoices WHERE status <> 'Paid'")["n"]
        return ctx

    @app.template_filter("inr")
    def inr(value):
        """Indian-style money: 1234567.5 -> Rs 12,34,567.50"""
        value = float(value or 0)
        whole, frac = f"{abs(value):.2f}".split(".")
        if len(whole) > 3:
            head, tail = whole[:-3], whole[-3:]
            head = ",".join([head[max(i - 2, 0):i] for i in range(len(head), 0, -2)][::-1])
            whole = head + "," + tail
        return ("-" if value < 0 else "") + "\u20b9" + whole + "." + frac

    @app.errorhandler(404)
    def not_found(e):
        return render_template("errors/404.html"), 404

    @app.errorhandler(403)
    def forbidden(e):
        return render_template("errors/403.html"), 403

    return app


app = create_app()

if __name__ == "__main__":
    app.run(debug=True, port=5000)
