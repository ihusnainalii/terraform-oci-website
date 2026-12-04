# Project trail: from zero to a live OCI deployment

The full record of this project in order: every goal, what was built and why, the commands that ran, the problems hit and how they were fixed, and the commit that captured each step. The README is the guide; this file is the history.

**Region:** the tenancy home region · **Tool:** Terraform with the `oracle/oci` provider · **Target cost:** $0 (Always Free)

---

## Phase 1: Understanding OCI and a first website

### 1.1 The starting question
**Goal:** a simple static coming-soon page on Oracle Cloud, whether Terraform can do it, how to access OCI from the Mac, and how a 3-tier architecture is built on OCI.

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
**Goal:** build the 3-tier stack in Terraform.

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
**Goal:** add a certificate so all traffic is HTTPS.

**Built:**
- `tls_cert_file` / `tls_key_file` variables. When they're empty, the `hashicorp/tls` provider generates a **self-signed** cert.
- `oci_load_balancer_certificate`, named `site-<hash>` with `create_before_destroy`. LB certs are immutable, so a new cert gets a new name and replaces the old one without downtime.
- An HTTPS listener on 443, plus a rule set that makes port 80 return **301 → https**.
- `lb-nsg` opens 443, and the `app_url` output is now `https://`.

**Decided:** TLS terminates at the LB, and traffic to the VMs stays HTTP inside the private VCN. End-to-end TLS is documented as an option.

### 2.2 Page redesign + diagrams
**Goal:** a modern page with motion, then a different design direction, then diagrams on the page.

**Done:**
- First version: a dark theme with drifting blobs and a countdown. The design checker flagged gradient text, low contrast and glows, so those were fixed.
- **Redesign:** an editorial light theme (cream paper, Instrument Serif + Manrope, orange accent), a rotating badge and a rolling countdown.
- **Bug:** content was pushed off-screen to the right. The marquee's `max-content` width stretched the body grid. **Fix:** `grid-template-columns: minmax(0, 1fr)`.
- Two inline SVG diagrams with animated traffic lines: one for website hosting, one for the 3-tier stack.
- The marquee and the brand-name placeholder were removed.

**README:** Mermaid diagrams (access, website, architecture, NSG rules, HTTPS request sequence) and the HTTPS/CDN/private-LB options.

**Commit:** `65a7f03` Add HTTPS to the 3-tier LB, redesign page, add diagrams

### 2.3 Multiple pages
**Goal:** add multiple pages.

**Built:**
- `index.html` (countdown), `architecture.html` (diagrams), `about.html`, and a shared `style.css` with nav.
- Terraform switched from one object to `for_each` over `fileset("{*.html,*.css}")`, with `content_type` looked up by extension. A new page is just a new file.

**Commit:** `fc7adf8` Split site into Home, Architecture and About pages

### 2.4 No scrolling, design-checker triage, clipping fix
- **No scrolling on the home page:** the headline, spacing and countdown now scale with viewport *height*. The countdown is one row on phones and the decorative badge is hidden there. Checked: page height = window height at 375 px, the pane, and 1440 px. **Commit** `1a8c693`.
- **Cream background:** kept deliberately, so it's recorded as intentional in `.impeccable/config.json`. **Commit** `83b257a`.
- **Clipped "g" and "y" in the headline:** each line's `overflow: hidden` box was too tight. **Fix:** extra padding with a matching negative margin. **Commit** `a010542`.
- **Load balancer placement:** confirmed it stays in the **public** subnet (no change).

---

## Phase 3: Compartments, access control and docs

### 3.1 Learning the IAM model
**Goal:** what a compartment is, how to create and secure it, and how it relates to users, groups, NSGs and policies.

**Learned:**
- **Tenancy** = the account and root compartment.
- **Compartment** = a folder for *resources* and a permission boundary. The VCN, subnets, NSGs, LB, VMs and database all live inside it.
- **Users and groups** live at tenancy level (Identity Domain), **not** in compartments.
- **Policy** = who (group) can do what, where (compartment). It lives in the parent (root).
- **IAM policy ≠ NSG.** A policy controls API actions (who can delete the DB). An NSG controls packets (who can reach port 3306). NSGs are attached to each resource's network card: `network_security_group_ids` on the LB, `nsg_ids` on the VMs and MySQL.

### 3.2 Bootstrap
**Goal:** add a bootstrap for the policy and compartment.

**Built** `bootstrap/main.tf`: `coming-soon` + `three-tier` compartments (`enable_delete = true`), a `terraform-deployers` group, a policy scoped to those compartments, optional user memberships, and a $1/month budget plus a 100% email alert per compartment. The compartment IDs are an output.

**Commit:** `7831c4c` Add bootstrap for compartments, deployer policy and budgets

### 3.3 README: OCI only + learning log
**Goal:** remove AWS content and record the learning from the start.

**Done:** rewrote the README: quick start, learning log (steps 1–8), and sections for access, bootstrap, website, 3-tier, HTTPS and CDN.

**Commit:** `9e7d758` Rewrite README as OCI-only guide with learning log and quick start

---

## Phase 4: Going live

### 4.1 Connecting the Mac to OCI
- The API key had already been added in the Console, and the key pair was in `~/.oci/`.
- Checked that the local public key's fingerprint matches the Console: `openssl rsa -pubin -outform DER | openssl md5 -c`.
- Wrote `~/.oci/config` from the Console's *Configuration file preview*, with `key_file=~/.oci/oci_api_key.pem`, `chmod 600`.
- `oci os ns get` → returns the tenancy namespace ✅
- `oci iam region-subscription list` → confirms the **home region** ✅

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
- `terraform.tfvars` (website) and `three-tier/terraform.tfvars` filled from the bootstrap outputs. The DB password was randomly generated and stored only in the git-ignored file (`chmod 600`). `admin_cidr` = the admin's public IP as `/32`.
- Plans: website **5** resources, 3-tier **35** resources.
- The website plan briefly failed with "namespace is required": the namespace lookup had hit the same transient 401. A re-run fixed it.

**Commit:** `f39153c` README: log first apply, 401 propagation and SSH key notes

### 4.4 Cost check
Everything fits Always Free: 2–3 A1 VMs (≤4 OCPU / 24 GB), ~141 GB of boot volumes (≤200 GB), 1 LB at 10 Mbps, `MySQL.Free` in the home region, and free gateways, Bastion, VCN, IAM and budgets. The only cost risks are switching to `E4.Flex` (~$20–25 per VM per month) or raising limits. The $1 budgets alert on the first dollar.

### 4.5 Website deployed
```bash
terraform apply   # 5 added
```
**Live:** `https://objectstorage.<region>.oraclecloud.com/n/<namespace>/b/coming-soon-site/o/index.html`

Checked all 4 files: `200` with the correct `text/html` / `text/css`.

**Problem found:** the bucket listing URL also returned `200`, showing all file names. `access_type = "ObjectRead"` **allows listing**; the original code comment was wrong.

**Fix:** `ObjectReadWithoutList`. The listing now returns `404` and the pages still return `200`. (Another transient 401 on the first retry.)

**Commit:** `22910b1` Stop public listing of the website bucket

### 4.6 Locking down git
**Goal:** make sure nothing sensitive can be committed.

**Done:** expanded `.gitignore`: Terraform state/plans/overrides, every `*.tfvars` (templates still allowed), keys and certs (`*.pem`, `*.key`, SSH and OCI keys), `.env`, logs.

**Problem:** comments at the end of a line (`*.tfstate  # …`) silently broke the patterns, so the state files showed as unignored. Git only allows comments on their own line. **Fix:** moved every comment onto its own line.

**Checked:**
- Every tfvars, state, backup and `.terraform/` folder on disk is ignored.
- No tracked file matches an ignore rule.
- The git history was scanned and no state, tfvars, keys or env files were ever committed.

**Commit:** `f61cb74` Harden .gitignore for state, tfvars, keys and env files

### 4.7 3-tier stack: first apply and capacity
**Problem:** A1 (ARM) VMs failed with **Out of host capacity** in a single-AD region; the instance pool hung in *provisioning*.

**Fix:** stopped Terraform, terminated the stuck pool, and switched to `VM.Standard.E2.1.Micro` (Always Free, max 2) with `app_max_size = 2`. `shape_config` is now only sent for `.Flex` shapes.

**Problem:** the Bastion was planned for replacement on every run. **Cause:** `bastion_type = "standard"` vs the API's `"STANDARD"`. **Fix:** upper case.

### 4.8 MySQL failed to create
**Problem:** the DB system went to `FAILED` with an authorization error.

**Cause:** a MySQL DB system attached to NSGs acts as itself (a *resource principal*) to create its VNIC and join the NSGs, and no policy allowed that.

**Fix:** two `Allow any-user ... where request.principal.type='mysqldbsystem'` statements in `bootstrap/`. Deleted the failed DB system and re-applied.

### 4.9 Custom domain and Let's Encrypt
**Goal:** serve the site on a free domain with a trusted certificate.

**Built:**
- Optional OCI DNS zone (`domain_name`) with `A` records for the apex and `www` → LB IP; output `nameservers`.
- Let's Encrypt via the `vancluever/acme` provider, DNS-01 challenge on the OCI zone (credentials read from `~/.oci/config`), checked against the zone's own nameservers.
- The registrar's nameservers were set to the four OCI ones.

**Problems:**
- The zone was created with the CLI while a Terraform run held the state lock; brought into state with `terraform import`.
- Public resolvers cached "no such domain": `recursive_nameservers` points the ACME check at the zone itself.
- `go-jose: unknown/unsupported algorithm`: `tls_private_key` with `ECDSA` defaults to the P224 curve. **Fix:** `ecdsa_curve = "P256"`.
- Let's Encrypt still saw `NXDOMAIN`: only 3 of the parent zone's 5 nameservers carried the delegation yet; it validates from several places and hit a stale one. **Fix:** wait for the parent's zone refresh, then apply with `letsencrypt = true`.

**Cost note:** OCI DNS is billed per million queries, so it isn't strictly free; for a demo site it rounds to $0, and the $1 budget catches anything else.

### 4.10 Email sign-up
**Goal:** a sign-up field with proper validation, saved to the database.

**Built:**
- A form on the home page, validated in the browser with the same rules as the server, with a hidden honeypot field.
- `app/subscribe.py`: a small stdlib HTTP API on `127.0.0.1:8080` that validates again and does `INSERT IGNORE INTO site.subscribers`. It never returns database errors to the client.
- nginx on each VM: pages proxied from the bucket, `/api/subscribe` rate-limited (5/min per visitor, real IP from the LB), body capped at 1 KB, POST only.
- `test_subscribe.py`: 3 valid and 21 invalid addresses.

**Problem:** autoscaling rejected `min = max = 2` ("Maximum capacity must be greater than the minimum"). **Fix:** min 1, initial 2, max 2.

### 4.11 Git history and push
- Every commit was rewritten without co-author lines and with the project's commit email (`git filter-branch`), then `main` was pushed to GitHub after a scan for state, tfvars, keys and IDs.

---

## Phase 5: Hardening and structure

### 5.1 Secrets in OCI Vault
**Problem:** the DB password was in the VMs' launch script, which any process on the VM can read from the instance metadata service.

**Built:**
- `bootstrap/`: a **dynamic group** of all instances in the `three-tier` compartment, and a policy: `read secret-bundles` in that compartment.
- A `DEFAULT` vault (Always Free), an HSM key (first 20 versions free) and a secret holding the password.
- The API reads the secret at start-up with the VM's **instance principal**; the env file only holds the secret's OCID.

**Problem:** replacing the instance configuration failed with `409 Conflict: associated to one or more Instance Pools`. **Fix:** `create_before_destroy` on the instance configuration, so the pool switches to the new one first.

**Still true:** Terraform state and the local tfvars hold the password (Terraform sets it on MySQL). Both are git-ignored.

### 5.2 Delete protection
`delete_protection` (default `true`) sets `is_delete_protected` on MySQL and, at first, `is_delete_protection_enabled` on the LB. Set it to `false` and apply before `terraform destroy`. (The LB part was split off later, see 5.9.)

### 5.3 Private website bucket
**Goal:** make the bucket private.

**Built:** `access_type = "NoPublicAccess"`, and a read-only **pre-authenticated request** (`AnyObjectRead`, no listing, expiry `site_par_expires`) that nginx proxies to. The public object URLs now return 404.

**Learned:** OCI has no S3-style bucket policies; access is IAM policies plus PARs. Object Storage only accepts HTTPS (port 80 doesn't connect), so there is no plain-HTTP path to deny.

### 5.4 Folders and modules
**Goal:** a folder for the website, one for Terraform, and Terraform modules.

**Built:** `website/` for the pages; `terraform/bootstrap`, `terraform/site`, `terraform/three-tier`; and modules `network`, `load-balancer`, `certificate`, `dns`, `app-tier`, `database`, `vault-secret`, `static-site`, `logging`.

**How the live stack survived:** `moved.tf` maps every old resource address to its module address. The plans only said "has moved to", with **nothing recreated**. Terraform refuses `-target` while moves are pending, so that apply ran in full with `letsencrypt=false` to avoid a Let's Encrypt attempt before DNS was ready.

### 5.5 Central logs
**Goal:** a log server to look at.

**Built** (`modules/logging`, OCI Logging, first 10 GB/month free):
- LB access and error logs.
- A custom log fed by the Oracle Cloud Agent (*Custom Logs Monitoring* plugin) on each VM: nginx, the boot script output and the sign-up API (now written to `/var/log/subscribe.log`).
- `bootstrap/`: the dynamic group may `use log-content`.

**Viewing:** Console → Observability & Management → Logging → Log Search, or `oci logging-search search-logs`. Before the agent runs, the instance's **console history** shows the boot output.

### 5.6 Boot failures on the micro VMs, then live
**Problem:** after the Vault and logging changes, the new VMs stayed `CRITICAL` in the backend set for over 10 minutes and the site returned `502`.

**How it was found:** the instance **console history** (no SSH needed) showed `Out of memory: Killed process (dnf)` about 11 minutes into boot. The 1 GB VM ran out of memory reading ~400 MB of repo metadata, `set -e` stopped the boot script, and nginx was never installed.

**Fix** (in `modules/app-tier/cloud-init.sh.tftpl`):
- a 2 GB swap file before anything else;
- `dnf` limited to the BaseOS and AppStream repos, without weak dependencies.

The VMs were replaced by terminating them; the instance pool relaunched them from the new configuration. The first one finished booting in under 10 minutes.

**Verified through the load balancer:**

| Check | Result |
|---|---|
| `/`, `/architecture.html`, `/about.html`, `/style.css` | 200 with the right content types, served from the private bucket via the PAR |
| `/healthz` | 200 |
| `http://` | 301 → `https://` |
| sign-up, valid address | 200 "Thanks! You're on the list." (proves Vault → password → MySQL insert) |
| same address again | 200, no duplicate row |
| invalid address | 422 |
| `GET /api/subscribe` | 403, POST only |

LB access and error logs started arriving in OCI Logging within minutes.

### 5.7 The domain doesn't resolve: a fault in the parent zone
**Problem:** browsers couldn't reach the domain, and Let's Encrypt kept failing with `NXDOMAIN`.

**Diagnosis** (`dig +norec NS <domain> @<server>` against each parent nameserver):
- The `.yt` registry lists four nameservers for the free parent zone. Only one carried the delegation to OCI.
- Two returned `NXDOMAIN` while reporting the **same SOA serial** as the good one, so they would never re-transfer the zone on their own.
- The fourth listed nameserver had no address at all.
- Public resolvers cached the `NXDOMAIN` answers. OCI's own nameservers answered correctly the whole time.

**What was done:**
- Reported the exact fault to the parent zone's operator: increase the serial or resync the secondaries, and fix the missing nameserver.
- Let's Encrypt stays off (`-var letsencrypt=false`) until every parent nameserver delegates, so failed attempts don't count against the rate limit.
- For local testing, an `/etc/hosts` entry points the domain at the LB IP. The browser shows the self-signed warning ("Not Secure": encrypted, but not verified).

### 5.8 Looking at the data
MySQL has no public endpoint. A Bastion **managed SSH session** to an app VM, then a query run on the VM using the same Vault read as the API, lists `site.subscribers` (README, "Look at the database").

- The first real sign-up from a browser was in the table next to the end-to-end test address.
- The ids were 1 and 3: the repeated test insert was skipped by `INSERT IGNORE` (no duplicate row), but MySQL still used up id 2. That is normal.
- The test row was removed with a parameterised `DELETE ... WHERE email = %s` (exactly 1 row), leaving only the real sign-up.
- Each Bastion session was deleted right after use instead of waiting for its 30-minute expiry.

### 5.9 LB delete protection vs. the instance pool
**Problem:** after the VM replacements, the backend set kept four backends whose VMs no longer existed. It stayed `CRITICAL`, and the Console's smart check flagged it. Traffic was fine: the LB only routes to healthy backends.

**Cause:** deleting a backend failed with `Conflict: [DeleteProtection] The backend is still used by the http listener`. The LB's delete protection also blocks removing backends from a backend set a listener uses, so the instance pool's own clean-up was refused.

**Fix:**
- Split the switch: `delete_protection` (MySQL, default `true`) and `lb_delete_protection` (default `false`).
- Applied with only that one attribute changing, then removed the four stale backends with `oci lb backend delete`.
- The backend set is `OK` with the two live VMs. MySQL is still delete-protected.

**Why this trade-off:** the data lives in MySQL. The LB holds no data and Terraform recreates it in minutes. Leaving its protection on would leave a dead backend after every scale-in or VM replacement.

---

## Lessons in one place
1. **Plan before apply.** Read what will be created; nothing happens until `yes`.
2. **401 right after creating keys or compartments is usually propagation.** Wait and re-run; Terraform is idempotent.
3. **Check what "public" really means:** `ObjectRead` lists the bucket, `ObjectReadWithoutList` doesn't. Test with `curl` after every deploy.
4. **Policies control API actions; NSGs control traffic.** Different tools, different jobs.
5. **Secrets live in tfvars and state, so neither goes in git.** Verify with `git check-ignore` and scan the history.
6. **Compartments + a scoped group** keep a leaked key's damage small. Budgets catch surprise costs.
7. **Services act as principals too:** MySQL needs its own policy to join NSGs, and VMs need a dynamic group to read secrets or ship logs.
8. **Refactor with `moved` blocks**, and trust it only when the plan creates and destroys nothing.
9. **DNS changes propagate unevenly.** Ask each authoritative server directly (`dig +norec @server`) before blaming your own config. A parent zone whose secondaries share a stale serial will never fix itself.
10. **Read the console before guessing.** The instance console history showed the OOM kill in one look; small VMs need swap for package installs.
11. **A safety switch can break automation.** LB delete protection also stopped the instance pool from removing backends. Protect what holds data, and check what else a guard blocks.
