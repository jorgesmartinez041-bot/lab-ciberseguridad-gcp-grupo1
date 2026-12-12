import json
import logging
import uuid
from datetime import datetime, timezone

import pymysql
from flask import Flask, request, render_template_string
from google import genai
from google.cloud import pubsub_v1

logging.basicConfig(filename="/var/log/webapp.log", level=logging.INFO,
                    format="%(asctime)s %(levelname)s %(message)s")
app = Flask(__name__)

PROJECT_ID = "lab03uao"
DB = dict(host="10.10.1.2", user="appuser", password="ClaveLab2026",
          database="appdb", connect_timeout=5)
CACHE_PATH = "/opt/app/resumen_ia.json"

PUBLISHER = pubsub_v1.PublisherClient()
TOPIC_PATH = PUBLISHER.topic_path(PROJECT_ID, "login-events")

def publicar_evento(usuario, ip, resultado):
    evento = {
        "id_evento": str(uuid.uuid4()),
        "event_time": datetime.now(timezone.utc).isoformat(),
        "usuario": usuario,
        "ip_origen": ip or "desconocida",
        "resultado": resultado,
    }
    try:
        PUBLISHER.publish(TOPIC_PATH, json.dumps(evento).encode("utf-8"))
    except Exception as e:
        logging.error("PUBSUB_ERROR %s", e)

LOGIN_PAGE = """
<html><head><meta charset="utf-8"><title>Portal Lab</title>
<style>
  body{font-family:'Segoe UI',sans-serif;max-width:380px;margin:80px auto;color:#262626}
  input{width:100%;padding:8px;margin:6px 0;border:1px solid #B7CFE0;border-radius:6px;box-sizing:border-box}
  button{background:#1F4E79;color:#fff;border:0;padding:10px 16px;border-radius:6px;cursor:pointer;width:100%}
  a{color:#2E75B6;text-decoration:none;font-size:14px}
  h2{color:#1F4E79}
</style></head>
<body>
  <h2>Portal del Laboratorio</h2>
  <form method="post">
    <input name="usuario" placeholder="Usuario">
    <input name="clave" type="password" placeholder="Clave">
    <button type="submit">Ingresar</button>
  </form>
  <p><b>{{ msg }}</b></p>
  <p><a href="/resumen-ia">Ver Asistente de Seguridad IA &rarr;</a></p>
</body></html>
"""

IA_PAGE = """
<html><head><meta charset="utf-8"><title>Asistente de Seguridad IA</title>
<style>
  body{font-family:'Segoe UI',sans-serif;max-width:640px;margin:50px auto;color:#262626;padding:0 20px}
  h2{color:#1F4E79}
  .card{border:1px solid #E0E0E0;border-radius:10px;padding:22px;box-shadow:0 2px 8px rgba(0,0,0,0.06);margin-top:16px}
  .badge{display:inline-block;padding:4px 14px;border-radius:20px;font-weight:bold;font-size:13px;color:#fff}
  .bajo{background:#38761D} .medio{background:#B45F06} .alto{background:#A61C00}
  .meta{color:#888;font-size:12px;margin-top:14px}
  .ips{font-family:monospace;background:#F4F9FD;padding:8px;border-radius:6px;display:inline-block;margin-top:6px}
  form{margin-top:18px} button{background:#2E75B6;color:#fff;border:0;padding:8px 16px;border-radius:6px;cursor:pointer}
  a{color:#2E75B6;font-size:13px}
</style></head>
<body>
  <h2>Asistente de Seguridad IA</h2>
  <p style="color:#666">Generado por Vertex AI (Gemini) a partir de /var/log/webapp.log</p>
  <div class="card">
    <span class="badge {{ severidad_clase }}">Severidad: {{ severidad }}</span>
    <p><b>Resumen:</b> {{ resumen }}</p>
    <p><b>Recomendación:</b> {{ recomendacion }}</p>
    <p><b>IPs / usuarios involucrados:</b><br><span class="ips">{{ ips }}</span></p>
    <p class="meta">Último análisis: {{ fecha }}</p>
  </div>
  <form method="post" action="/resumen-ia/actualizar">
    <button type="submit">Actualizar ahora</button>
  </form>
  <p><a href="/">&larr; Volver al login</a></p>
</body></html>
"""

def analizar_log():
    with open("/var/log/webapp.log") as f:
        texto_log = "".join(f.readlines()[-40:])
    client = genai.Client(vertexai=True, project=PROJECT_ID, location="us-central1")
    prompt = (
        "Eres un analista de ciberseguridad. Lee este log de un servidor web y responde "
        "UNICAMENTE con un JSON valido, sin texto adicional, con esta forma exacta: "
        '{"severidad": "bajo|medio|alto", "resumen": "...", "recomendacion": "...", '
        '"ips": "lista separada por comas o \'ninguna\'"}'
        f"\n\nLOG:\n{texto_log}"
    )
    resp = client.models.generate_content(model="gemini-2.0-flash-001", contents=prompt)
    texto = resp.text.strip().strip("`").replace("json\n", "", 1)
    data = json.loads(texto)
    data["fecha"] = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    with open(CACHE_PATH, "w") as f:
        json.dump(data, f)
    return data

@app.route("/", methods=["GET", "POST"])
def login():
    msg = ""
    if request.method == "POST":
        u = request.form.get("usuario", "")
        p = request.form.get("clave", "")
        try:
            con = pymysql.connect(**DB)
            with con.cursor() as cur:
                cur.execute("SELECT id FROM users WHERE username=%s AND password_hash=SHA2(%s,256)", (u, p))
                row = cur.fetchone()
            con.close()
            if row:
                msg = "Acceso concedido"
                logging.info("LOGIN_OK usuario=%s ip=%s", u, request.remote_addr)
                publicar_evento(u, request.remote_addr, "exitoso")
            else:
                msg = "Credenciales invalidas"
                logging.warning("LOGIN_FAIL usuario=%s ip=%s", u, request.remote_addr)
                publicar_evento(u, request.remote_addr, "fallido")
        except Exception as e:
            msg = "Error de conexion con la base de datos"
            logging.error("DB_ERROR %s", e)
    return render_template_string(LOGIN_PAGE, msg=msg)

@app.route("/resumen-ia")
def resumen_ia():
    try:
        with open(CACHE_PATH) as f:
            data = json.load(f)
    except Exception:
        data = analizar_log()
    return render_template_string(IA_PAGE, severidad=data["severidad"].capitalize(),
                                   severidad_clase=data["severidad"].lower(),
                                   resumen=data["resumen"], recomendacion=data["recomendacion"],
                                   ips=data["ips"], fecha=data["fecha"])

@app.route("/resumen-ia/actualizar", methods=["POST"])
def actualizar():
    analizar_log()
    return resumen_ia()

@app.route("/salud")
def salud():
    return "OK"

if __name__ == "__main__":
    app.run(host="0.0.0.0", port=80)
