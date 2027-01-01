<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# Terraform for AWS

A single GitHub Action to plan, apply, and destroy Terraform on AWS, signed in with GitHub OIDC and gated by tflint and trivy.

[![CI](https://github.com/libre-devops/terraform-aws/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/terraform-aws/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/libre-devops/terraform-aws?sort=semver&label=release)](https://github.com/libre-devops/terraform-aws/releases/latest)
[![Last commit](https://img.shields.io/github/last-commit/libre-devops/terraform-aws)](https://github.com/libre-devops/terraform-aws/commits)
[![License](https://img.shields.io/github/license/libre-devops/terraform-aws)](./LICENSE)

---

## Overview

`terraform-aws` is one composite GitHub Action that runs the Terraform lifecycle against AWS: init,
validate, lint, scan, plan, apply, and destroy, driven by `run-*` toggles. It signs in by assuming an
IAM role with the job's GitHub OIDC token, so no access key is stored anywhere, and it gates
configuration with [tflint](https://github.com/terraform-linters/tflint) and
[trivy](https://github.com/aquasecurity/trivy). It builds on the
[LibreDevOpsHelpers](https://www.powershellgallery.com/packages/LibreDevOpsHelpers) PowerShell
module, follows the [Libre DevOps Terraform standard](https://libredevops.org/docs/documents/terraform-standards),
and is the AWS twin of [`terraform-azure`](https://github.com/libre-devops/terraform-azure).

## Azure equivalent

| Azure | AWS | Notes |
|-------|-----|-------|
| Microsoft Entra Workload ID | AWS IAM (an OIDC identity provider and a role) | Both swap the job's GitHub OIDC token for short-lived credentials. Azure holds the trust in a federated credential on an application or managed identity, AWS in the role's trust policy. |
| Azure Blob Storage (the `azurerm` backend) | Amazon S3 (the `s3` backend) | Azure locks the state with a blob lease. S3 holds a lock file beside the state (`use_lockfile`). |
| Azure subscription | AWS account | What a run signs in to. The action takes no account id: the role's ARN carries it. |

Libre DevOps Azure repository: [terraform-azure](https://github.com/libre-devops/terraform-azure).

## Usage

```yaml
jobs:
  terraform:
    runs-on: ubuntu-latest
    permissions:
      id-token: write   # required for GitHub OIDC
      contents: read
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false

      - name: Terraform plan
        uses: libre-devops/terraform-aws@619e244cd094656e85f721ba7ed0367256462815 # v1.0.2
        with:
          terraform-code-location: examples
          terraform-stack-to-run-json: '["complete"]'
          run-terraform-plan: true
          aws-role-arn: ${{ secrets.AWS_ROLE_ARN }}
          aws-region: ${{ vars.AWS_REGION }}
          backend-bucket: ${{ secrets.AWS_TFSTATE_BUCKET }}
```

Add `run-terraform-apply: true` to apply the saved plan. A destroy is a run of its own:
`run-terraform-plan: false`, `run-terraform-plan-destroy: true` and `run-terraform-destroy: true`.
The lint and scan gates are skipped on a destroy run. A moving `v1` tag exists, but the examples
here use a pinned commit.

### Sign-in

The action assumes `aws-role-arn` with
[`aws-actions/configure-aws-credentials`](https://github.com/aws-actions/configure-aws-credentials)
and the job's OIDC token, and has no inputs for access keys. The account needs an IAM OIDC identity
provider for `token.actions.githubusercontent.com`, and the role's trust policy has to allow the
repository:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::<account-id>:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": { "token.actions.githubusercontent.com:aud": "sts.amazonaws.com" },
        "StringLike": { "token.actions.githubusercontent.com:sub": "repo:<owner>@<owner id>/<repository>@<repository id>:*" }
      }
    }
  ]
}
```

GitHub writes the subject of a repository created after 15 July 2026 with ids in it, as above. An
older repository sends `repo:<owner>/<repository>:...` until it opts in to immutable subjects, and
`gh api repos/<owner>/<repository>/actions/oidc/customization/sub` shows which form a repository
sends. A subject the trust policy does not match fails with
`Not authorized to perform sts:AssumeRoleWithWebIdentity`. The
[account bootstrap](https://github.com/libre-devops/terraform-aws-account-bootstrap) builds the
provider, the role and the state bucket, and publishes them to the organisation.

The account id is masked in the logs unless `mask-aws-account-id` is false. With
`use-aws-oidc-login: false` the action signs in to nothing, and Terraform uses the credentials the
environment already has: an instance profile on a self-hosted runner, or an earlier step.

### State

A stack declares the `s3` backend with nothing in it but the lock setting. S3 keeps the lock itself,
so there is no DynamoDB table (Terraform 1.10 or later):

```hcl
terraform {
  backend "s3" {
    use_lockfile = true
  }
}
```

The action passes the rest to `terraform init`: `backend-bucket` as the bucket, `backend-region` as
its region (when empty, the backend uses `aws-region`), and a state key for each stack: the
repository name, then the stack's path with hyphens, such as
`terraform-aws-tags-examples-minimal.tfstate`. `terraform-workspace` (default `dev`) separates environments within
that key: S3 holds a workspace's state under `env:/<workspace>/`.

Init runs with `-reconfigure` and no `-upgrade`, so a stack's `.terraform.lock.hcl` decides the
provider versions. Add `-upgrade` through `terraform-init-extra-args-json` to take the newest the
constraints allow.

### Conftest

`run-conftest` is off by default: the Libre DevOps Rego library holds Azure naming rules today. To
check plans against your own Rego policies, set `run-conftest: true` with `conftest-policies-path`
(a folder in the checkout) or `conftest-policies-repo` (a repository with a `policies` folder).

### Terraform policy

`libre-devops/terraform-aws/policy` checks [Terraform policies](https://developer.hashicorp.com/terraform/policy)
(`.policy.hcl`) and their tests (`.policytest.hcl`) with `tfpolicy`: the format, the
[Libre DevOps standard](https://libredevops.org/docs/documents/terraform-policy-standards), the attributes
they read against the provider schemas, and the tests, which have to prove something. It signs in to
nothing, so it can run on every pull request. It needs `terraform` on the path.

```yaml
      - name: Check the Terraform policies
        uses: libre-devops/terraform-aws/policy@619e244cd094656e85f721ba7ed0367256462815 # v1.0.2
        with:
          policies-path: policies
          tests-path: tests   # empty when the tests are beside the policies
```

The main action does the same with `run-tfpolicy: true`, after it signs in and before it plans. Neither
judges a real plan: that takes HCP Terraform or Terraform Enterprise, with the folder attached as a policy set.
Without one, `terraform plan -policies=...` reports an error, judges nothing and still exits 0.

## Inputs

Every input is optional. Booleans are the strings `true` and `false`.

### What to run

| Input | Default | Description |
|-------|---------|-------------|
| `terraform-code-location` | `examples` | Path to the Terraform code root that holds the stack subfolders. |
| `terraform-stack-to-run-json` | `["complete"]` | JSON array of stacks to run by subfolder name, or ["all"] for every numbered stack (for example 01-network) in numeric order. |
| `terraform-workspace` | `dev` | Terraform workspace to select or create, the built-in way to separate environments within a stack's state. Set it to the environment (for example dev, prd). Empty to stay on the default workspace. |
| `run-terraform-init` | `true` | Run terraform init. |
| `run-terraform-validate` | `true` | Run terraform validate. |
| `run-terraform-plan` | `true` | Run terraform plan. |
| `run-terraform-plan-destroy` | `false` | Run terraform plan -destroy. |
| `run-terraform-apply` | `false` | Run terraform apply of the saved plan. |
| `run-terraform-destroy` | `false` | Run terraform destroy of the saved destroy plan. |

### Extra arguments

| Input | Default | Description |
|-------|---------|-------------|
| `terraform-init-extra-args-json` | `["-reconfigure"]` | Extra args for init (JSON array). There is no -upgrade by default, so a stack's dependency lock file decides the provider versions. |
| `terraform-plan-extra-args-json` | `[]` | Extra args for plan (JSON array). |
| `terraform-plan-destroy-extra-args-json` | `[]` | Extra args for plan -destroy (JSON array). |
| `terraform-apply-extra-args-json` | `[]` | Extra args for apply (JSON array). |
| `terraform-destroy-extra-args-json` | `[]` | Extra args for destroy (JSON array). |

### State and plan files

| Input | Default | Description |
|-------|---------|-------------|
| `backend-bucket` |  | S3 bucket that holds the Terraform state. When set, init gets -backend-config=bucket=<value>, unless the init args already set the bucket. |
| `backend-region` |  | Region of the state bucket. When set, init gets -backend-config=region=<value>, unless the init args already set the region. Empty means the s3 backend uses aws-region. |
| `terraform-init-create-backend-state-file-name` | `true` | Create a per-stack backend state key on init (<repository>-<stack>.tfstate). |
| `terraform-init-create-backend-state-file-prefix` |  | Backend state key prefix. |
| `terraform-init-create-backend-state-file-suffix` |  | Backend state key suffix. |
| `terraform-plan-file-name` | `tfplan.plan` | Plan file name. |
| `terraform-destroy-plan-file-name` | `tfplan-destroy.plan` | Destroy plan file name. |
| `create-terraform-workspace` | `true` | Create or select the Terraform workspace. |

### Terraform install

| Input | Default | Description |
|-------|---------|-------------|
| `install-tenv-terraform` | `true` | Install Terraform via tenv. |
| `terraform-version` | `latest` | Terraform version: a full version such as "1.17.3", a prefix such as "1.17" for its newest patch, "latest" or "latest-1". |

### Linting, scanning and policy

| Input | Default | Description |
|-------|---------|-------------|
| `run-tflint` | `true` | Run tflint against each stack. |
| `install-tflint` | `true` | Install tflint. |
| `tflint-config-file` |  | Path to a .tflint.hcl config file. Empty to use the stack default. |
| `tflint-softfail` | `false` | Soft-fail tflint findings (log instead of failing). |
| `tflint-extra-args-json` | `[]` | Extra args for tflint (JSON array). |
| `run-trivy` | `true` | Run a trivy config scan against each stack. |
| `install-trivy` | `true` | Install trivy. |
| `trivy-skip-checks` |  | Comma-separated trivy check ids to skip. |
| `trivy-softfail` | `false` | Soft-fail trivy findings (log instead of failing). |
| `trivy-extra-args-json` | `[]` | Extra args for trivy (JSON array). |
| `run-conftest` | `false` | Run Conftest/OPA policies against the plan JSON after planning. Off by default: the Libre DevOps Rego library holds Azure naming rules today, so point conftest-policies-path or conftest-policies-repo at your own policies. |
| `install-conftest` | `true` | Install conftest. |
| `conftest-policies-path` |  | Local path to a Rego policy directory. Overrides conftest-policies-repo when set. |
| `conftest-policies-repo` |  | Policies repository to clone when conftest-policies-path is empty (owner/repo or a git URL), with the policies in its policies folder. Empty by default. |
| `conftest-policies-ref` | `main` | Branch or tag of the policies repository to clone. |
| `conftest-fail-on-warn` | `false` | Fail the run on Conftest warn findings. Off by default so they are informational. |
| `run-tfpolicy` | `false` | Check the repository's own Terraform policies (.policy.hcl) and their tests with tfpolicy, before the plan. Does not judge the plan: HCP Terraform does that. Skipped on destroy runs. |
| `install-tfpolicy` | `true` | Install tfpolicy. |
| `tfpolicy-version` | `0.5.0` | tfpolicy version to install. A fixed one by default, because the policy language still changes between releases; 'latest' is accepted. |
| `tfpolicy-policies-path` | `policies` | Folder of Terraform policies (.policy.hcl). |
| `tfpolicy-tests-path` | `tests` | Folder of their tests (.policytest.hcl). Empty when they are beside the policies. |
| `tfpolicy-exclude-rules-json` | `[]` | Rules of the Libre DevOps Terraform policy standard to leave out (JSON array). |
| `tfpolicy-softfail` | `false` | Soft-fail Terraform policy checks (log instead of failing). |

### AWS sign-in

| Input | Default | Description |
|-------|---------|-------------|
| `use-aws-oidc-login` | `true` | Assume aws-role-arn with the job's GitHub OIDC token (the job needs permissions: id-token: write). Set false to sign in to nothing: Terraform then uses whatever credentials the environment already has, such as an instance profile on a self-hosted runner or an earlier step. The action takes no access keys. |
| `aws-role-arn` |  | ARN of the IAM role to assume. Required when use-aws-oidc-login is true. Its trust policy has to allow this repository through the account's GitHub OIDC provider. |
| `aws-region` |  | AWS region. The sign-in needs it, unless AWS_REGION is already in the environment. When set it is exported as AWS_REGION and AWS_DEFAULT_REGION for Terraform, whether or not the action signs in. |
| `aws-role-session-name` | `libre-devops-terraform-aws` | Session name of the assumed role, which is what CloudTrail records. |
| `aws-role-duration-seconds` | `3600` | How long the role's credentials last, in seconds. No longer than the role's maximum session duration. |
| `mask-aws-account-id` | `true` | Mask the AWS account id in the logs. |

### Behaviour

| Input | Default | Description |
|-------|---------|-------------|
| `delete-plan-files` | `true` | Delete plan files after the run. |
| `enable-pretty-print-of-findings` | `true` | Print a neat end-of-run summary of the tflint, trivy, conftest, and tfpolicy findings (re-shown out of the verbose logs) when the run has no hard errors. |
| `export-git-context` | `true` | Export the checkout's git branch and repo URL as TF_VAR_deployed_branch / TF_VAR_deployed_repo, so a stack root variable forwarded into the tags module produces DeployedBranch / DeployedRepo tags. |
| `debug-mode` | `false` | Enable debug logging (TF_LOG=DEBUG and DEBUG log level). |
| `log-level` | `INFO` | Minimum log level: TRACE, DEBUG, INFO, WARN, ERROR, FATAL. |
| `log-format` | `Text` | Log output format: Json, JsonIndented, or Text. Defaults to Text for readability; set Json for compact OTEL-style records (better for export/ingestion). |

## Requirements

- An IAM role the repository can assume through GitHub OIDC, with the permissions its Terraform
  needs, and `permissions: id-token: write` on the job.
- An S3 bucket for the state, which the role can read and write.
- Terraform (installed by the action via tenv) and, when scanning, tflint and trivy (installed by
  the action).
- `tfpolicy`, when checking Terraform policies, is installed by the action. It is free to use under
  HashiCorp's own licence agreement, not an open source one.

## Developing and releasing

Local development and releases use **PowerShell 7+** and **[`just`](https://github.com/casey/just)**
(`brew install just`, or `uv tool add rust-just` then `uv run just <recipe>`), since the recipes
wrap the same [LibreDevOpsHelpers](https://www.powershellgallery.com/packages/LibreDevOpsHelpers)
module the action runs. `just update-ldo-pwsh` installs or force-updates that module from PSGallery;
`just validate` and `just test` run the checks (with `just scan` for Trivy only and `just pwsh-analyze`
for PSScriptAnalyzer only); to release, bump and publish with
`just increment-release [patch|minor|major]`, then move the major alias with `just force-push-tag v1`.

## Contributing

Issues and pull requests are welcome. Please read the
[Libre DevOps standards](https://libredevops.org/docs/documents) and keep changes consistent with
them. Run the repository checks before opening a pull request.

## License

Released under the [MIT License](./LICENSE).

---

<div align="center">
<sub>
Part of <a href="https://libredevops.org">Libre DevOps</a>: free, open, and opinionated DevOps
tooling and standards. This project is provided as-is, without warranty; review and test it
against your own requirements before use in production.
</sub>
</div>
