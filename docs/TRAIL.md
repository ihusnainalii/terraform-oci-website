# Project trail: from zero to a live OCI deployment

The full record of this project in order: every request, what was built and why, the commands that ran, the problems hit and how they were fixed, and the commit that captured each step. The README is the guide; this file is the history.

**Region:** `me-dubai-1` (also the tenancy's home region) · **Tool:** Terraform with the `oracle/oci` provider · **Target cost:** $0 (Always Free)

---

## Phase 1: Understanding OCI and a first website

### 1.1 The starting question
**Asked:** a simple static coming-soon page on Oracle Cloud, whether Terraform can do it, how to access OCI from the Mac, and how a 3-tier architecture is built on OCI.

**Decided:**
- Host the page in **Object Storage** (a public bucket), not on a VM. No server to run, patch or pay for.
- Use **Terraform** so the setup is repeatable and can be torn down with one command.
- Access OCI with an **API signing key** (a key pair in `~/.oci/`), shared by the OCI CLI and Terraform.

**Built:**
- `index.html`: a single-file page.
- `main.tf`: bucket + upload + an output with the public URL.
- `terraform.tfvars.example`, `.gitignore`, `README.md`.

**Checked:** `terraform init` + `terraform validate` passed.

### 1.2 The 3-tier stack
**Asked:** build the 3-tier stack in Terraform.

**Built** `three-tier/main.tf` (+ `cloud-init.sh`, `terraform.tfvars.example`):

| Layer | Resources | Why |
|---|---|---|
| Network | VCN `10.0.0.0/16`, public + app + DB subnets, Internet / NAT / Service Gateways, 2 route tables | Only the LB is reachable from the internet; private tiers reach out through NAT |
| Firewall | `lb-nsg`, `app-nsg`, `db-nsg` with rules that reference each other; default security list stripped | NSG-to-NSG rules keep working when autoscaling adds VMs with new IPs |
| Web | Flexible Load Balancer (10 Mbps), backend set with HTTP health check | Always Free LB shape |
| App | Instance Configuration → Instance Pool (2 VMs over 3 fault domains) → Autoscaling (CPU >70% out, <20% in, max 3) | Scales within the 4-OCPU free ARM limit |
| Data | MySQL HeatWave `MySQL.Free` in the DB subnet | Always Free managed database |
| Access | Bastion service limited to `admin_cidr` | SSH without any public IPs |

**Details worth remembering:**
- Oracle Linux has `firewalld` on by default. `cloud-init.sh` opens HTTP, or the LB health check fails.
- The instance pool `size` is in `ignore_changes`, because autoscaling owns it after creation.

**Checked:** `terraform validate` passed.

**Commit:** `982e91d` Add OCI coming-soon site and 3-tier Terraform stack

---

## Phase 2: HTTPS, design and documentation

### 2.1 HTTPS for all browser traffic
**Asked:** add a certificate so all traffic is HTTPS.

**Built:**
- `tls_cert_file` / `tls_key_file` variables. When they're empty, the `hashicorp/tls` provider generates a **self-signed** cert.
- `oci_load_balancer_certificate`, named `site-<hash>` with `create_before_destroy`. LB certs are immutable, so a new cert gets a new name and replaces the old one without downtime.
- An HTTPS listener on 443, plus a rule set that makes port 80 return **301 → https**.
- `lb-nsg` opens 443, and the `app_url` output is now `https://`.

**Decided:** TLS terminates at the LB, and traffic to the VMs stays HTTP inside the private VCN. End-to-end TLS is documented as an option.

### 2.2 Page redesign + diagrams
**Asked:** a modern page with motion, then "I don't like the design", then diagrams on the page.

**Done:**
- First version: a dark theme with drifting blobs and a countdown. The design checker flagged gradient text, low contrast and glows, so those were fixed.
- **Redesign:** an editorial light theme (cream paper, Instrument Serif + Manrope, orange accent), a rotating badge and a rolling countdown.
- **Bug:** content was pushed off-screen to the right. The marquee's `max-content` width stretched the body grid. **Fix:** `grid-template-columns: minmax(0, 1fr)`.
- Two inline SVG diagrams with animated traffic lines: one for website hosting, one for the 3-tier stack.
- The marquee and the "Your Brand" placeholder were removed on request.

**README:** Mermaid diagrams (access, website, architecture, NSG rules, HTTPS request sequence) and the HTTPS/CDN/private-LB options.

**Commit:** `65a7f03` Add HTTPS to the 3-tier LB, redesign page, add diagrams

### 2.3 Multiple pages
**Asked:** add multiple pages.

**Built:**
- `index.html` (countdown), `architecture.html` (diagrams), `about.html`, and a shared `style.css` with nav.
- Terraform switched from one object to `for_each` over `fileset("{*.html,*.css}")`, with `content_type` looked up by extension. A new page is just a new file.

**Commit:** `fc7adf8` Split site into Home, Architecture and About pages

### 2.4 No scrolling, design-checker triage, clipping fix
- **"I don't want the scroll":** the headline, spacing and countdown now scale with viewport *height*. The countdown is one row on phones and the decorative badge is hidden there. Checked: page height = window height at 375 px, the pane, and 1440 px. **Commit** `1a8c693`.
- **Cream background:** you chose to keep it, so it's recorded as intentional in `.impeccable/config.json`. **Commit** `83b257a`.
- **Clipped "g" and "y" in the headline:** each line's `overflow: hidden` box was too tight. **Fix:** extra padding with a matching negative margin. **Commit** `a010542`.
- **Load balancer placement:** confirmed it stays in the **public** subnet (no change).

---

## Phase 3: Compartments, access control and docs

### 3.1 Learning the IAM model
**Asked:** what a compartment is, how to create and secure it, and how it relates to users, groups, NSGs and policies.

**Learned:**
- **Tenancy** = the account and root compartment.
- **Compartment** = a folder for *resources* and a permission boundary. The VCN, subnets, NSGs, LB, VMs and database all live inside it.
- **Users and groups** live at tenancy level (Identity Domain), **not** in compartments.
- **Policy** = who (group) can do what, where (compartment). It lives in the parent (root).
- **IAM policy ≠ NSG.** A policy controls API actions (who can delete the DB). An NSG controls packets (who can reach port 3306). NSGs are attached to each resource's network card: `network_security_group_ids` on the LB, `nsg_ids` on the VMs and MySQL.

### 3.2 Bootstrap
**Asked:** add a bootstrap for the policy and compartment.

**Built** `bootstrap/main.tf`: `coming-soon` + `three-tier` compartments (`enable_delete = true`), a `terraform-deployers` group, a policy scoped to those compartments, optional user memberships, and a $1/month budget plus a 100% email alert per compartment. The compartment IDs are an output.

**Commit:** `7831c4c` Add bootstrap for compartments, deployer policy and budgets

### 3.3 README: OCI only + learning log
**Asked:** remove AWS content and record the learning from the start.

**Done:** rewrote the README: quick start, learning log (steps 1–8), and sections for access, bootstrap, website, 3-tier, HTTPS and CDN.

**Commit:** `9e7d758` Rewrite README as OCI-only guide with learning log and quick start

---

## Phase 4: Going live

### 4.1 Connecting the Mac to OCI
- The API key had already been added in the Console (fingerprint `0a:03:5a:…:68:ba`), and the key pair was in `~/.oci/`.
- Checked that the local public key's fingerprint matches the Console: `openssl rsa -pubin -outform DER | openssl md5 -c`.
- Wrote `~/.oci/config` from the Console's *Configuration file preview*, with `key_file=~/.oci/oci_api_key.pem`, `chmod 600`.
- `oci os ns get` → namespace `axzoggoatj5i` ✅
- `oci iam region-subscription list` → home region **me-dubai-1** ✅

### 4.2 Bootstrap applied
```bash
cd bootstrap && terraform plan   # 8 to add
terraform apply
```
**Problem:** the first apply created only 3 of 8 resources, and the rest failed with **`401-NotAuthenticated`**.

**Cause:** propagation delay right after a new API key or compartment is created.

**Fix:** re-ran `apply`. Terraform only creates what's missing. The final `plan` showed "No changes".

**Result:** 2 compartments, the group, the policy (checked in OCI), 2 budgets, 2 alert rules.

### 4.3 Preparing the stacks
- A dedicated SSH key, `~/.ssh/oci_three_tier`, kept apart from the Git keys.
- `terraform.tfvars` (website) and `three-tier/terraform.tfvars` filled from the bootstrap outputs. The DB password was randomly generated and stored only in the git-ignored file (`chmod 600`). `admin_cidr` = the current public IP `/32`.
- Plans: website **5** resources, 3-tier **35** resources.
- The website plan briefly failed with "namespace is required": the namespace lookup had hit the same transient 401. A re-run fixed it.

**Commit:** `f39153c` README: log first apply, 401 propagation and SSH key notes

### 4.4 Cost check
Everything fits Always Free: 2–3 A1 VMs (≤4 OCPU / 24 GB), ~141 GB of boot volumes (≤200 GB), 1 LB at 10 Mbps, `MySQL.Free` in the home region, and free gateways, Bastion, VCN, IAM and budgets. The only cost risks are switching to `E4.Flex` (~$20–25 per VM per month) or raising limits. The $1 budgets alert on the first dollar.

### 4.5 Website deployed
```bash
terraform apply   # 5 added
```
**Live:** `https://objectstorage.me-dubai-1.oraclecloud.com/n/axzoggoatj5i/b/coming-soon-site/o/index.html`

Checked all 4 files: `200` with the correct `text/html` / `text/css`.

**Problem found:** the bucket listing URL also returned `200`, showing all file names. `access_type = "ObjectRead"` **allows listing**; the original code comment was wrong.

**Fix:** `ObjectReadWithoutList`. The listing now returns `404` and the pages still return `200`. (Another transient 401 on the first retry.)

**Commit:** `22910b1` Stop public listing of the website bucket

### 4.6 Locking down git
**Asked:** make sure nothing sensitive can be committed.

**Done:** expanded `.gitignore`: Terraform state/plans/overrides, every `*.tfvars` (templates still allowed), keys and certs (`*.pem`, `*.key`, SSH and OCI keys), `.env`, logs.

**Problem:** comments at the end of a line (`*.tfstate  # …`) silently broke the patterns, so the state files showed as unignored. Git only allows comments on their own line. **Fix:** moved every comment onto its own line.

**Checked:**
- Every tfvars, state, backup and `.terraform/` folder on disk is ignored.
- No tracked file matches an ignore rule.
- The git history was scanned and no state, tfvars, keys or env files were ever committed.

**Commit:** `f61cb74` Harden .gitignore for state, tfvars, keys and env files

### 4.7 3-tier stack deployed
_In progress at the time of writing. The outcome is recorded below._

---

## Lessons in one place
1. **Plan before apply.** Read what will be created; nothing happens until `yes`.
2. **401 right after creating keys or compartments is usually propagation.** Wait and re-run; Terraform is idempotent.
3. **Check what "public" really means:** `ObjectRead` lists the bucket, `ObjectReadWithoutList` doesn't. Test with `curl` after every deploy.
4. **Policies control API actions; NSGs control traffic.** Different tools, different jobs.
5. **Secrets live in tfvars and state, so neither goes in git.** Verify with `git check-ignore` and scan the history.
6. **Compartments + a scoped group** keep a leaked key's damage small. Budgets catch surprise costs.
