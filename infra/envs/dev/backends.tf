terraform {
  backend "gcs" {
    bucket = "ocdc-dev-001-tfstate"
    prefix = "terraform/state"
  }
}