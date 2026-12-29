terraform {
  required_version = ">= 1.6.0"

  cloud {
    hostname     = "app.terraform.io"
    organization = "awroberts_co_uk"

    workspaces {
      name = "awroberts_co_uk"
    }
  }

  required_providers {
    github = {
      source  = "integrations/github"
      version = "~> 6.6"
    }
  }
}

provider "github" {
  owner = var.github_owner
  # Reads GITHUB_TOKEN from the environment automatically
}
