terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# ---------- RED ----------
resource "google_compute_network" "vpc" {
  name                    = "vpc-lab-ciber"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "subred" {
  name          = "subred-lab-ciber"
  ip_cidr_range = "10.10.1.0/24"
  region        = var.region
  network       = google_compute_network.vpc.id
}

# ---------- FIREWALL ----------
# Internet -> web: solo puerto 80
resource "google_compute_firewall" "fw_http_web" {
  name          = "fw-http-a-web"
  network       = google_compute_network.vpc.name
  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["web"]
  allow {
    protocol = "tcp"
    ports    = ["80"]
  }
}

# Web -> BD: solo puerto 3306 y solo desde las maquinas con etiqueta "web"
resource "google_compute_firewall" "fw_web_a_db" {
  name        = "fw-web-a-db"
  network     = google_compute_network.vpc.name
  source_tags = ["web"]
  target_tags = ["db"]
  allow {
    protocol = "tcp"
    ports    = ["3306"]
  }
}

# SSH solo a traves del tunel seguro de Google (IAP)
resource "google_compute_firewall" "fw_ssh_iap" {
  name          = "fw-ssh-iap"
  network       = google_compute_network.vpc.name
  source_ranges = ["35.235.240.0/20"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# Ping interno entre las maquinas (para que el escaneo del atacante vea los equipos)
resource "google_compute_firewall" "fw_icmp_interno" {
  name          = "fw-icmp-interno"
  network       = google_compute_network.vpc.name
  source_ranges = ["10.10.1.0/24"]
  allow {
    protocol = "icmp"
  }
}

# ---------- SCRIPT COMUN: agente de monitoreo ----------
locals {
  ops_agent = <<-EOT
    curl -sSO https://dl.google.com/cloudagents/add-google-cloud-ops-agent-repo.sh
    bash add-google-cloud-ops-agent-repo.sh --also-install
  EOT
}

# ---------- VM BASE DE DATOS ----------
resource "google_compute_instance" "vm_db" {
  name         = "vm-db"
  machine_type = "e2-micro"
  zone         = var.zone
  tags         = ["db"]

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subred.id
    access_config {}
  }

  service_account {
    scopes = ["cloud-platform"]
  }

  metadata_startup_script = <<-EOT
    #!/bin/bash
    apt-get update
    apt-get install -y mariadb-server
    sed -i 's/^bind-address.*/bind-address = 0.0.0.0/' /etc/mysql/mariadb.conf.d/50-server.cnf
    systemctl restart mariadb
    mysql <<'SQL'
    CREATE DATABASE IF NOT EXISTS appdb;
    CREATE USER IF NOT EXISTS 'appuser'@'10.10.1.%' IDENTIFIED BY '${var.db_password}';
    GRANT ALL PRIVILEGES ON appdb.* TO 'appuser'@'10.10.1.%';
    USE appdb;
    CREATE TABLE IF NOT EXISTS users (
      id INT AUTO_INCREMENT PRIMARY KEY,
      username VARCHAR(50) UNIQUE,
      password_hash CHAR(64)
    );
    INSERT IGNORE INTO users (username, password_hash) VALUES
      ('admin', SHA2('admin123', 256)),
      ('maria', SHA2('Maria#2026', 256));
    FLUSH PRIVILEGES;
    SQL
    ${local.ops_agent}
  EOT
}

# ---------- VM APLICATIVO WEB ----------
resource "google_compute_instance" "vm_web" {
  name         = "vm-web"
  machine_type = "e2-micro"
  zone         = var.zone
  tags         = ["web"]

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subred.id
    access_config {}
  }

  service_account {
    scopes = ["cloud-platform"]
  }

  metadata_startup_script = <<-EOT
    #!/bin/bash
    apt-get update
    apt-get install -y python3-flask python3-pymysql
    mkdir -p /opt/app
    cat > /opt/app/app.py <<'PY'
    import logging
    import pymysql
    from flask import Flask, request, render_template_string

    logging.basicConfig(filename="/var/log/webapp.log", level=logging.INFO,
                        format="%(asctime)s %(levelname)s %(message)s")
    app = Flask(__name__)

    DB = dict(host="${google_compute_instance.vm_db.network_interface[0].network_ip}",
              user="appuser", password="${var.db_password}", database="appdb",
              connect_timeout=5)

    PAGE = """
    <html><head><meta charset="utf-8"><title>Portal Lab</title></head>
    <body style="font-family:sans-serif;max-width:360px;margin:80px auto">
      <h2>Portal del Laboratorio</h2>
      <form method="post">
        <p><input name="usuario" placeholder="Usuario" style="width:100%"></p>
        <p><input name="clave" type="password" placeholder="Clave" style="width:100%"></p>
        <p><button type="submit">Ingresar</button></p>
      </form>
      <p><b>{{ msg }}</b></p>
    </body></html>
    """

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
                else:
                    msg = "Credenciales invalidas"
                    logging.warning("LOGIN_FAIL usuario=%s ip=%s", u, request.remote_addr)
            except Exception as e:
                msg = "Error de conexion con la base de datos"
                logging.error("DB_ERROR %s", e)
        return render_template_string(PAGE, msg=msg)

    @app.route("/salud")
    def salud():
        return "OK"

    if __name__ == "__main__":
        app.run(host="0.0.0.0", port=80)
    PY
    cat > /etc/systemd/system/webapp.service <<'UNIT'
    [Unit]
    Description=App web del laboratorio
    After=network.target

    [Service]
    ExecStart=/usr/bin/python3 /opt/app/app.py
    Restart=always

    [Install]
    WantedBy=multi-user.target
    UNIT
    systemctl daemon-reload
    systemctl enable --now webapp
    ${local.ops_agent}
  EOT
}

# ---------- VM MONITOREO ----------
resource "google_compute_instance" "vm_monitor" {
  name         = "vm-monitor"
  machine_type = "e2-micro"
  zone         = var.zone
  tags         = ["monitor"]

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subred.id
    access_config {}
  }

  service_account {
    scopes = ["cloud-platform"]
  }

  metadata_startup_script = <<-EOT
    #!/bin/bash
    apt-get update
    apt-get install -y curl
    ${local.ops_agent}
  EOT
}

# ---------- VM ATACANTE ----------
resource "google_compute_instance" "vm_atacante" {
  name         = "vm-atacante"
  machine_type = "e2-micro"
  zone         = var.zone
  tags         = ["atacante"]

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subred.id
    access_config {}
  }

  service_account {
    scopes = ["cloud-platform"]
  }

  metadata_startup_script = <<-EOT
    #!/bin/bash
    apt-get update
    apt-get install -y nmap hydra curl apache2-utils hping3
    ${local.ops_agent}
  EOT
}
