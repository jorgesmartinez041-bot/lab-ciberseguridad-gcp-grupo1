variable "project_id" {
  type = string
}

variable "region" {
  default = "us-central1"
}

variable "zone" {
  default = "us-central1-a"
}

variable "db_password" {
  description = "Clave del usuario de la base de datos (solo para el laboratorio)"
  default     = "ClaveLab2026"
}
