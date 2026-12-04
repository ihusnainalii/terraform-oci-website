# Coming-soon page on Oracle Cloud (OCI) with Terraform

`index.html` is uploaded to a public **Object Storage** bucket (OCI's S3). No servers, fits in Always Free.

## 1. Access OCI from your Mac

OCI uses an **API signing key** (not access key/secret like AWS).

```bash
brew install oci-cli
oci setup config          # asks for user OCID, tenancy OCID, region; generates ~/.oci/oci_api_key.pem
```

- **User OCID**: Console → profile icon (top right) → My profile → OCID
- **Tenancy OCID**: profile icon → Tenancy → OCID
- Upload the **public** key: My profile → API keys → Add API key → Paste `~/.oci/oci_api_key_public.pem`

Check it works:

```bash
oci os ns get             # prints your Object Storage namespace
```

Terraform reads the same `~/.oci/config` file, so nothing else is needed.

## 2. Deploy

```bash
cp terraform.tfvars.example terraform.tfvars   # put your region + tenancy OCID in it
terraform init
terraform plan
terraform apply
```

`terraform apply` prints `url` — open it. Edit `index.html` and re-run `apply` to update. `terraform destroy` removes everything.

**Limits of this approach:** the URL is the long `objectstorage.<region>.oraclecloud.com/...` one. For a custom domain with HTTPS, put Cloudflare (free) or an OCI Load Balancer in front of it.

## 3. AWS 3-tier → OCI mapping

| Concept | AWS | OCI |
|---|---|---|
| Account | Account / Organization | **Tenancy** |
| Resource grouping + IAM boundary | Accounts / tags | **Compartments** |
| Zones | Availability Zones | **Availability Domains** (+ Fault Domains; many regions have 1 AD, so spread over 3 FDs) |
| Network | VPC | **VCN** |
| Subnet | Subnet (per AZ) | Subnet (**regional**: spans all ADs) |
| Internet | Internet Gateway | Internet Gateway |
| Private egress | NAT Gateway | NAT Gateway |
| Reach S3 privately | VPC Gateway Endpoint | **Service Gateway** |
| Firewall per instance | Security Group | **Network Security Group (NSG)** |
| Firewall per subnet | NACL | **Security List** |
| L7 load balancer | ALB | **Load Balancer** (flexible shape) |
| L4 load balancer | NLB | Network Load Balancer |
| VM | EC2 | **Compute Instance** |
| Auto Scaling | Launch Template + ASG | **Instance Configuration + Instance Pool + Autoscaling Config** |
| Managed DB | RDS MySQL / Postgres | **MySQL HeatWave** / OCI Database with PostgreSQL / Autonomous DB |
| Object storage | S3 | Object Storage |
| DNS | Route 53 | OCI DNS |
| TLS certs | ACM | Certificates |
| Secrets / keys | Secrets Manager / KMS | **Vault** |
| SSH jump box | Bastion EC2 / SSM | **Bastion service** |
| Metrics / logs | CloudWatch | Monitoring + Logging |
| Terraform | `hashicorp/aws` | `oracle/oci` |

### The 3-tier layout on OCI

```
Internet
   │
[Internet Gateway]
   │
┌─ VCN 10.0.0.0/16 ─────────────────────────────────────────────┐
│  Public subnet 10.0.1.0/24     → Load Balancer  (NSG: 443 from 0.0.0.0/0)
│        │
│  Private subnet 10.0.2.0/24    → App VMs in an Instance Pool
│        │                         (NSG: 8080 from LB NSG only)
│        │                         egress via NAT Gateway, OCI services via Service Gateway
│        │
│  Private subnet 10.0.3.0/24    → MySQL HeatWave / Autonomous DB
│                                  (NSG: 3306 from app NSG only)
└───────────────────────────────────────────────────────────────┘
SSH to private VMs: OCI Bastion service (no public IPs on app/db)
```

In Terraform terms, the resource chain is:

1. `oci_identity_compartment` – a home for the project
2. `oci_core_vcn`, `oci_core_internet_gateway`, `oci_core_nat_gateway`, `oci_core_service_gateway`
3. `oci_core_route_table` ×2 (public → IGW, private → NAT + SGW)
4. `oci_core_subnet` ×3 (public has `prohibit_public_ip_on_vnic = false`, private ones `true`)
5. `oci_core_network_security_group` + `..._security_rule` per tier (LB → app → DB)
6. `oci_core_instance_configuration` → `oci_core_instance_pool` → `oci_autoscaling_auto_scaling_configuration`
7. `oci_load_balancer_load_balancer` + `_backend_set` + `_listener` (instance pool attaches itself via `load_balancers {}`)
8. `oci_mysql_mysql_db_system` (or `oci_database_autonomous_database`)

**Always Free** covers a real version of this: 1 flexible Load Balancer (10 Mbps), Ampere A1 VMs (4 OCPU / 24 GB total), 2 Autonomous Databases, 20 GB Object Storage.

## 4. Deploy the 3-tier stack (`three-tier/`)

Everything above is built in [`three-tier/main.tf`](three-tier/main.tf): VCN + 3 subnets, IGW/NAT/Service Gateway, NSGs (LB → app → DB), a flexible Load Balancer, an auto-scaled Instance Pool of Oracle Linux 9 VMs running nginx ([`cloud-init.sh`](three-tier/cloud-init.sh)), MySQL HeatWave, and a Bastion. Defaults fit Always Free.

1. Console → Identity → Compartments → **Create** `three-tier` and copy its OCID (keeps it separate and easy to clean up).
2. `cd three-tier && cp terraform.tfvars.example terraform.tfvars` and fill it in (`curl -s ifconfig.me` gives your IP for `admin_cidr`).
3. `terraform init && terraform apply` (MySQL takes ~10-15 min).
4. Open `app_url` and refresh: the hostname changes as the LB round-robins between VMs.

SSH to an app VM (no public IPs): Console → Bastion → `threetierbastion` → Create session → *Managed SSH* → pick an instance → copy the SSH command it gives you. From there, `mysql -h <db_private_ip> -u admin -p` proves the app → DB path.

**Gotchas**
- `Out of host capacity` on A1 = free ARM capacity is gone in that AD. Retry later, or set `app_shape = "VM.Standard.E4.Flex"` (paid, ~cents/hour).
- HTTP only. For HTTPS add a certificate (`oci_load_balancer_certificate` or the Certificates service) and a 443 listener.
- `terraform destroy` removes it all. The compartment stays; delete it in the Console if you want.
