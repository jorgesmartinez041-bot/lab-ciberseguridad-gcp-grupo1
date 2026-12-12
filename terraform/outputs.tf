output "web_ip_publica" {
  value = google_compute_instance.vm_web.network_interface[0].access_config[0].nat_ip
}

output "ips_internas" {
  value = {
    web      = google_compute_instance.vm_web.network_interface[0].network_ip
    db       = google_compute_instance.vm_db.network_interface[0].network_ip
    monitor  = google_compute_instance.vm_monitor.network_interface[0].network_ip
    atacante = google_compute_instance.vm_atacante.network_interface[0].network_ip
  }
}
