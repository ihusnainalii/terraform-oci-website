"""Email-subscription API: POST /api/subscribe {"email": "..."} -> MySQL site.subscribers.

Runs behind nginx (which rate-limits and caps body size) on 127.0.0.1:8080.
Config comes from the environment: DB_HOST, DB_USER, and the password as either
DB_SECRET_ID (an OCI Vault secret, read once at start as this VM's instance principal) or DB_PASSWORD (local runs).
"""
import base64
import json
import os
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EMAIL_RE = re.compile(r"^[A-Za-z0-9._%+-]+@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*\.[A-Za-z]{2,}$")
MAX_BODY = 1024
OK = "Thanks! You're on the list."


def normalize(email):
    """Return the cleaned email, or None if it isn't a valid address."""
    if not isinstance(email, str):
        return None
    email = email.strip().lower()
    local, _, domain = email.partition("@")
    if not (3 <= len(email) <= 254 and len(local) <= 64 and ".." not in email):
        return None
    if local.startswith(".") or local.endswith("."):
        return None
    return email if EMAIL_RE.match(email) else None


def vault_secret(secret_id):
    import oci  # only needed on the VMs
    signer = oci.auth.signers.InstancePrincipalsSecurityTokenSigner()
    client = oci.secrets.SecretsClient(config={"region": os.environ["OCI_REGION"]}, signer=signer)
    content = client.get_secret_bundle(secret_id).data.secret_bundle_content.content
    return base64.b64decode(content).decode()


PASSWORD = None


def db(database=None):
    import pymysql  # imported here so normalize() can be tested without the driver
    return pymysql.connect(host=os.environ["DB_HOST"], user=os.environ.get("DB_USER", "admin"),
                           password=PASSWORD, database=database,
                           autocommit=True, connect_timeout=5)


def init_schema():
    conn = db()
    with conn.cursor() as cur:
        cur.execute("CREATE DATABASE IF NOT EXISTS site")
        cur.execute("""CREATE TABLE IF NOT EXISTS site.subscribers (
            id BIGINT AUTO_INCREMENT PRIMARY KEY,
            email VARCHAR(254) NOT NULL UNIQUE,
            created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP)""")
    conn.close()


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, message):
        body = json.dumps({"message": message}).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.path != "/api/subscribe":
            return self.reply(404, "Not found.")
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            return self.reply(400, "Invalid request.")
        if length <= 0 or length > MAX_BODY:
            return self.reply(413 if length > MAX_BODY else 400, "Invalid request.")
        try:
            data = json.loads(self.rfile.read(length))
        except ValueError:
            return self.reply(400, "Invalid request.")
        if not isinstance(data, dict):
            return self.reply(400, "Invalid request.")
        if data.get("website"):  # honeypot field: humans never fill it, bots do
            return self.reply(200, OK)
        email = normalize(data.get("email"))
        if email is None:
            return self.reply(422, "Please enter a valid email address.")
        try:
            conn = db("site")
            with conn.cursor() as cur:
                cur.execute("INSERT IGNORE INTO subscribers (email) VALUES (%s)", (email,))
            conn.close()
        except Exception:  # driver errors: never leak details to the client
            self.log_error("database error while saving subscription")
            return self.reply(503, "We couldn't save that right now. Please try again in a minute.")
        return self.reply(200, OK)

    def do_GET(self):
        self.reply(405, "Use POST.")


if __name__ == "__main__":
    PASSWORD = os.environ.get("DB_PASSWORD") or vault_secret(os.environ["DB_SECRET_ID"])
    init_schema()  # fails (and systemd retries) until the DB is reachable
    ThreadingHTTPServer(("127.0.0.1", 8080), Handler).serve_forever()
