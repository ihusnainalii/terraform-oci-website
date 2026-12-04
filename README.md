# Oracle Cloud Infrastructure (OCI) with Terraform

A hands-on OCI project: a 3-page coming-soon website hosted on Object Storage, plus a full 3-tier web stack (load balancer → app servers → database) that serves the site on a custom domain with a Let's Encrypt certificate and saves email sign-ups to MySQL, all built with Terraform and kept inside Always Free.

**Full history** of every step, problem and fix from the start: [docs/TRAIL.md](docs/TRAIL.md).

```
website/                      the coming-soon pages: index.html, architecture.html, about.html, style.css
terraform/
  bootstrap/                  compartments, deployer group + policies, dynamic group, budgets   (run once, as admin)
  site/                       uploads website/ to a private Object Storage bucket                (module static-site)
  three-tier/                 the 3-tier stack: wires the modules below together
  modules/
    network/                  VCN, subnets, gateways, route tables, NSGs
    load-balancer/            flexible LB, HTTPS listener, 80 → 443 redirect, backend set
    certificate/              Let's Encrypt (DNS-01) > own PEM files > self-signed
    dns/                      OCI DNS zone + apex/www A records
    app-tier/                 instance configuration, pool, autoscaling, nginx + sign-up API (cloud-init, app/)
    database/                 MySQL HeatWave
    vault-secret/             OCI Vault + key + one secret (the DB password)
    static-site/              private bucket + every *.html/*.css of a folder
    logging/                  OCI Logging: LB access/error logs + app VM log files
docs/TRAIL.md                 full project history
```

| Stack | What it builds | Run |
|---|---|---|
| `terraform/bootstrap/` | Compartments, deployer group + policy, app VMs' dynamic group, budget alerts | Once, as tenancy admin |
| `terraform/site/` | Website pages in a **private** bucket | Any time |
| `terraform/three-tier/` | VCN, HTTPS load balancer, auto-scaled app VMs (nginx + sign-up API), MySQL, Vault, Bastion, optional DNS zone + Let's Encrypt | Any time |

---

## 0. Quick start: provision everything from a local machine

```bash
# 1. Tools
brew install oci-cli terraform

# 2. Connect to OCI (one time): creates ~/.oci/config + API key
oci setup config
#    → upload ~/.oci/oci_api_key_public.pem in Console → My profile → API keys
oci os ns get                       # prints the tenancy namespace = connected
grep tenancy ~/.oci/config          # tenancy OCID, needed next

# 3. Compartments + access (one time, as admin)
cd terraform/bootstrap
cp terraform.tfvars.example terraform.tfvars    # tenancy_ocid, home_region, alert_email
terraform init
terraform plan                      # read it: 2 compartments, 1 group, 1 policy, 2 budgets
terraform apply                     # type "yes"; prints compartment_ocids
cd ..

# 4. Website pages → private bucket
cd site
cp terraform.tfvars.example terraform.tfvars    # region + compartment_ocids["coming-soon"]
terraform init && terraform apply
cd ..

# 5. 3-tier stack (serves the pages + sign-up API)
cd three-tier
cp terraform.tfvars.example terraform.tfvars    # compartment_ocids["three-tier"], SSH key, admin IP, DB password
                                                # optional: domain_name, letsencrypt = true, acme_email
terraform init && terraform apply               # ~15 min (MySQL); prints app_url and nameservers
# with a domain: set the printed nameservers at the domain registrar, then apply again for the certificate
```

Tear down in reverse: `terraform/three-tier/` (set `delete_protection = false` and apply first; MySQL is protected) → `terraform/site/` → `terraform/bootstrap/` (`terraform destroy` in each).

Always run `terraform plan` before `apply` and read what it will create. Nothing is created until `yes` is typed.

---

## 1. Learning log

What was built, in order: why each step, what it produced, and where it leads.

### Step 1: A static page on Object Storage
- **Did:** wrote a single `index.html` and hosted it in a public Object Storage bucket.
- **Why:** it's the simplest way to put a page online in OCI. No server to patch, nothing to scale, free.
- **Learned:** Object Storage has a **namespace** (unique per tenancy). `access_type = "ObjectReadWithoutList"` lets anyone read a file by name but not list the bucket (plain `"ObjectRead"` also allows listing, which we caught after the first deploy). Every object gets an HTTPS URL: `objectstorage.<region>.oraclecloud.com/n/<namespace>/b/<bucket>/o/<object>`.
- **Leads to:** custom domain + CDN in front of the bucket (section 7).

### Step 2: Terraform instead of clicking
- **Did:** described the bucket and upload in `main.tf` using the `oracle/oci` provider.
- **Why:** the whole setup can be recreated, reviewed and destroyed with one command. The code documents itself.
- **Learned:** `terraform init / plan / apply / destroy`. Data sources (`oci_objectstorage_namespace`) read existing facts. `content_type` matters, or the browser downloads the page instead of showing it.

### Step 3: Accessing OCI from the Mac
- **Did:** installed the OCI CLI and created an **API signing key** with `oci setup config`.
- **Why:** OCI authenticates API calls with a key pair. The private key stays on the laptop and the public key is uploaded to the OCI user. Terraform and the CLI share `~/.oci/config`.
- **Learned:** user OCID, tenancy OCID, region, fingerprint. `oci os ns get` is the quick connection test.

### Step 4: A 3-tier stack
- **Did:** built `three-tier/`: a VCN with one public and two private subnets, a load balancer, an instance pool of app VMs that autoscales on CPU, MySQL HeatWave, and a Bastion.
- **Why:** this is the standard shape of a production web app. Only the load balancer faces the internet, the app tier is private and scalable, and the data tier is the most isolated.
- **Learned:**
  - **VCN** = a private network. **Subnets are regional** (they span every availability domain).
  - **Internet Gateway** (inbound/outbound for public subnets), **NAT Gateway** (outbound only for private subnets), **Service Gateway** (reach OCI services such as Object Storage and package repos without the internet).
  - **Availability Domains** are data centres in a region. **Fault Domains** are separate hardware groups inside one. Many regions have a single AD, so spreading VMs across 3 fault domains provides HA there.
  - Autoscaling has three parts: **Instance Configuration** (the template) → **Instance Pool** (the group) → **Autoscaling Configuration** (the CPU rules).
  - **Bastion service** = managed, time-limited SSH sessions, so no VM ever needs a public IP.

### Step 5: Network security
- **Did:** created one NSG per tier (`lb-nsg`, `app-nsg`, `db-nsg`) whose rules reference each other, and stripped the VCN's default security list.
- **Why:** the default security list allows SSH from the whole internet. NSGs that reference other NSGs keep working when autoscaling adds VMs with new IPs.
- **Learned:** **NSG** = firewall attached to a resource's network card. **Security List** = firewall attached to a subnet. Both apply (they add together), so we left the subnet list nearly empty and let the NSGs decide.

### Step 6: HTTPS everywhere
- **Did:** added a TLS listener on 443 with a certificate on the load balancer, and turned port 80 into a 301 redirect to 443.
- **Why:** browsers flag plain HTTP, and credentials or cookies must never cross the internet unencrypted.
- **Learned:** TLS terminates at the load balancer, and traffic inside the private VCN to the VMs is plain HTTP. LB certificates are **immutable**, so the certificate name includes a hash of the cert and a renewal creates a new one before the old is removed (no downtime). With no domain yet, a self-signed cert is generated (encrypted, but the browser warns).

### Step 7: The website grows
- **Did:** redesigned the page (editorial light theme, motion), added SVG architecture diagrams, and split it into Home / Architecture / About with a shared `style.css`. The home page fits one screen with no scrolling.
- **Why:** a real site has several pages and shared styles, and the diagrams document the infrastructure.
- **Learned:** Terraform `for_each` over `fileset()` uploads every `*.html` and `*.css` with the right `content_type`, so adding a page is just adding a file. Relative links work between objects in the same bucket.

### Step 8: Compartments and access control
- **Did:** built `bootstrap/`, which creates the `coming-soon` and `three-tier` compartments, a `terraform-deployers` group, a policy scoped to those compartments, and a $1 budget alert on each.
- **Why:** running everything as the tenancy admin in the root compartment means one leaked key can do anything. Compartments plus a scoped policy limit the blast radius, and budgets catch surprise costs.
- **Learned:** see section 3. Resources live in compartments, users and groups live in the tenancy, and policies connect the two. IAM changes only work in the **home region**.

### Step 9: Connected and bootstrapped (first real apply)
- **Did:** wrote `~/.oci/config` from the Console's *Configuration file preview* and pointed `key_file` at the key in `~/.oci`. Confirmed the key's fingerprint matches the Console. Then applied `bootstrap/`: 2 compartments, group, policy, 2 budgets, 2 alert rules.
- **Why:** everything else needs a compartment to live in and an authenticated CLI to deploy from.
- **Learned:**
  - `oci iam region-subscription list` shows which region is the **home region**.
  - Right after a new API key or compartment is created, some calls fail with **`401-NotAuthenticated`** for a minute or two while it propagates. Re-running `terraform apply` finishes the job, and Terraform only creates what's still missing.
  - A separate SSH key for the servers (`~/.ssh/oci_three_tier`) keeps it apart from other keys (Git, other clouds).

### Step 10: Website deployed, and a capacity surprise
- **Did:** applied the website (5 objects), then the 3-tier stack.
- **Learned:**
  - `ObjectRead` lets anyone **list** the bucket. Switched to `ObjectReadWithoutList` and checked with `curl`: pages `200`, listing `404`.
  - A1 (ARM) VMs failed with **Out of host capacity** in a single-AD region, and the instance pool sat in *provisioning*. Switched to `VM.Standard.E2.1.Micro` (also Always Free, max 2 per tenancy) with `app_max_size = 2`. `shape_config` is only sent for `.Flex` shapes.
  - MySQL went to **FAILED** when NSGs were attached: the MySQL service needs its own policy to add its VNIC to NSGs in the compartment. Added the resource-principal statements to `bootstrap/` (see section 3).

### Step 11: Custom domain + Let's Encrypt
- **Did:** added an optional OCI **DNS zone** (`domain_name`) with `A` records for the apex and `www` pointing at the LB IP, and a **Let's Encrypt** certificate issued by Terraform with the `vancluever/acme` provider using a DNS-01 challenge on that zone.
- **Why:** a real certificate removes the browser warning, and Terraform renews it on any `apply` within 30 days of expiry.
- **Learned:**
  - The registrar must **delegate** the domain: set its nameservers to the four `nameservers` Terraform prints. Until then, nothing resolves.
  - Public resolvers cache "does not exist" answers for a while, so the ACME check queries the zone's **own** nameservers (`recursive_nameservers`).
  - LB certificates can't be edited, so a new cert gets a new name (`site-<hash>`) and replaces the old one with `create_before_destroy`.

### Step 12: Email sign-up saved to MySQL
- **Did:** added a sign-up form to the home page and a small Python API on each app VM (`three-tier/app/subscribe.py`) that writes to `site.subscribers` in MySQL. nginx serves the pages (proxied from the bucket) and forwards `/api/subscribe` to the API.
- **Why:** it makes the 3-tier stack real: browser → LB → app → database.
- **Learned:** validate in the browser **and** on the server (the same rules in both), rate-limit at nginx, cap the request size, use a hidden honeypot field against bots, and never return database errors to the client. `python3 terraform/modules/app-tier/app/test_subscribe.py` checks the validation rules.

### Step 13: Secrets in OCI Vault, delete protection
- **Did:** moved the DB password into **OCI Vault** (a vault, an HSM key and a secret). The app VMs read it at start-up as themselves (**instance principal**): `bootstrap/` adds a **dynamic group** matching every instance in the `three-tier` compartment and a policy that lets it `read secret-bundles` there. Also turned on **delete protection** for MySQL (`delete_protection`, default `true`). The load balancer has its own switch, `lb_delete_protection`, default `false` (see Step 16).
- **Why:** before, the password sat in the VMs' launch script, which any process on the VM can read from the instance metadata service. Now the VM holds only the secret's OCID.
- **Learned:** a dynamic group is a "group of machines": policies grant it permissions the same way as a user group. The `DEFAULT` vault type and the first 20 HSM key versions are Always Free. Deleting a vault is never instant: it's scheduled 7–30 days out.

### Step 14: Private bucket, folders and modules
- **Did:** made the website bucket **private** (`NoPublicAccess`); the app VMs read it through a read-only **pre-authenticated request** (objects only, no listing). Split the repo into `website/` and `terraform/`, and the 3-tier stack into **modules** (network, load-balancer, certificate, dns, app-tier, database, vault-secret, static-site).
- **Why:** nobody can fetch the pages except through the domain, and each module has one job, its own inputs and outputs, and can be read or reused alone.
- **Learned:** `moved { from = ..., to = module.x... }` blocks tell Terraform that a resource only changed address, so the running stack was split into modules with **zero** resources recreated (the plan only says "has moved to"). OCI Object Storage only accepts HTTPS, so there is no plain-HTTP path to deny; access is controlled by IAM policies and PARs, not bucket policies.

### Step 15: Central logs
- **Did:** added `modules/logging`: an OCI Logging log group with the load balancer's access and error logs, and a custom log fed by the Oracle Cloud Agent on each app VM (nginx, boot script, sign-up API).
- **Why:** one place to see requests, errors and app output without SSH.
- **Learned:** the agent's *Custom Logs Monitoring* plugin tails files listed in a unified agent configuration, aimed at a dynamic group that needs `use log-content`. The first 10 GB/month are free.

### Step 16: Live, and two lessons from the last mile
- **Did:** the app VMs failed their health checks for 10+ minutes. The serial console showed the kernel **OOM-killed `dnf`** on the 1 GB micro VMs while it read ~400 MB of repo metadata, so the boot script stopped before nginx. Fixed by creating a **2 GB swap file** first and enabling only the BaseOS and AppStream repos. The next VMs booted in ~10 minutes and the site went live: all pages 200, HTTP → HTTPS, sign-up saved to MySQL with the password read from Vault.
- **Learned:**
  - When a VM never gets healthy, read its **console history** (Compute → Instance → Console history, or `oci compute console-history capture`) before guessing.
  - DNS delegation is only as good as the parent's nameservers. The free parent zone had the delegation on one of its listed servers, two others answered NXDOMAIN with the **same SOA serial**, so they would never re-sync, and one listed server didn't exist. Public resolvers cached the NXDOMAIN, and Let's Encrypt can't validate either. Diagnose with `dig +norec NS <domain> @<each parent nameserver>`; fixing it is up to the parent zone's operator (or a different domain).
  - Until DNS works, `/etc/hosts` (`<LB IP> example.com www.example.com`) shows the real site on one machine, with the self-signed certificate warning.
  - **LB delete protection blocks backend removal**: with it on, OCI refuses to delete a backend while a listener uses the backend set, so the instance pool left dead backends behind after VMs were replaced, and the backend set showed `CRITICAL`. LB protection is now a separate `lb_delete_protection` (default off); MySQL keeps `delete_protection` (default on). Stale backends were removed with `oci lb backend delete`.

### Where this goes next
1. **CDN** in front of the LB (section 7).
2. **Remote state:** store `terraform.tfstate` in a private Object Storage bucket so it isn't only on one laptop.
3. **CI/CD:** run `terraform plan` on pull requests and `apply` on merge, using the least-privilege deployer user.
4. **Least-privilege DB user:** a dedicated user with `INSERT` on `site.subscribers` instead of `admin`, also stored in Vault.
5. **Alarms:** Monitoring alarms (LB unhealthy backends, high CPU) sent to email.
6. **WAF** on the load balancer for common attack filtering.

---

## 2. Access OCI from a local machine

```bash
brew install oci-cli
oci setup config          # asks for user OCID, tenancy OCID, region; creates ~/.oci/oci_api_key.pem
```

- **User OCID:** Console → profile icon → My profile → OCID
- **Tenancy OCID:** profile icon → Tenancy → OCID
- **Region:** the region shown top-right in the Console (e.g. `eu-frankfurt-1`)
- Upload the **public** key: My profile → API keys → Add API key → paste `~/.oci/oci_api_key_public.pem`

```bash
oci os ns get             # prints the tenancy namespace = connected
```

```mermaid
flowchart LR
  mac["Local machine<br/>~/.oci/config + private key"] -- "signed API calls" --> api["OCI API<br/>(region endpoint)"]
  console["OCI Console"] -. "public key uploaded once" .-> api
  tf["terraform / oci CLI"] --> mac
```

Keep `~/.oci/oci_api_key.pem` at `chmod 600` and never share it. Turn on **MFA** for Console logins.

---

## 3. Bootstrap: compartments and access (`terraform/bootstrap/`)

### How OCI access control fits together

- **Tenancy:** the whole account. Also the *root compartment*.
- **Compartment:** a folder for **resources** and a permission boundary. Holds the VCN, subnets, NSGs, LB, VMs, database, buckets.
- **Users and groups:** live at tenancy level (in an Identity Domain), **not** inside compartments.
- **Policy:** the link. It says *who* (a group) can do *what* (verbs on resources) *where* (a compartment).

```
Allow group terraform-deployers to manage all-resources in compartment three-tier
```

```mermaid
flowchart TB
  root["Tenancy (root compartment)"]
  root --> cs["Compartment: coming-soon<br/>bucket + pages"]
  root --> tt["Compartment: three-tier<br/>VCN, LB, VMs, MySQL, Bastion"]
  root --- pol["Policy (in root):<br/>manage all-resources in coming-soon / three-tier"]
  user["User: terraform<br/>(API key)"] --> grp["Group: terraform-deployers"]
  grp --- pol
  bud["Budgets: $1/month each<br/>email at 100%"] -.-> cs & tt
```

The policy also lets the **MySQL service itself** attach its network card to NSGs in each compartment (without this, a DB system with `nsg_ids` fails to create):

```
Allow any-user to {NETWORK_SECURITY_GROUP_UPDATE_MEMBERS} in compartment three-tier
  where all {request.principal.type='mysqldbsystem', request.resource.compartment.id='<compartment OCID>'}
Allow any-user to {VNIC_CREATE, VNIC_UPDATE, VNIC_ASSOCIATE_NETWORK_SECURITY_GROUP, VNIC_DISASSOCIATE_NETWORK_SECURITY_GROUP} in compartment three-tier
  where all {...same condition...}
```

For the app VMs, bootstrap also creates a **dynamic group** (`three-tier-app-instances`: every instance in the `three-tier` compartment) and a policy that lets it read secrets there. That's how a VM reads the DB password from OCI Vault without any stored credentials:

```
Allow dynamic-group three-tier-app-instances to read secret-bundles in compartment three-tier
```

A user can be in several groups and gets their combined access. Different groups can get different access to the same compartment (for example `read all-resources` vs `manage mysql-family`).

### Run it

```bash
cd terraform/bootstrap
cp terraform.tfvars.example terraform.tfvars   # tenancy OCID, HOME region, alert email
terraform init && terraform apply              # as a tenancy admin
```

Copy the printed `compartment_ocids` into `compartment_ocid` in `../site/terraform.tfvars` and `../three-tier/terraform.tfvars`.

**Least privilege:** create a user `terraform` (Identity & Security → Domains → Default → Users), upload a new API key for it, put its OCID in `deployer_user_ocids` and `apply` again. Use that user's key for the other folders. It can manage everything in the two compartments and nothing else.

Notes:
- `home_region` must be the tenancy's **home region** (Console → Tenancy details), even when deploying elsewhere.
- If the policy rejects the group name, write it as `'Default'/'terraform-deployers'`.
- Destroy the other folders first: a compartment can only be deleted when it's empty.

---

## 4. Website (`website/` + `terraform/site/`)

```mermaid
flowchart LR
  dev["Local machine<br/>terraform apply"] -- "upload *.html + style.css" --> bucket[("Object Storage<br/>private bucket")]
  vm["App VMs (nginx)"] -- "read-only pre-authenticated request" --> bucket
  user["Visitor"] -- "HTTPS via the load balancer" --> vm
```

```bash
cd terraform/site
cp terraform.tfvars.example terraform.tfvars   # region + coming-soon compartment OCID
terraform init && terraform apply              # uploads every *.html / *.css in website/
```

- The bucket is **private**: its object URLs return 404. Visitors get the pages through the domain; the app VMs fetch them with a read-only pre-authenticated request (created in `terraform/modules/app-tier`, expiry `site_par_expires`).
- Launch date: `LAUNCH` in the `<script>` of `website/index.html`.
- New page: add an `.html` file in `website/` and a link in each page's `<nav>`. Terraform uploads it automatically.
- Re-run `terraform apply` after any edit.

---

## 5. 3-tier stack (`terraform/three-tier/`)

### Architecture

```mermaid
flowchart TB
  user(["Visitors"]) -- "DNS: example.com → LB IP" --> dns["OCI DNS zone"]
  user -- "HTTPS 443<br/>(80 → 301 → 443)" --> igw["Internet Gateway"]

  subgraph comp["Compartment: three-tier"]
  subgraph vcn["VCN 10.0.0.0/16"]
    subgraph pub["Public subnet 10.0.1.0/24"]
      lb["Load Balancer (flexible, 10 Mbps)<br/>Let's Encrypt cert · TLS terminates here · lb-nsg"]
    end
    subgraph app["App subnet 10.0.2.0/24 (private)"]
      vm1["App VM · FD-1 · app-nsg<br/>nginx + sign-up API"]
      vm2["App VM · FD-2 · app-nsg<br/>nginx + sign-up API"]
      bastion["Bastion"]
    end
    subgraph db["DB subnet 10.0.3.0/24 (private)"]
      mysql[("MySQL HeatWave · db-nsg")]
    end
    nat["NAT Gateway"]
    sgw["Service Gateway"]
  end
  end

  igw --> lb
  lb -- "HTTP 80" --> vm1 & vm2
  vm1 & vm2 -- "3306" --> mysql
  bastion -. "SSH 22" .-> vm1
  vm1 & vm2 -. "package updates" .-> nat
  vm1 & vm2 -. "pages from the bucket,<br/>DB password from Vault" .-> sgw
  admin(["Admin (admin_cidr only)"]) -. "managed SSH session" .-> bastion
```

### Three kinds of "security", three different jobs

| | Controls | Attached to | In this repo |
|---|---|---|---|
| **IAM policy** | Who can create, change or delete resources | Groups (lives in the root compartment) | `bootstrap/` |
| **NSG** | Which traffic reaches a resource | A resource's network card (LB, VM, DB) | `lb-nsg`, `app-nsg`, `db-nsg` |
| **Security List** | Which traffic enters a subnet | A subnet | Default list stripped to egress + ICMP |

Where the NSGs are attached (created in `modules/network`, passed in as `nsg_id`):
- **Load Balancer** (`modules/load-balancer`): `network_security_group_ids = [var.nsg_id]`
- **App VMs** (`modules/app-tier`, instance configuration): `create_vnic_details { nsg_ids = [var.nsg_id] }`
- **MySQL** (`modules/database`): `nsg_ids = [var.nsg_id]`

```mermaid
flowchart LR
  internet(("0.0.0.0/0")) -- "80, 443" --> lbn["lb-nsg"]
  lbn -- "80" --> appn["app-nsg"]
  appsub(("app subnet<br/>(Bastion)")) -- "22" --> appn
  appn -- "3306, 33060" --> dbn["db-nsg"]
```

### Request flow

```mermaid
sequenceDiagram
  participant B as Browser
  participant LB as Load Balancer
  participant VM as App VM
  participant DB as MySQL
  participant OS as Object Storage
  B->>LB: http://example.com
  LB-->>B: 301 → https://example.com
  B->>LB: TLS handshake (Let's Encrypt cert on LB)
  B->>LB: GET / (encrypted)
  LB->>VM: GET / (HTTP, inside private VCN)
  VM->>OS: nginx fetches index.html from the bucket
  VM-->>B: 200 HTML (via LB, encrypted)
  B->>LB: POST /api/subscribe {email}
  LB->>VM: nginx (rate limit, 1 KB cap) → API on 127.0.0.1:8080
  VM->>DB: INSERT IGNORE INTO site.subscribers
  VM-->>B: 200 "Thanks! You're on the list." (via LB)
```

### Deploy

1. Run `terraform/bootstrap/` (section 3) and copy the `three-tier` compartment OCID.
2. `cd terraform/three-tier && cp terraform.tfvars.example terraform.tfvars` and fill it in (`curl -s ifconfig.me` plus `/32` for `admin_cidr`; for `ssh_public_key` create a dedicated key with `ssh-keygen -t ed25519 -f ~/.ssh/oci_three_tier` and paste `~/.ssh/oci_three_tier.pub`).
3. `terraform init && terraform apply` (MySQL takes ~10-15 min).
4. With `domain_name` set: copy the printed `nameservers` to the domain registrar, wait for the delegation, and `apply` again if the certificate step failed.
5. Open `app_url`, send the sign-up form, and check the row in MySQL (next paragraph).

SSH to an app VM: Console → Bastion → `threetierbastion` → Create session → *Managed SSH* → pick an instance → copy the command. From there, `mysql -h <db_private_ip> -u admin -p -e 'SELECT * FROM site.subscribers'` shows the sign-ups. On the VM, `journalctl -u subscribe` shows the API log and `curl localhost/healthz` the health check.

### Look at the database

MySQL has no public endpoint, so go through the Bastion to an app VM and query from there (the VM reads the password from Vault itself):

```bash
cd terraform/three-tier
oci bastion session create-managed-ssh --bastion-id "$(terraform output -raw bastion_id)" \
  --target-resource-id <app instance OCID> --target-private-ip <its private IP> --target-os-username opc \
  --ssh-public-key-file ~/.ssh/oci_three_tier.pub --session-ttl 1800
# when ACTIVE, Console -> Bastion -> the session -> "Copy SSH command", or:
ssh -i ~/.ssh/oci_three_tier -o ProxyCommand="ssh -i ~/.ssh/oci_three_tier -W %h:%p -p 22 <session OCID>@host.bastion.<region>.oci.oraclecloud.com" opc@<private IP>
# on the VM:
sudo -u subscribe env $(sudo cat /etc/subscribe.env | xargs) python3 -c 'import sys; sys.path.insert(0,"/opt/subscribe"); import subscribe as s, os; s.PASSWORD=s.vault_secret(os.environ["DB_SECRET_ID"]); c=s.db("site").cursor(); c.execute("SELECT id,email,created_at FROM subscribers ORDER BY id"); [print(*r) for r in c]'
```

To remove one address, run the same command with `c.execute("DELETE FROM subscribers WHERE email = %s", ("name@example.com",))` instead of the `SELECT` (parameterised, so only that exact address matches). Deleted ids are not reused.

Close the session when done (`oci bastion session delete --session-id <session OCID>`); otherwise it expires after `--session-ttl`.

The Bastion only accepts sessions from `admin_cidr`; if your public IP changed, update it and `apply`.

### Logs

| Log (group `three-tier-logs`) | Contents |
|---|---|
| `lb-access` | every request: time, client IP, path, status, latency |
| `lb-error` | LB errors, e.g. failing backends |
| `app-vms` | nginx access/error, `/var/log/cloud-init-output.log`, `/var/log/subscribe.log` (field `tailed_path` says which) |

- **Console:** Observability & Management → Logging → Log Search → compartment `three-tier`, log group `three-tier-logs`.
- **CLI:** `oci logging-search search-logs --search-query 'search "<compartment-ocid>/<log-group-ocid>" | sort by datetime desc' --time-start <ISO time> --time-end <ISO time>`
- **Before the agent runs** (a VM that won't boot): Compute → Instance → Console history shows the boot output.

### Gotchas
- `401-NotAuthenticated` right after creating an API key or compartment: wait a minute and re-run. It's propagation delay, not a wrong key.
- `admin_cidr` is the admin's current public IP. If that IP changes (new network, ISP reconnect), update it and `apply`, or the Bastion refuses the session.
- `Out of host capacity` on A1: no free ARM capacity in that AD. Retry later, or set `app_shape = "VM.Standard.E2.1.Micro"` with `app_max_size = 2` (still free).
- MySQL `FAILED` with an authorization message: the MySQL resource-principal statements are missing from the policy (re-apply `bootstrap/`). Delete the failed DB system before retrying.
- Let's Encrypt fails with `NXDOMAIN`: the domain isn't delegated to the OCI nameservers yet, **on every parent nameserver**. Check each one with `dig +norec NS example.com @<parent nameserver>`, then `apply` again. Until then, apply with `-var letsencrypt=false` so Terraform doesn't burn Let's Encrypt attempts (5 failures per hour).
- App VMs never turn healthy: read the boot output in the instance's **console history**. On 1 GB micro VMs an `Out of memory: Killed process (dnf)` there means the swap step didn't run.
- `terraform destroy` fails on MySQL while `delete_protection = true` (and on the LB if you turned on `lb_delete_protection`): set it to `false`, `apply`, then destroy.
- Backend set `CRITICAL` with backends whose IPs no VM has: leftovers from replaced VMs. Remove them with `oci lb backend delete --load-balancer-id <id> --backend-set-name app --backend-name <ip>:80`. If that says `[DeleteProtection]`, `lb_delete_protection` is on. The vault is scheduled for deletion (7–30 days), not removed at once.
- The API log says `NotAuthorizedOrNotFound` reading the secret: the dynamic group or its policy is missing or still propagating. Re-apply `bootstrap/`; systemd keeps retrying the API every 10 s.
- `terraform destroy` removes the whole stack. The compartment stays (it belongs to `bootstrap/`).
- `terraform.tfstate` still contains the DB password (Terraform sets it on MySQL and writes the secret) and the certificate private keys. It's git-ignored, so keep it that way; for a team, keep state in a private, encrypted Object Storage bucket.

---

## 6. HTTPS certificate and custom domain

All browser traffic is HTTPS: port 80 only answers with a 301 redirect to 443. The certificate is chosen in this order:

1. **Let's Encrypt (recommended):** Terraform creates the DNS zone, the records and a trusted certificate.

   ```hcl
   # terraform/three-tier/terraform.tfvars
   domain_name = "example.com"
   letsencrypt = true
   acme_email  = "admin@example.com"
   ```

   - `terraform apply` creates the OCI DNS zone and `A` records (`example.com`, `www.example.com` → LB IP) and prints `nameservers`.
   - At the domain registrar, replace the nameservers with those four. `dig NS example.com +short` shows when it's live.
   - The ACME provider proves ownership with a `TXT` record in the zone (DNS-01), using the same `~/.oci/config` key. The cert covers the apex and `www`.
   - Renewal: any `apply` within 30 days of expiry gets a new cert and swaps it on the LB.
   - Testing? Point `acme_server_url` at the Let's Encrypt **staging** URL first to avoid the production rate limits.

2. **Your own certificate files:** set `tls_cert_file` / `tls_key_file` to the PEM files.
3. **Nothing set:** a self-signed certificate. Encrypted, but the browser warns.

For encryption all the way to the VMs, add `ssl_configuration` to the backend set and serve TLS from nginx.

---

## 7. CDN and a private load balancer

OCI has no built-in CDN. The usual setups:

| Option | How | Notes |
|---|---|---|
| **Cloudflare** (recommended) | Domain DNS on Cloudflare, proxied to the LB IP or bucket | Free tier: caching, HTTPS, DDoS protection |
| Akamai | Via OCI Marketplace | Enterprise, paid |
| OCI WAF | `oci_waf_web_app_firewall` on the LB | Filtering only, **no caching** |

**Private load balancer:** set `is_private = true` and place it in a private subnet. It then has no public IP, so something public must reach it:

```mermaid
flowchart LR
  user(["Visitors"]) -- HTTPS --> cf["Cloudflare edge<br/>(CDN + TLS)"]
  cf -- "Cloudflare Tunnel<br/>(outbound from VCN)" --> cfd["cloudflared VM<br/>private subnet"]
  cfd --> plb["Private LB<br/>is_private = true"]
  plb --> vms["App VMs"]
  vms --> db[("MySQL")]
```

- **Cloudflare Tunnel:** a small `cloudflared` VM connects *outbound* through the NAT gateway. Nothing in the VCN has a public IP and no inbound 443 is opened. Needs a domain on Cloudflare.
- **Public Network Load Balancer → private LB:** keeps the L7 load balancer private. No caching.

This repo keeps the load balancer **public** (in the public subnet). The above is for reference.
