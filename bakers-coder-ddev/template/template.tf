terraform {
  required_providers {
    coder = {
      source  = "coder/coder"
      version = ">= 2.13"
    }
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.0"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "~> 4.0"
    }
  }
}

# Vault (README › Secrets). The template knows no Vault path. A workspace that gets a Vault Agent
# template (parameter vault_agent_template) runs in Vault mode: no secret reaches its agent
# environment, only a single-use secret-id, response-wrapped for 10 minutes and new on every start.
# Its Vault Agent (scripts/vault-agent.sh) logs in with it and renders that template. Any other
# workspace runs on its parameters.
# The login is the AppRole named after the workspace owner (vault_role_prefix + owner). The Coder
# server picks it, never a parameter, so what a box can read is bounded by that role's policy in
# Vault: a template that points at somebody else's secrets is refused there.
variable "vault_addr" {
  description = "Vault server address. Empty: no Vault mode"
  type        = string
  default     = ""
}

variable "vault_token" {
  description = "Vault token of the Coder server; it reads the owner's role-id and creates its secret-id. Empty: no Vault mode"
  type        = string
  default     = ""
  sensitive   = true
}

variable "vault_role_prefix" {
  description = "AppRole of a workspace: this prefix plus the Coder username of its owner"
  type        = string
  default     = "member-"
}

provider "vault" {
  address          = var.vault_addr != "" ? var.vault_addr : null
  token            = var.vault_token != "" ? var.vault_token : null
  skip_child_token = true
}

data "coder_parameter" "vault_agent_template" {
  name         = "vault_agent_template"
  display_name = "Vault Agent template"
  description  = "A Vault Agent template that renders one KEY=value line per secret into ~/.bakers/.bakers.env (README › Secrets). It holds paths, no secrets. Set: the box takes its secrets from Vault and ignores the token parameters below. Empty: the parameters apply."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 20
  form_type    = "textarea"
}

locals {
  vault_role = "${var.vault_role_prefix}${data.coder_workspace_owner.me.name}"
  vault_mode = var.vault_addr != "" && var.vault_token != "" && trimspace(data.coder_parameter.vault_agent_template.value) != ""
}

data "vault_approle_auth_backend_role_id" "box" {
  count     = local.vault_mode ? 1 : 0
  role_name = local.vault_role
}

# Created on start, destroyed (revoked) on stop.
resource "vault_approle_auth_backend_role_secret_id" "box" {
  count        = local.vault_mode ? data.coder_workspace.me.start_count : 0
  role_name    = data.vault_approle_auth_backend_role_id.box[0].role_name
  metadata     = jsonencode({ workspace = data.coder_workspace.me.name })
  wrapping_ttl = "10m"
}

variable "docker_host" {
  description = "Docker host socket of the Coder server"
  type        = string
  default     = "unix:///var/run/docker.sock"
}

variable "image" {
  description = "The bakers-coder-ddev workspace image by digest (ghcr.io/bakers-build/bakers-coder-ddev:<tag>@sha256:<digest>)"
  type        = string
  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.image))
    error_message = "image must be pinned by digest: <name>:<tag>@sha256:<64 hex>."
  }
}

variable "cpu" {
  description = "CPU cores"
  type        = number
  default     = 4
  validation {
    condition     = var.cpu >= 1 && var.cpu <= 32
    error_message = "CPU must be between 1 and 32"
  }
}

variable "memory" {
  description = "Memory in GB"
  type        = number
  default     = 8
  validation {
    condition     = var.memory >= 2 && var.memory <= 128
    error_message = "Memory must be between 2 and 128 GB"
  }
}

variable "disk_size" {
  description = "Disk size in GB, shown in the workspace metadata only (Docker volumes carry no quota)"
  type        = number
  default     = 50
  validation {
    condition     = var.disk_size >= 10 && var.disk_size <= 500
    error_message = "Disk size must be between 10 and 500 GB"
  }
}

provider "docker" {
  host = var.docker_host

  # Only for a private copy of the image.
  dynamic "registry_auth" {
    for_each = var.registry_username != "" && var.registry_password != "" ? [1] : []
    content {
      address  = var.registry_address
      username = var.registry_username
      password = var.registry_password
    }
  }
}

variable "registry_address" {
  description = "Registry the login below is for"
  type        = string
  default     = "ghcr.io"
}

variable "registry_username" {
  description = "User for pulling `image` from a private registry. Empty: no registry login"
  type        = string
  default     = ""
}

variable "registry_password" {
  description = "That user's token"
  type        = string
  default     = ""
  sensitive   = true
}

data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

data "coder_parameter" "claude_oauth_token" {
  name         = "claude_oauth_token"
  display_name = "Agents: Claude OAuth token"
  description  = "Ignored on a Vault box (README › Secrets). Claude Code's token for isolated runs, from `claude setup-token`. Only the conductors get it; each run gets it in its own environment. Empty: runs are not isolated (README › Claude permissions)."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 23
  form_type    = "input"
  styling      = jsonencode({ mask_input = true })
}

data "coder_parameter" "conductor_autostart" {
  name         = "conductor_autostart"
  display_name = "Start conductors on workspace start"
  description  = "On: every start runs `bakers oven start` in each ~/projects/* checkout that has .bakers/project.config.js (README › Conductor autostart). Off: conductors are yours to start."
  type         = "bool"
  default      = "true"
  mutable      = true
  order        = 21
}

variable "bakers_url" {
  description = "Default of the bakers.build server parameter"
  type        = string
  default     = "https://app.bakers.build"
}

variable "gitlab_host" {
  description = "The GitLab host glab signs in to"
  type        = string
  default     = "gitlab.com"
}

# Service accounts and sign-ins (README › Git, bakers.build sign-in, Previews). Mutable; a change
# applies on the next start. Sensitive values are masked and reach the start script only.

data "coder_parameter" "github_token" {
  name         = "github_token"
  display_name = "Git: GitHub token"
  description  = "Ignored on a Vault box (README › Secrets). Access token of the GitHub service account (repo scope). gh signs in with it and serves git's github.com credentials. Empty: no GitHub sign-in."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 31
  form_type    = "input"
  styling      = jsonencode({ mask_input = true })
}

data "coder_parameter" "gitlab_token" {
  name         = "gitlab_token"
  display_name = "Git: GitLab token"
  description  = "Ignored on a Vault box (README › Secrets). Access token of the GitLab service account (api, write_repository). glab signs in with it and serves git's credentials for that host. Empty: no GitLab sign-in."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 32
  form_type    = "input"
  styling      = jsonencode({ mask_input = true })
}

data "coder_parameter" "git_user_name" {
  name         = "git_user_name"
  display_name = "Git: commit name"
  description  = "The commit author name of the service identity."
  type         = "string"
  default      = "bakers"
  mutable      = true
  order        = 33
  form_type    = "input"
}

data "coder_parameter" "git_user_email" {
  name         = "git_user_email"
  display_name = "Git: commit email"
  description  = "The commit author email of the service identity."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 34
  form_type    = "input"
}

data "coder_parameter" "bakers_url" {
  name         = "bakers_url"
  display_name = "bakers.build: server"
  description  = "The bakers.build server the box signs in to. Used once, when the box has no connection yet."
  type         = "string"
  default      = var.bakers_url
  mutable      = true
  order        = 22
  form_type    = "input"
}

data "coder_parameter" "bakers_client_id" {
  name         = "bakers_client_id"
  display_name = "bakers.build: OAuth client ID"
  description  = "Client ID of the box's bakers.build consumer (client credentials). Used once, when the box has no connection yet."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 35
  form_type    = "input"
}

data "coder_parameter" "bakers_client_secret" {
  name         = "bakers_client_secret"
  display_name = "bakers.build: OAuth client secret"
  description  = "Ignored on a Vault box (README › Secrets). Secret of that consumer. bakers init stores it in ~/.bakers/connections/default.js (0600)."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 36
  form_type    = "input"
  styling      = jsonencode({ mask_input = true })
}

data "coder_parameter" "projects" {
  name         = "projects"
  display_name = "Projects"
  description  = "HTTPS repository URLs, separated by spaces, commas or new lines. Each start clones a missing one into ~/projects/<name>; an existing checkout is never touched."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 37
  form_type    = "textarea"
}

data "coder_parameter" "frp_enrollment" {
  name         = "frp_enrollment"
  display_name = "Previews: FRP enrollment"
  description  = "Ignored on a Vault box (README › Secrets). The box's FRP enrollment string (bkfrp1.…). Set: runs share preview links over frps (BB_TUNNEL=1). Empty: no previews."
  type         = "string"
  default      = ""
  mutable      = true
  order        = 38
  form_type    = "input"
  styling      = jsonencode({ mask_input = true })
}

# The secrets the agent environment carries on a box without Vault mode. Every session on the box
# can read them; never in coder_metadata. On a Vault box the same keys come from the rendered
# ~/.bakers/.bakers.env through scripts/vault-apply.sh instead (README › Secrets).
locals {
  secret_env = {
    BOX_GITHUB_TOKEN     = data.coder_parameter.github_token.value
    BOX_GITLAB_TOKEN     = data.coder_parameter.gitlab_token.value
    BAKERS_CLIENT_SECRET = data.coder_parameter.bakers_client_secret.value
    BOX_FRP_ENROLLMENT   = data.coder_parameter.frp_enrollment.value
    # Isolated runs (install.sh, conductors.sh; README › Claude permissions). The Claude token
    # keeps its BOX_ name: conductors.sh hands it to `bakers oven start` only.
    BOX_CLAUDE_OAUTH_TOKEN = data.coder_parameter.claude_oauth_token.value
  }
  # The wrapping token is useless once the agent has unwrapped it.
  vault_box_env = {
    VAULT_ADDR              = var.vault_addr
    VAULT_ROLE              = local.vault_role
    VAULT_ROLE_ID           = try(data.vault_approle_auth_backend_role_id.box[0].role_id, "")
    VAULT_WRAPPED_SECRET_ID = try(vault_approle_auth_backend_role_secret_id.box[0].wrapping_token, "")
    VAULT_AGENT_TEMPLATE    = data.coder_parameter.vault_agent_template.value
  }
}

resource "coder_agent" "main" {
  arch           = "amd64"
  os             = "linux"
  startup_script = file("${path.module}/scripts/install.sh")

  # PATH reaches every session, also a non-login `coder ssh <workspace> -- <command>`, which reads
  # neither ~/.profile nor ~/.bashrc. /usr/local/bin comes first, so tool copies an older home volume
  # still holds never shadow the image's pinned ones.
  # DDEV_NO_INSTRUMENTATION keeps `ddev start` in a herdr pane from waiting on DDEV's usage-statistics question.
  # A Vault box (local.vault_mode) gets no secret parameter, only its Vault login and its template.
  env = merge(local.vault_mode ? local.vault_box_env : local.secret_env, {
    HOME                    = "/home/coder"
    PATH                    = "/usr/local/bin:$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"
    DDEV_NO_INSTRUMENTATION = "true"
    DISABLE_AUTOUPDATER     = "1"
    WORKSPACE_NAME          = data.coder_workspace.me.name
    # Sign-ins (scripts/git-setup.sh, bakers-setup.sh, frp-setup.sh); their secrets are in local.secret_env.
    GITLAB_HOST      = var.gitlab_host
    GIT_USER_NAME    = data.coder_parameter.git_user_name.value
    GIT_USER_EMAIL   = data.coder_parameter.git_user_email.value
    BAKERS_URL       = data.coder_parameter.bakers_url.value
    BAKERS_CLIENT_ID = data.coder_parameter.bakers_client_id.value
    BOX_PROJECTS     = data.coder_parameter.projects.value
    BOX_FRP_USER     = "coder-${data.coder_workspace.me.name}"
    # Conductor autostart (scripts/conductors.sh).
    BAKERS_CONDUCTOR_AUTOSTART = data.coder_parameter.conductor_autostart.value
  })

  metadata {
    display_name = "bakers.build worker workspace"
    key          = "0"
    script       = "coder stat"
    interval     = 1
    timeout      = 1
  }

  metadata {
    display_name = "Vault"
    key          = "vault"
    script       = "bash /usr/local/share/bakers-coder/health.sh vault"
    interval     = 60
    timeout      = 2
  }

  metadata {
    display_name = "Conductor"
    key          = "conductor"
    script       = "bash /usr/local/share/bakers-coder/health.sh conductor"
    interval     = 30
    timeout      = 2
  }

  metadata {
    display_name = "Claude"
    key          = "claude"
    script       = "bash /usr/local/share/bakers-coder/health.sh claude"
    interval     = 60
    timeout      = 2
  }
}

resource "docker_image" "workspace" {
  name         = var.image
  keep_locally = true
}

# Named by workspace ID, so renaming the workspace keeps both volumes.
resource "docker_volume" "home" {
  name = "coder-${data.coder_workspace.me.id}-home"
}

resource "docker_volume" "docker" {
  name = "coder-${data.coder_workspace.me.id}-docker"
}

resource "docker_container" "workspace" {
  count    = data.coder_workspace.me.start_count
  image    = docker_image.workspace.image_id
  name     = "coder-${data.coder_workspace.me.id}"
  hostname = data.coder_workspace.me.name
  user     = "coder"

  # The container is recreated on every start; only the volumes persist.
  # Stop timeout leaves dockerd and DDEV time to shut down.
  stop_timeout = 180
  stop_signal  = "SIGTERM"
  restart      = "unless-stopped"

  cpu_shares = var.cpu * 1024
  memory     = var.memory * 1024

  # Sysbox gives the workspace its own Docker daemon without privileged mode.
  runtime    = "sysbox-runc"
  privileged = false
  security_opts = [
    "apparmor:unconfined",
    "seccomp:unconfined",
  ]

  mounts {
    type   = "volume"
    source = docker_volume.home.name
    target = "/home/coder"
  }

  mounts {
    type   = "volume"
    source = docker_volume.docker.name
    target = "/var/lib/docker"
  }

  # The conductor autostart (README › Conductor autostart), root-owned.
  upload {
    content    = file("${path.module}/scripts/conductors.sh")
    file       = "/usr/local/bin/bakers-conductors"
    executable = true
  }

  # The start script's steps (scripts/install.sh) and the health items, root-owned.
  upload {
    content    = file("${path.module}/scripts/git-setup.sh")
    file       = "/usr/local/share/bakers-coder/git-setup.sh"
    executable = true
  }

  upload {
    content    = file("${path.module}/scripts/bakers-setup.sh")
    file       = "/usr/local/share/bakers-coder/bakers-setup.sh"
    executable = true
  }

  upload {
    content    = file("${path.module}/scripts/projects.sh")
    file       = "/usr/local/share/bakers-coder/projects.sh"
    executable = true
  }

  upload {
    content    = file("${path.module}/scripts/frp-setup.sh")
    file       = "/usr/local/share/bakers-coder/frp-setup.sh"
    executable = true
  }

  upload {
    content    = file("${path.module}/scripts/frp-config.mjs")
    file       = "/usr/local/share/bakers-coder/frp-config.mjs"
    executable = true
  }

  upload {
    content    = file("${path.module}/scripts/machine-config.mjs")
    file       = "/usr/local/share/bakers-coder/machine-config.mjs"
    executable = true
  }

  # The Vault Agent and its apply hooks (README › Secrets).
  upload {
    content    = file("${path.module}/scripts/vault-agent.sh")
    file       = "/usr/local/share/bakers-coder/vault-agent.sh"
    executable = true
  }

  upload {
    content    = file("${path.module}/scripts/vault-apply.sh")
    file       = "/usr/local/share/bakers-coder/vault-apply.sh"
    executable = true
  }

  upload {
    content    = file("${path.module}/scripts/health.sh")
    file       = "/usr/local/share/bakers-coder/health.sh"
    executable = true
  }

  env = ["CODER_AGENT_TOKEN=${coder_agent.main.token}"]

  # The image entrypoint starts dockerd, then runs the agent init script.
  command = ["/home/coder-files/bin/coder-entrypoint.sh", base64encode(coder_agent.main.init_script)]
}

resource "coder_metadata" "workspace_info" {
  count       = data.coder_workspace.me.start_count
  resource_id = docker_container.workspace[0].id

  item {
    key   = "image"
    value = docker_image.workspace.name
  }
  item {
    key   = "cpu"
    value = "${var.cpu} cores"
  }
  item {
    key   = "memory"
    value = "${var.memory} GB"
  }
  item {
    key   = "disk_size"
    value = "${var.disk_size} GB"
  }
}
