# Oracle Cloud (OCI) with Terraform: coming-soon site + 3-tier stack

Three Terraform folders. Run `bootstrap/` once first, then the other two in any order:

| Folder | What it builds | Cost |
|---|---|---|
| `bootstrap/` | Compartments, least-privilege group + policy, budget alerts (run once, as admin) | Free |
| `/` (root) | Animated 3-page site (`index.html`, `architecture.html`, `about.html` + `style.css`) in a public Object Storage bucket | Always Free |
| `three-tier/` | HTTPS Load Balancer → auto-scaled app VMs → private MySQL, inside one VCN | Always Free defaults |

---

## 1. Access OCI from your Mac

OCI uses an **API signing key** (a key pair), not an access key + secret like AWS.

```bash
brew install oci-cli
oci setup config          # asks for user OCID, tenancy OCID, region; creates ~/.oci/oci_api_key.pem
```

- **User OCID**: Console → profile icon → My profile → OCID
- **Tenancy OCID**: profile icon → Tenancy → OCID
- Upload the **public** key: My profile → API keys → Add API key → paste `~/.oci/oci_api_key_public.pem`

```bash
oci os ns get             # works = you're connected
```

Terraform reads the same `~/.oci/config`, so nothing else is needed.

```mermaid
flowchart LR
  mac["Your Mac<br/>~/.oci/config + private key"] -- "signed API calls" --> api["OCI API<br/>(region endpoint)"]
  console["OCI Console"] -. "you upload the public key once" .-> api
  tf["terraform / oci CLI"] --> mac
```

---

## 1b. Bootstrap: compartments + access (run once)

A **compartment** is a folder for resources *and* a permission boundary (like an AWS account in an Organization). Everything else is built inside one.

```mermaid
flowchart TB
  root["Tenancy (root compartment)"]
  root --> cs["Compartment: coming-soon"]
  root --> tt["Compartment: three-tier"]
  root --- pol["Policy (in root):<br/>Allow group terraform-deployers to<br/>manage all-resources in compartment coming-soon / three-tier"]
  grp["Group: terraform-deployers"] --- pol
  user["User: terraform<br/>(API key on your Mac)"] --> grp
  bud["Budgets: $1/month each<br/>email alert at 100%"] -.-> cs & tt
```

```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars   # tenancy OCID, HOME region, alert email
terraform init && terraform apply              # as a tenancy admin
```

It prints `compartment_ocids`. Paste each one into `compartment_ocid` in `../terraform.tfvars` and `../three-tier/terraform.tfvars`.

**Least privilege (recommended):** create a user called `terraform` (Identity & Security → Domains → Default → Users) and upload a *new* API key for it. Add its OCID to `deployer_user_ocids` and `apply` again. Then switch `~/.oci/config` to that user's key for the other two folders. It can manage everything inside the two compartments and nothing else (no IAM, billing or other projects), so a leaked key has a small blast radius. Keep your admin login for the Console, with **MFA** on.

Notes:
- IAM changes only work in your **home region** (Console → Tenancy details). `home_region` must be that region, even if you deploy elsewhere.
- If your tenancy rejects the group name in the policy, change it to `'Default'/'terraform-deployers'`.
- `terraform destroy` here removes the compartments only when they're empty, so destroy the other two folders first.

---

## 2. Coming-soon page (root folder)

```mermaid
flowchart LR
  dev["Your Mac<br/>terraform apply"] -- "upload *.html + style.css" --> bucket[("Object Storage<br/>public bucket")]
  user["Visitor"] -- "HTTPS GET" --> bucket
```

```bash
cp terraform.tfvars.example terraform.tfvars   # region + tenancy OCID
terraform init && terraform apply              # prints the page URL
```

Edit any page (launch date is `LAUNCH` in `index.html`), then re-run `terraform apply`. To add a page, drop a new `.html` file in the root and add it to the `<nav>` in each page; Terraform uploads every `*.html` and `*.css` automatically. The bucket URL is already HTTPS. For your own domain on HTTPS, see section 5 (CDN).

---

## 3. 3-tier stack (`three-tier/`)

### Architecture

```mermaid
flowchart TB
  user(["Visitors"]) -- "HTTPS 443<br/>(80 → 301 → 443)" --> igw["Internet Gateway"]

  subgraph vcn["VCN 10.0.0.0/16"]
    subgraph pub["Public subnet 10.0.1.0/24"]
      lb["Load Balancer (flexible, 10 Mbps)<br/>TLS terminates here"]
    end
    subgraph app["App subnet 10.0.2.0/24 (private)"]
      vm1["App VM · FD-1<br/>nginx"]
      vm2["App VM · FD-2<br/>nginx"]
      vm3["App VM · FD-3<br/>(autoscale, CPU > 70%)"]
      bastion["Bastion service"]
    end
    subgraph db["DB subnet 10.0.3.0/24 (private)"]
      mysql[("MySQL HeatWave")]
    end
    nat["NAT Gateway"]
    sgw["Service Gateway"]
  end

  igw --> lb
  lb -- "HTTP 80" --> vm1 & vm2
  lb -.-> vm3
  vm1 & vm2 -- "3306" --> mysql
  bastion -. "SSH 22" .-> vm1
  vm1 & vm2 -. "package updates" .-> nat
  vm1 & vm2 -. "OCI services" .-> sgw
  admin(["You (admin_cidr only)"]) -. "managed SSH session" .-> bastion
```

### Firewall rules (Network Security Groups)

```mermaid
flowchart LR
  internet(("0.0.0.0/0")) -- "80, 443" --> lbn["lb-nsg"]
  lbn -- "80" --> appn["app-nsg"]
  appsub(("app subnet<br/>(Bastion)")) -- "22" --> appn
  appn -- "3306, 33060" --> dbn["db-nsg"]
```

Nothing else gets in: the VCN's default security list (which normally allows SSH from anywhere) is stripped to egress-only + ICMP path-MTU.

### Request flow (HTTPS)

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

1. Run `bootstrap/` (section 1b) and copy the `three-tier` compartment OCID.
2. `cd three-tier && cp terraform.tfvars.example terraform.tfvars` and fill it in (`curl -s ifconfig.me` + `/32` for `admin_cidr`).
3. `terraform init && terraform apply` (MySQL takes ~10-15 min).
4. Open `app_url`. Refresh: the hostname changes as the LB round-robins.

SSH to an app VM: Console → Bastion → `threetierbastion` → Create session → *Managed SSH* → pick an instance → copy the command. From there `mysql -h <db_private_ip> -u admin -p` proves app → DB.

### HTTPS certificate

All browser traffic is HTTPS: port 80 only answers with a `301` redirect to 443, and TLS terminates at the Load Balancer.

- **No domain yet (default)**: Terraform generates a **self-signed** cert. Traffic is encrypted, but the browser shows a warning.
- **Your own domain**: get a real cert and point Terraform at it:

  ```bash
  brew install certbot
  sudo certbot certonly --manual --preferred-challenges dns -d www.example.com
  # add the TXT record it shows at your DNS provider, then:
  ```
  ```hcl
  # terraform.tfvars
  tls_cert_file = "/etc/letsencrypt/live/www.example.com/fullchain.pem"
  tls_key_file  = "/etc/letsencrypt/live/www.example.com/privkey.pem"
  ```
  Then `terraform apply` and create an `A` record `www.example.com → <LB IP>`. Let's Encrypt certs last 90 days: renew, then `apply` again (the cert name follows its hash, so OCI swaps it without downtime).

LB → VM traffic stays HTTP inside the private VCN, the usual setup (same as AWS ALB → EC2). If you need end-to-end encryption, add `ssl_configuration` to the backend set and serve TLS from nginx.

The self-signed private key lives in `terraform.tfstate`. That file is git-ignored. Don't commit it.

### Gotchas
- `Out of host capacity` on A1 = no free ARM capacity in that AD. Retry later, or set `app_shape = "VM.Standard.E4.Flex"` (paid, cents/hour).
- `terraform destroy` removes everything except the compartment (delete that in the Console).

---

## 4. AWS → OCI cheat sheet

| Concept | AWS | OCI |
|---|---|---|
| Account | Account / Organization | **Tenancy** |
| Resource grouping + IAM boundary | Accounts / tags | **Compartments** |
| Zones | Availability Zones | **Availability Domains** + **Fault Domains** (many regions have 1 AD) |
| Network | VPC | **VCN** |
| Subnet | Per AZ | **Regional** (spans all ADs) |
| Internet / private egress | IGW / NAT GW | Internet Gateway / NAT Gateway |
| Reach S3 privately | VPC Gateway Endpoint | **Service Gateway** |
| Instance firewall | Security Group | **Network Security Group** |
| Subnet firewall | NACL | **Security List** |
| L7 / L4 load balancer | ALB / NLB | **Load Balancer** / Network Load Balancer |
| VM | EC2 | **Compute Instance** |
| Auto Scaling | Launch Template + ASG | **Instance Configuration + Instance Pool + Autoscaling Config** |
| Managed DB | RDS | **MySQL HeatWave** / PostgreSQL / Autonomous DB |
| Object storage | S3 | Object Storage |
| CDN | CloudFront | **none native**: Cloudflare / Akamai (see below) |
| DNS / TLS certs | Route 53 / ACM | OCI DNS / Certificates |
| Secrets / keys | Secrets Manager / KMS | **Vault** |
| SSH jump box | Bastion EC2 / SSM | **Bastion service** |
| Metrics / logs | CloudWatch | Monitoring + Logging |
| WAF | AWS WAF | OCI WAF (attaches to the LB) |

---

## 5. CloudFront and a private ALB on OCI

**OCI has no CloudFront.** The usual setups:

| Option | How | Notes |
|---|---|---|
| **Cloudflare** (recommended) | Point your domain's DNS at Cloudflare, proxy (orange cloud) to the LB IP or bucket | Free tier: CDN, caching, HTTPS, DDoS, WAF |
| Akamai | Through OCI Marketplace / Akamai directly | Enterprise, paid |
| OCI WAF | `oci_waf_web_app_firewall` on the LB | Firewall only, **no caching** |

**Private load balancer** (like an internal ALB behind CloudFront VPC origins): set `is_private = true` on `oci_load_balancer_load_balancer` and put it in a private subnet. It then has no public IP, so something public has to reach it:

```mermaid
flowchart LR
  user(["Visitors"]) -- HTTPS --> cf["Cloudflare edge<br/>(CDN + TLS)"]
  cf -- "Cloudflare Tunnel<br/>(outbound from VCN)" --> cfd["cloudflared VM<br/>private subnet"]
  cfd --> plb["Private LB<br/>is_private = true"]
  plb --> vms["App VMs"]
  vms --> db[("MySQL")]
```

- **Cloudflare Tunnel** (closest to CloudFront + private ALB): a small `cloudflared` VM in a private subnet connects *outbound* to Cloudflare through the NAT. Nothing in the VCN has a public IP and no inbound 443 is opened. Needs a domain on Cloudflare.
- **Public NLB → private LB**: a public Network Load Balancer forwards 443 to the private LB. No CDN, but the L7 LB stays private.
