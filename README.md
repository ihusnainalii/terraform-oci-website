# Oracle Cloud Infrastructure (OCI) with Terraform

A hands-on OCI project: a 3-page coming-soon website hosted on Object Storage, plus a full 3-tier web stack (load balancer → app servers → database), all built with Terraform and kept inside Always Free.

**Full history** of every step, problem and fix from the start: [docs/TRAIL.md](docs/TRAIL.md).

| Folder | What it builds | Run |
|---|---|---|
| `bootstrap/` | Compartments, deployer group + policy, budget alerts | Once, as tenancy admin |
| `/` (root) | Website (`index.html`, `architecture.html`, `about.html`, `style.css`) in a public bucket | Any time |
| `three-tier/` | VCN, HTTPS load balancer, auto-scaled app VMs, MySQL, Bastion | Any time |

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
cd bootstrap
cp terraform.tfvars.example terraform.tfvars    # tenancy_ocid, home_region, alert_email
terraform init
terraform plan                      # read it: 2 compartments, 1 group, 1 policy, 2 budgets
terraform apply                     # type "yes"; prints compartment_ocids
cd ..

# 4. Website
cp terraform.tfvars.example terraform.tfvars    # region + compartment_ocids["coming-soon"]
terraform init && terraform apply               # prints url → open it

# 5. 3-tier stack
cd three-tier
cp terraform.tfvars.example terraform.tfvars    # compartment_ocids["three-tier"], SSH key, admin IP, DB password
terraform init && terraform apply               # ~15 min (MySQL); prints app_url
```

Tear down in reverse: `three-tier/` → root → `bootstrap/` (`terraform destroy` in each).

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

### Where this goes next
1. **Apply it:** `terraform apply` in the root (website) and `three-tier/`, then confirm the site URL and the LB round-robin.
2. **Real domain + certificate:** Let's Encrypt cert on the LB, DNS records pointing at it (section 6).
3. **CDN** in front of the bucket and LB (section 7).
4. **Remote state:** store `terraform.tfstate` in a private Object Storage bucket so it isn't only on one laptop.
5. **CI/CD:** run `terraform plan` on pull requests and `apply` on merge, using the least-privilege deployer user.
6. **A real app tier:** replace the nginx demo page with an app that reads and writes MySQL. Keep the DB password in **OCI Vault**.
7. **Observability:** Monitoring alarms (LB unhealthy backends, high CPU) and Logging for LB access logs.
8. **WAF** on the load balancer for common attack filtering.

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

## 3. Bootstrap: compartments and access (`bootstrap/`)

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

A user can be in several groups and gets their combined access. Different groups can get different access to the same compartment (for example `read all-resources` vs `manage mysql-family`).

### Run it

```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars   # tenancy OCID, HOME region, alert email
terraform init && terraform apply              # as a tenancy admin
```

Copy the printed `compartment_ocids` into `compartment_ocid` in `../terraform.tfvars` and `../three-tier/terraform.tfvars`.

**Least privilege:** create a user `terraform` (Identity & Security → Domains → Default → Users), upload a new API key for it, put its OCID in `deployer_user_ocids` and `apply` again. Use that user's key for the other folders. It can manage everything in the two compartments and nothing else.

Notes:
- `home_region` must be the tenancy's **home region** (Console → Tenancy details), even when deploying elsewhere.
- If the policy rejects the group name, write it as `'Default'/'terraform-deployers'`.
- Destroy the other folders first: a compartment can only be deleted when it's empty.

---

## 4. Website (root folder)

```mermaid
flowchart LR
  dev["Local machine<br/>terraform apply"] -- "upload *.html + style.css" --> bucket[("Object Storage<br/>public bucket")]
  user["Visitor"] -- "HTTPS GET" --> bucket
```

```bash
cp terraform.tfvars.example terraform.tfvars   # region + coming-soon compartment OCID
terraform init && terraform apply              # prints the URL
```

- Launch date: `LAUNCH` in the `<script>` of `index.html`.
- New page: add an `.html` file in the root and a link in each page's `<nav>`. Terraform uploads it automatically.
- Re-run `terraform apply` after any edit.

---

## 5. 3-tier stack (`three-tier/`)

### Architecture

```mermaid
flowchart TB
  user(["Visitors"]) -- "HTTPS 443<br/>(80 → 301 → 443)" --> igw["Internet Gateway"]

  subgraph comp["Compartment: three-tier"]
  subgraph vcn["VCN 10.0.0.0/16"]
    subgraph pub["Public subnet 10.0.1.0/24"]
      lb["Load Balancer (flexible, 10 Mbps)<br/>TLS terminates here · lb-nsg"]
    end
    subgraph app["App subnet 10.0.2.0/24 (private)"]
      vm1["App VM · FD-1 · app-nsg"]
      vm2["App VM · FD-2 · app-nsg"]
      vm3["App VM · FD-3<br/>(autoscale, CPU > 70%)"]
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
  lb -.-> vm3
  vm1 & vm2 -- "3306" --> mysql
  bastion -. "SSH 22" .-> vm1
  vm1 & vm2 -. "package updates" .-> nat
  vm1 & vm2 -. "OCI services" .-> sgw
  admin(["Admin (admin_cidr only)"]) -. "managed SSH session" .-> bastion
```

### Three kinds of "security", three different jobs

| | Controls | Attached to | In this repo |
|---|---|---|---|
| **IAM policy** | Who can create, change or delete resources | Groups (lives in the root compartment) | `bootstrap/` |
| **NSG** | Which traffic reaches a resource | A resource's network card (LB, VM, DB) | `lb-nsg`, `app-nsg`, `db-nsg` |
| **Security List** | Which traffic enters a subnet | A subnet | Default list stripped to egress + ICMP |

Where the NSGs are attached in `three-tier/main.tf`:
- **Load Balancer:** `network_security_group_ids = [local.nsg.lb]`
- **App VMs** (instance configuration): `create_vnic_details { nsg_ids = [local.nsg.app] }`
- **MySQL:** `nsg_ids = [local.nsg.db]`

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
  B->>LB: http://ip
  LB-->>B: 301 → https://ip
  B->>LB: TLS handshake (certificate on LB)
  B->>LB: GET / (encrypted)
  LB->>VM: GET / (HTTP, inside private VCN)
  VM->>DB: query (MySQL, TLS by default)
  DB-->>VM: rows
  VM-->>LB: 200 HTML
  LB-->>B: 200 HTML (encrypted)
```

### Deploy

1. Run `bootstrap/` (section 3) and copy the `three-tier` compartment OCID.
2. `cd three-tier && cp terraform.tfvars.example terraform.tfvars` and fill it in (`curl -s ifconfig.me` plus `/32` for `admin_cidr`; for `ssh_public_key` create a dedicated key with `ssh-keygen -t ed25519 -f ~/.ssh/oci_three_tier` and paste `~/.ssh/oci_three_tier.pub`).
3. `terraform init && terraform apply` (MySQL takes ~10-15 min).
4. Open `app_url` and refresh: the hostname changes as the LB round-robins.

SSH to an app VM: Console → Bastion → `threetierbastion` → Create session → *Managed SSH* → pick an instance → copy the command. From there, `mysql -h <db_private_ip> -u admin -p` proves the app → DB path.

### Gotchas
- `401-NotAuthenticated` right after creating an API key or compartment: wait a minute and re-run. It's propagation delay, not a wrong key.
- `admin_cidr` is the admin's current public IP. If that IP changes (new network, ISP reconnect), update it and `apply`, or the Bastion refuses the session.
- `Out of host capacity` on A1: no free ARM capacity in that AD. Retry later, or set `app_shape = "VM.Standard.E4.Flex"` (paid, cents/hour).
- `terraform destroy` removes the whole stack. The compartment stays (it belongs to `bootstrap/`).
- `terraform.tfstate` contains the DB password and the self-signed key. It's git-ignored, so keep it that way.

---

## 6. HTTPS certificate

All browser traffic is HTTPS: port 80 only answers with a 301 redirect to 443.

- **No domain yet (default):** a self-signed certificate is generated. Traffic is encrypted, but the browser shows a warning.
- **Custom domain:**

  ```bash
  brew install certbot
  sudo certbot certonly --manual --preferred-challenges dns -d www.example.com
  ```
  Add the TXT record certbot shows at the DNS provider, then:
  ```hcl
  # three-tier/terraform.tfvars
  tls_cert_file = "/etc/letsencrypt/live/www.example.com/fullchain.pem"
  tls_key_file  = "/etc/letsencrypt/live/www.example.com/privkey.pem"
  ```
  Run `terraform apply` and create an `A` record `www.example.com → <LB IP>` (OCI DNS or any DNS provider). Let's Encrypt certs last 90 days: renew, then `apply` again.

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
