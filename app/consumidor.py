import json
from collections import defaultdict
from datetime import datetime, timezone
from google.cloud import pubsub_v1, bigquery

PROJECT_ID = "lab03uao"
SUBSCRIPTION = f"projects/{PROJECT_ID}/subscriptions/login-events-sub"
TABLA = f"{PROJECT_ID}.seguridad_lab.eventos_login"
UMBRAL_FUERZA_BRUTA = 3

def main():
    subscriber = pubsub_v1.SubscriberClient()
    bq = bigquery.Client()
    respuesta = subscriber.pull(request={"subscription": SUBSCRIPTION, "max_messages": 200}, timeout=20)
    if not respuesta.received_messages:
        print("Sin mensajes nuevos")
        return

    fallos_por_ip = defaultdict(int)
    eventos, ack_ids = [], []
    for msg in respuesta.received_messages:
        data = json.loads(msg.message.data.decode("utf-8"))
        if data["resultado"] == "fallido":
            fallos_por_ip[data["ip_origen"]] += 1
        eventos.append(data)
        ack_ids.append(msg.ack_id)

    filas = []
    for e in eventos:
        clasificacion = "normal"
        if e["resultado"] == "fallido" and fallos_por_ip[e["ip_origen"]] >= UMBRAL_FUERZA_BRUTA:
            clasificacion = "sospechoso_fuerza_bruta"
        filas.append({
            "id_evento": e["id_evento"], "event_time": e["event_time"],
            "ingestado_en": datetime.now(timezone.utc).isoformat(),
            "usuario": e["usuario"], "ip_origen": e["ip_origen"],
            "resultado": e["resultado"], "clasificacion": clasificacion,
        })

    errores = bq.insert_rows_json(TABLA, filas)
    if errores:
        print("Errores insertando en BigQuery:", errores)
    else:
        subscriber.acknowledge(request={"subscription": SUBSCRIPTION, "ack_ids": ack_ids})
        print(f"{len(filas)} eventos insertados en BigQuery")

if __name__ == "__main__":
    main()
