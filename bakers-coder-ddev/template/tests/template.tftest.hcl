# terraform test: a template push needs the image by digest (AC-8). Mocked providers,
# so it plans without a Coder server or Docker host. Run through tests/template.test.sh.

mock_provider "coder" {}
mock_provider "docker" {}
mock_provider "vault" {}

variables {
  image = "ghcr.io/bakers-build/bakers-coder-ddev:1.0.0@sha256:0000000000000000000000000000000000000000000000000000000000000000"
}

run "image_by_digest_plans" {
  command = plan
}

run "image_by_tag_only_is_rejected" {
  command = plan
  variables {
    image = "ghcr.io/bakers-build/bakers-coder-ddev:1.0.0"
  }
  expect_failures = [var.image]
}

# Vault mode (README › Secrets): a workspace with a Vault Agent template gets a wrapped secret-id of
# its owner's role and no secret in its agent environment.

run "vault_box_gets_wrapped_secret_id_and_template_only" {
  command = apply
  variables {
    vault_addr  = "https://vault.example"
    vault_token = "test-token"
  }
  override_data {
    target = data.coder_workspace_owner.me
    values = { name = "anna" }
  }
  override_data {
    target = data.coder_workspace.me
    values = { name = "shop", start_count = 1 }
  }
  override_data {
    target = data.coder_parameter.vault_agent_template
    values = { value = "TEMPLATE" }
  }
  override_data {
    target = data.vault_approle_auth_backend_role_id.box[0]
    values = { role_id = "role-id-1" }
  }
  override_resource {
    target = vault_approle_auth_backend_role_secret_id.box[0]
    values = { wrapping_token = "wrapped-1" }
  }
  assert {
    condition     = vault_approle_auth_backend_role_secret_id.box[0].role_name == "member-anna" && vault_approle_auth_backend_role_secret_id.box[0].wrapping_ttl == "10m"
    error_message = "the secret-id belongs to the owner's role and is wrapped for 10 minutes"
  }
  assert {
    condition = (coder_agent.main.env["VAULT_ROLE_ID"] == "role-id-1" && coder_agent.main.env["VAULT_WRAPPED_SECRET_ID"] == "wrapped-1"
      && coder_agent.main.env["VAULT_ROLE"] == "member-anna" && coder_agent.main.env["VAULT_ADDR"] == "https://vault.example"
    && coder_agent.main.env["VAULT_AGENT_TEMPLATE"] == "TEMPLATE")
    error_message = "the agent gets the Vault address, role, role-id, wrapping token and template"
  }
  assert {
    condition = length(setintersection(keys(coder_agent.main.env), [
      "BOX_GITHUB_TOKEN", "BOX_GITLAB_TOKEN", "BAKERS_CLIENT_SECRET", "BOX_FRP_ENROLLMENT", "BOX_CLAUDE_OAUTH_TOKEN",
    ])) == 0
    error_message = "no secret reaches the agent environment of a Vault box"
  }
  assert {
    condition     = coder_agent.main.env["BOX_FRP_USER"] == "coder-shop"
    error_message = "the FRP user is the workspace name, without the owner"
  }
  assert {
    condition     = alltrue([for k in ["GIT_USER_NAME", "BAKERS_CLIENT_ID", "BOX_FRP_USER", "BAKERS_CONDUCTOR_AUTOSTART"] : contains(keys(coder_agent.main.env), k)])
    error_message = "the non-secret settings still reach the agent"
  }
}

run "stopped_vault_box_has_no_secret_id" {
  command = plan
  variables {
    vault_addr  = "https://vault.example"
    vault_token = "test-token"
  }
  override_data {
    target = data.coder_workspace.me
    values = { name = "shop", start_count = 0 }
  }
  override_data {
    target = data.coder_parameter.vault_agent_template
    values = { value = "TEMPLATE" }
  }
  assert {
    condition     = length(vault_approle_auth_backend_role_secret_id.box) == 0
    error_message = "a stopped box has no secret-id"
  }
}

run "no_template_no_vault_mode" {
  command = plan
  variables {
    vault_addr  = "https://vault.example"
    vault_token = "test-token"
  }
  override_data {
    target = data.coder_parameter.vault_agent_template
    values = { value = "" }
  }
  assert {
    condition     = length(vault_approle_auth_backend_role_secret_id.box) == 0 && length(data.vault_approle_auth_backend_role_id.box) == 0
    error_message = "a workspace without a template gets no secret-id"
  }
  assert {
    condition     = contains(keys(coder_agent.main.env), "BOX_GITLAB_TOKEN") && !contains(keys(coder_agent.main.env), "VAULT_ROLE_ID")
    error_message = "a workspace without a template runs on its parameters"
  }
}

run "no_vault_token_no_vault_mode" {
  command = plan
  override_data {
    target = data.coder_parameter.vault_agent_template
    values = { value = "TEMPLATE" }
  }
  assert {
    condition     = length(vault_approle_auth_backend_role_secret_id.box) == 0 && !contains(keys(coder_agent.main.env), "VAULT_WRAPPED_SECRET_ID")
    error_message = "without a Vault token there are no Vault resources"
  }
}

# Isolated runs use bakers' own run image (README › Claude permissions): the box gets no image
# reference and no registry credential to pull one.
run "no_agent_image_and_no_registry_token_on_the_box" {
  command = plan
  variables {
    registry_username = "deploy-user"
    registry_password = "deploy-secret"
  }
  assert {
    condition     = length(setintersection(keys(coder_agent.main.env), ["BOX_AGENT_IMAGE", "BOX_REGISTRY_USER", "BOX_REGISTRY_TOKEN"])) == 0
    error_message = "the box must get no agent image and no registry credential"
  }
}

# The Claude token reaches the start script under its BOX_ name only; conductors.sh hands it to
# `bakers oven start` as CLAUDE_CODE_OAUTH_TOKEN, so no session gets Claude's credential variable.
run "claude_token_masked_and_not_claudes_variable" {
  command = plan
  override_data {
    target = data.coder_parameter.claude_oauth_token
    values = {
      value = "sk-ant-oat-test"
    }
  }
  assert {
    condition     = coder_agent.main.env["BOX_CLAUDE_OAUTH_TOKEN"] == "sk-ant-oat-test"
    error_message = "the Claude token must reach the start script as BOX_CLAUDE_OAUTH_TOKEN"
  }
  assert {
    condition     = !contains(keys(coder_agent.main.env), "CLAUDE_CODE_OAUTH_TOKEN") && !contains(keys(coder_agent.main.env), "ANTHROPIC_API_KEY")
    error_message = "no session may get Claude's own credential variables"
  }
  assert {
    condition     = jsondecode(data.coder_parameter.claude_oauth_token.styling).mask_input == true
    error_message = "the Claude token parameter must be masked"
  }
}

# The workspace page shows the agents' Claude usage from health.sh's snapshot (README › Health).
run "claude_health_item" {
  command = plan
  assert {
    condition     = length([for m in coder_agent.main.metadata : m if m.key == "claude" && m.display_name == "Claude" && m.interval == 60 && m.script == "bash /usr/local/share/bakers-coder/health.sh claude"]) == 1
    error_message = "coder_agent.main needs the metadata item claude (\"Claude\", 60s, health.sh claude)"
  }
}
