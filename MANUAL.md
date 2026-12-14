# Jumpbox Genesis Kit Manual

The **Jumpbox Genesis Kit** deploys a VM, with persistent users,
that can be used as a starting point for connecting to internal
VPC/VPN infrastructure inside the cloud.

The jumpbox contains a multitude of utilities useful for managing
and interacting with BOSH, Cloud Foundry, Concourse, and other
related components.

## Table of Contents

- [Base Parameters](#base-parameters)
- [Deployment Parameters](#deployment-parameters)
- [Cloud Configuration](#cloud-configuration)
- [Available Features](#available-features)
- [User Management](#user-management)
- [IaaS Configuration](#iaas-support)
  - [AWS Configuration](#aws-configuration)
  - [vSphere Configuration](#vsphere-configuration)
  - [OpenStack Configuration](#openstack-configuration)
  - [STACKIT Configuration](#stackit-configuration)
- [Available Addons](#available-addons)
- [Examples](#examples)
- [Troubleshooting](#troubleshooting)
- [Caveats](#caveats)
- [History](#history)

# Base Parameters

- `hostname` - Override the jumpbox hostname.  By default, the
  jumpbox VM will be named after the environment, with the suffix
  `-jumpbox` appended.

- `banner` - A login / MOTD banner to display to all users logging
  into the jumpbox over SSH.  Leave it unset and the login profile
  shows no banner of its own.

- `hosts` - A list of IP address / FQDN lines that should be
  appended to `/etc/hosts`, to override DNS or provide missing
  name records.

- `env_vars` - A map of custom environment variables to be set for
  all users on the jumpbox.  The keys of this map will be taken to
  be environment variable names.

- `bashrc` - Contents of a Bash script that will be executed for
  every user, on every SSH login.  Use with care.  Leave it unset and
  the login profile runs nothing extra.

- `one_time_setup` - Whether a new account is walked through the release's one-time setup the first time it logs in. Defaults to `true`, which is what you want on a jumpbox people log into by hand. The release asks the question on standard input without checking that the shell is interactive, so an account that has never had an interactive login will hang or misread a command sent over ssh. Set this to `false` when accounts on this jumpbox have to run commands over ssh before anyone signs into them.

- `users` - A list of users to create accounts for on the jumpbox.

  Each entry is a map with the account's `name`, its login `shell`, such as `/bin/bash` or `/bin/zsh`, and `ssh_keys`, the list of public keys that may log into the account. An entry can also set `sudo: false` to keep the account out of the sudoers group, because an entry without `sudo` gets sudo.

  Note that this kit does not support SSH accounts that are not authenticated via SSH keys; you cannot set up password-based user authentication.

- `users_file` - The path of a YAML file that holds the `users` list, relative to the root of the deployment repository, which is the directory that holds the environment files. The file holds the list itself, with no `users:` key above it and no `(( append ))` operator in it, and the kit loads it into `users`. A `users` list in the environment file replaces the file's list, even when it starts with `(( append ))`, so we set either `users` or `users_file` and not both.

## Deployment Parameters

- `jumpbox_disk_pool` - The persistent disk pool that the jumpbox
  VM will use.  This pool must exist in your cloud config.
  Defaults to `jumpbox`.

- `jumpbox_vm_type` - What type of VM to deploy.  This type must
  exist in your cloud config.  Defaults to `jumpbox`.

- `jumpbox_network` - What network to deploy the jumpbox into.
  This network must be defined in your cloud config.  Defaults to
  `jumpbox`.

- `availability_zones` - What BOSH HA availability zones to deploy
  to.  Since jumpbox deployments normally only consist of a single
  VM, this is not useful for high availability.  Defaults to `z1`.

# Cloud Configuration

By default, this kit uses the following VM types/networks/disk pools from your
Cloud Config. Feel free to override them in your environment, if you would
rather they use entities already existing in your Cloud Foundry:

```
params:
  jumpbox_network:   jumpbox
  jumpbox_disk_pool: jumpbox # should be at least 50GB
  jumpbox_vm_type:   jumpbox # VMs should have at least 1 CPU, and 2GB of memory
```

# Available Features

- `dev-tools` - By default, the developer build tools such as compilers and
  software development utilities (see [here](https://github.com/cloudfoundry/bosh-linux-stemcell-builder/blob/master/stemcell_builder/stages/dev_tools_config/assets/generate_dev_tools_file_list.sh) for list)
  won't be included on the jumpbox for security reasons.  If you'd like to
  have these included, use this feature.

- `bastion` - Dual-home a jumpbox, turning it into a _bastion_
  host that straddles two networks.

  Activating this feature also activates the following parameters:

  - `inside_network` - The name of the network to add a secondary,
    inside network interface.  This paremeter is **required**.

- `openvpn` - Provides an OpenVPN server, giving users access to
  the internal infrastructure without requiring an SSH session.
  Instead, users will be issued an X.509 identity certificate which
  will grant them access to connect to the VPN and access internal
  resources from their connecting device (usually their own
  workstation).

  The VPN server works with Tunnelblik, as well as various
  operating system vendor VPN client software.

  Activating this feature also activates the following parameters:

  - `vpn_client_routes` - A list of routes that should be routed
    across the VPN device, instead of the connected clients local
    default gateway.

    These must be specified in dotted-quad notation, i.e.:
    `192.168.0.0 255.255.255.0` (a /24).

  - `vpn_dns_servers` - A list of DNS servers that will be advertised
    to connecting VPN clients.  Most VPN client software will set
    these as the canonical system name resolvers while the VPN is
    connected.

  - `vpn_dns_search_domains` - A list of DNS search domains that will
    be advertised to connecting VPN clients.  This frees up
    clients from having to type the entire FQDN for name
    resolution to function properly.

  - `vpn_client_network` - A network pool from which to assign IP
    addresses to connected client endpoints.  This defaults to
    `172.31.255.0`, with a `/24` netmask (set separately).

    If the defaults conflict with other IP space you are using in
    your environment (home, work, or otherwise), you can override
    to use something more amenable.

    This value must not contain the `/x` CIDR mask, nor should it
    be accompanied by a dotted-quad network mask.

  - `vpn_client_netmask` - Netmask to use for the client pool.
    Defaults to `255.255.255.0` (a `/24` network with 254 hosts).

  - `vpn_min_tls_version` - The minimum TLS version that OpenVPN
    will require for transactions to proceed.  Defaults to `1.1`,
    but can be downgraded to allow TLS `1.0` or upgraded to
    require TLS `1.2`.
  
  - `vpn_iptables_forward` - iptables rules required for VPN traffic
    to flow properly. Automatically generated via `genesis new` however
    these can be modified or added to.

  - `vpn_external_ip` - External IP to set in the ovpn config for client
    access. Defaults to the IP address of the jumpbox but can be overridden
    if VPN traffic is routed via another address to the jumpbox.

  - `vpn_protocol` - Protocol to be used for VPN connections (`i.e. udp or tcp`).

  - `vpn_external_port` - Port to set in the ovpn config for client access.
    Defaults to 443 but can be overridden similar to the above IP parameter.

  - `vpn_compress` - Compression algorithm to be used for VPN connections (`i.e. auto, lzo, lz4, lz4-v2`).

  - `vpn_extra_configs` - List of additional OpenVPN server configuration options.

  - `vpn_extra_client_configs` - List of additional OpenVPN client configuration options.

- `wireguard` - Provides a WireGuard VPN endpoint on the jumpbox.
  Unlike OpenVPN, WireGuard uses base64 Curve25519 keypairs instead
  of X.509 certificates; peers (clients) are managed through
  vault-backed addons and take effect on redeploy via `wg syncconf`,
  which never interrupts established sessions.

  The wireguard BOSH release depends on the in-kernel WireGuard
  module, and its release notes require the `ubuntu-noble` stemcell.
  The kit still defaults to `ubuntu-jammy`, so an environment that
  enables this feature sets `stemcell_os: ubuntu-noble` under
  `params`, and `genesis new` writes that line for us.  The module is
  also present on `ubuntu-resolute` 0.184, where we ran this feature,
  and the `resolute` feature below covers that stemcell.  The kit
  refuses to render a manifest that enables `wireguard` on any other
  stemcell, including the jammy default, so the problem shows up
  before the deploy instead of in the job's pre-start script.

  ```yaml
  kit:
    features:
    - wireguard

  params:
    stemcell_os: ubuntu-noble
  ```

  The `openvpn` and `wireguard` features may be enabled together;
  the kit merges their iptables FORWARD/POSTROUTING rules when both
  are active.

  Activating this feature also activates the following parameters:

  - `wireguard_cidr` - Tunnel network for clients, in CIDR notation.
    Defaults to `10.20.31.0/24` (distinct from OpenVPN's default
    `172.31.255.0/24` so both VPNs can coexist).

  - `wireguard_server_address` - The server's in-tunnel address CIDR.
    Defaults to `10.20.31.1/24`; keep it the `.1` of `wireguard_cidr`.

  - `wireguard_interface` - Interface name.  Defaults to `wg0`.

  - `wireguard_port` - UDP listen port.  Defaults to `51820`.  This
    port must be reachable from clients (security group or firewall
    rule — the kit opens nothing for you).

  - `wireguard_endpoint` - Public host or host:port clients dial.
    Falls back to the jumpbox VM's IP when unset.

  - `wireguard_routed_networks` - Networks advertised to clients
    (AllowedIPs in generated client configs), in CIDR notation.

  - `wireguard_dns` - DNS servers written into generated client
    configs.

  - `wireguard_iptables_forward` - iptables FORWARD rules required
    for WireGuard traffic to flow.  Automatically generated via
    `genesis new`, but can be modified or added to.

- `resolute` - Deploys the jumpbox on the `ubuntu-resolute` stemcell
  instead of the default `ubuntu-jammy`, and is still experimental.
  See [Ubuntu Resolute Stemcells](#ubuntu-resolute-stemcells).

## Ubuntu Resolute Stemcells

The kit deploys the jumpbox on an ubuntu-jammy stemcell unless we ask for something else. Adding the `resolute` feature moves the jumpbox onto ubuntu-resolute.

```yaml
kit:
  features:
  - resolute

params:
  stemcell_version: "0.184"
```

The feature is experimental, so we recommend trying it on a canary deployment before we point anything real at it. We deployed ubuntu-resolute 0.184 live with the base jumpbox, with the `wireguard` feature, and with the `openvpn` feature, and each of them worked. Every combination of the kit's features renders the right stemcell and the right releases, although we have not deployed all of those combinations.

The feature sets the stemcell `os` to `ubuntu-resolute`, and `stemcell_version` still selects the version, which defaults to `latest`. We recommend pinning it to a resolute version such as `"0.184"`. A `latest` version resolves among the stemcells of that one operating system, so when someone uploads a newer resolute stemcell, the next deploy moves the jumpbox onto it. A pinned `stemcell_version` has to be a resolute version, because the kit does not check that the number belongs to resolute. The director complains only at deploy time, and only when it has no such stemcell.

Because the feature owns the stemcell os, the kit refuses an environment that sets `params.stemcell_os` to anything else. It also refuses an environment that sets `params.stemcell_os` to `ubuntu-resolute` without turning the feature on, so an environment that used to rely on that parameter alone needs to add the feature and drop the parameter.

Before the first deploy, we upload the resolute stemcell to the director that deploys the jumpbox. The director's runtime config must also carry bosh-dns 1.39.31 or later, because earlier bosh-dns releases do not run on resolute.

The `wireguard` feature deploys the bpm release, and bpm releases older than 1.4.41 do not compile on resolute. When `resolute` and `wireguard` are both enabled, the kit pins bpm to 1.4.45, and otherwise it leaves the bpm version alone. Resolute also ships without runit, so the `chpst` command is missing, and a job whose start script drops privileges with `chpst` hangs there. We checked the releases the jumpbox kit uses and found none that depend on `chpst`, but we should check any other release we add to the deployment before we move it to resolute.

Resolute also has no `/run/utmp`, so the `who` command prints nothing even while people are logged in. The `who` addon allows for this, as described under the addons below.

# User Management

The Jumpbox Genesis Kit provides flexible options for managing users.

## Defining Users in Deployment

Users can be defined in one of two ways:

1. **Directly in the environment file** using the `users` parameter

2. **In a separate file** using the `users_file` parameter

### Directly in Environment File

```yaml
params:
  users:
    - name: jsmith
      shell: /bin/bash
      ssh_keys:
        - ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ...
    - name: auser
      shell: /bin/zsh
      ssh_keys:
        - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI...
```

### Using a Separate Users File

1. Create a dedicated users file, such as `ops/users.yml`, that holds the list of users itself, with no `users:` key above it:

```yaml
- name: jsmith
  shell: /bin/bash
  ssh_keys:
    - ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ...
- name: auser
  shell: /bin/zsh
  ssh_keys:
    - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI...
```

2. Reference this file in your environment, by its path from the root of the deployment repository:

```yaml
params:
  users_file: ops/users.yml
```

The kit loads the file into `params.users`, and the environment file merges after it. A `users` list in the environment file therefore replaces the file's list, even when that list starts with `(( append ))`, so we keep every user in one place or the other.

## Managing Users with the `users` Addon

The Jumpbox Genesis Kit provides a powerful `users` addon for dynamically 
managing users and their SSH keys from various sources.

### Adding Users

```bash
# Add a user's SSH keys from GitHub (default source)
genesis my-env do users add username

# Add a user's SSH keys from GitLab
genesis my-env do users add gitlab/username

# Add keys from a local public key file
genesis my-env do users add /path/to/username.pub

# Add keys from a directory containing public key files
genesis my-env do users add /path/to/keys/directory/
```

### Removing Users

```bash
# Remove a user
genesis my-env do users remove username
```

A remove that names no user in `ops/users.yml` leaves the file as it was and says that it is unchanged.

### Adding Users Stored in Vault

The addon can also add users that are kept in vault, so we don't have to name them on the command line. It reads them from the environment's users secret, which is `users` under the environment's secrets path, such as `secret/lab/mgmt/jumpbox/users` for an environment named `lab-mgmt`. That secret has one key per user, and each key holds the user's entries, one per line. An entry is either an SSH public key or a `github/<account>` or `gitlab/<account>` name, and the keys fetched for an account go to the vault username. Each vault username becomes a Linux account name, so it must start with a lowercase letter or an underscore, hold only lowercase letters, digits, underscores, hyphens, and dots, and be at most 32 characters long. The addon skips and reports a user whose name breaks that rule.

```bash
# Add every user stored in the environment's users secret
genesis my-env do users add

# Copy the users in the OCFP config into that secret, then add them
genesis my-env do users init
```

On an environment with the `ocfp` feature, `users init` reads the users that the `ocfp` CLI stores at `jumpbox/users` under the environment's OCFP config path, such as `secret/config/<bloc>/mgmt/jumpbox/users`. When nothing has written that secret, `users init` stops with an error that says no users are stored in the OCFP config. Otherwise it copies the users whose names are valid into the environment's users secret, where they replace any earlier copies of the same users and leave the other users alone. Then it adds every user in the environment's users secret to `ops/users.yml`, including users that were in that secret before the copy. Without the `ocfp` feature there is no OCFP config to read, so `users init` stops with an error.

Because `users init` syncs from the OCFP config, it makes the keys in `ops/users.yml` of each user it copied equal to that user's keys in the config, so a key taken out of the config leaves the file. It keeps that user's other fields, such as `sudo` and `shell`. When a `github/` or `gitlab/` account in a copied user's entries cannot be fetched, `users init` only adds to that user's keys and says so, so a failed fetch never removes access. For the users that are only in the environment's users secret, it only adds keys. It fetches and checks every key before it writes anything, so a run that cannot add any user leaves vault and `ops/users.yml` as they were.

A bare `users add` and `users add <name>` only add keys, and never remove a key from `ops/users.yml`. To revoke a key that one of them added, we run `users remove <name>` and then add the user again. A bare `users add` stops with an error when vault holds no users. It skips an entry that is neither a key nor an account, and it reports the entry by its user and position without printing it.

The release writes each key into a shell script that runs as root, so the addon accepts a key only in the form `<type> <base64> [comment]`, with a known key type. It refuses a key that holds a quote, backtick, dollar sign, backslash, semicolon, pipe, ampersand, angle bracket, or a control or non-ASCII character. That check applies to every key, whether it comes from vault, GitHub, GitLab, or a `.pub` file, and the addon reports a refused key by its user and position without printing it. Every rewrite of `ops/users.yml` keeps the fields of each user that the addon does not manage, such as `sudo`, `env`, and `password`.

### Key Source Options

- **GitHub**: Default source, fetches from `https://github.com/username.keys`
- **GitLab**: Fetches from `https://gitlab.com/username.keys`
- **Local .pub file**: Reads from a local public key file (username derived from filename)
- **Directory**: Processes all .pub files in a directory

### How `ops/users.yml` Reaches the Deployment

The `users` addon writes `ops/users.yml` as a plain list of users, which is the shape `users_file` loads. The deployment uses that file only when the environment sets it as the users file:

```yaml
params:
  users_file: ops/users.yml
```

When the environment does not set `users_file`, or sets it to a different file, the addon says so after it writes. The addon also reads an older `ops/users.yml` that holds a map with a top-level `users:` key, and it rewrites that file as a list the next time it writes. We don't list `users` under `kit.features`, because the kit would then merge `ops/users.yml` as a whole manifest, and that merge fails on a list. As with any change to `ops/users.yml`, the users reach the jumpbox at the next deploy.

For more details on user management, see the [User Management documentation](docs/user-management.md).

# IaaS Support

This kit supports the following Infrastructure-as-a-Service providers:

- Amazon Web Services (AWS)
- VMware vSphere
- OpenStack
- STACKIT

## STACKIT Configuration

STACKIT is supported as an IaaS provider, with configuration similar to OpenStack. When
deploying to STACKIT, keep in mind that STACKIT has a 1:1 correspondence of networks to
subnets, unlike OpenStack which may have a single overarching network with multiple subnets.

### Cloud Config Requirements

For STACKIT deployments, you need a cloud config with appropriate VM types, disk types,
and network configuration:

```yaml
# VM types
vm_types:
- name: jumpbox
  cloud_properties:
    instance_type: m1.medium
    security_groups: [default, jumpbox]

# Disk types
disk_types:
- name: jumpbox
  disk_size: 50_000
  cloud_properties:
    type: storage_standard

# Networks
networks:
- name: jumpbox
  type: manual
  subnets:
  - range: 10.10.10.0/24
    gateway: 10.10.10.1
    dns: [8.8.8.8]
    cloud_properties:
      net_id: YOUR_NETWORK_ID
      security_groups: [default, jumpbox]
```

### Instance Types

The default values for STACKIT are:

- Instance types: 
  - `m1.small` (1 vCPU, 2GB RAM)
  - `m1.medium` (2 vCPU, 4GB RAM - recommended for jumpbox)
  - `m1.large` (4 vCPU, 8GB RAM)

### Storage Types

- Default: `storage_standard`
- High-performance: `storage_highiops`

### Network Configuration

Network configuration requires both `net_id` and `security_groups`:

```yaml
cloud_properties:
  net_id: YOUR_NETWORK_ID
  security_groups: ['default']
```

### Security Group Requirements

At minimum, your security groups should allow:
- SSH access (port 22) for management
- HTTPS access (port 443) if using OpenVPN

For detailed STACKIT configuration, see the [STACKIT Configuration Guide](docs/iaas-configurations/stackit.md).

# Available Addons

## Core Addons

- `inventory` - Run the inventory errand against the deployment.
  ```
  genesis my-env do inventory
  ```

- `ssh` - Log into the jumpbox as the first account in `params.users`, or as `$GENESIS_JUMPBOX_USER` when that is set. Anything before a `--` goes to `ssh` itself. Anything after a `--` runs on the jumpbox as a command, and the addon quotes it so the remote shell sees each word whole. With no command you get an interactive shell.
  ```
  genesis my-env do ssh
  genesis my-env do -- ssh -- hostname
  genesis my-env do -- ssh -L 8080:localhost:80 -- uptime -p
  ```

- `who` - Log into the jumpbox the same way and determine who is logged in. Anything after a `--` goes to the remote `who`. A jumpbox on ubuntu-resolute has no `/run/utmp`, so `who` would print nothing there. When that file is missing, the addon lists the sessions from `w -h` instead, and if that shows nothing, from `loginctl list-sessions`. In that case the arguments after the `--` are not used.
  ```
  genesis my-env do who
  genesis my-env do -- who -- -a
  ```

- `users` - Manage user accounts and SSH keys from various sources.
  ```
  # Add users
  genesis my-env do users add github/username
  genesis my-env do users add gitlab/username
  genesis my-env do users add /path/to/key.pub
  genesis my-env do users add /path/to/keys/dir/

  # Add the users stored in vault, or copy them from the OCFP config first
  genesis my-env do users add
  genesis my-env do users init
  
  # Remove users
  genesis my-env do users remove username
  ```

## OpenVPN Addons

If the `openvpn` feature is enabled, the following addons are also available:

- `certs` - List all the X.509 VPN certificates for the users registered on 
  this jumpbox.
  ```
  genesis my-env do certs
  ```

- `issue-cert <user>` - Issue an X.509 certificate to a user, so that they
  can connect and authenticate to the VPN.
  ```
  genesis my-env do issue-cert username
  ```

- `revoke-cert <user>` - Revoke an issued X.509 VPN certificate.
  ```
  genesis my-env do revoke-cert username
  ```

- `renew-cert <user>` - Renew the lifetime of an existing X.509 VPN
  certificate, without changing the key that the user has.
  ```
  genesis my-env do renew-cert username
  ```

- `renew-all-certs` - Renew the lifetime of all existing X.509 VPN
  certificates, without changing the keys.
  ```
  genesis my-env do renew-all-certs
  ```

- `reissue-cert <user>` - Reissue an X.509 VPN certificate, and
  generate a new key in the process. This is useful if, for
  example, a key has been lost or compromised. The old
  certificate will be revoked.
  ```
  genesis my-env do reissue-cert username
  ```
  
- `generate-vpn-config <user>` - Generate a client certificate
  (if missing) and a new (or updated) openvpn config file for a 
  given user.
  ```
  genesis my-env do generate-vpn-config username
  ```

## WireGuard Addons

If the `wireguard` feature is enabled, the following addons are also available:

- `add-peer <name> [extra-allowed-cidr ...]` (alias `ap`) - Register a
  new WireGuard peer: generates a keypair and preshared key, allocates
  the lowest free tunnel address, and stores everything in vault.  The
  peer becomes active on the next deploy.
  ```
  genesis my-env do add-peer laptop
  ```

- `remove-peer <name>` (alias `rp`) - Revoke a peer.  Its registry
  entry moves to the `revoked/` archive, and the kit ignores the old
  entry from then on, even on a vault that keeps the deleted version
  of the secret.  The next deploy drops the peer from the interface.
  ```
  genesis my-env do remove-peer laptop
  ```

- `list-peers` (alias `lp`) - List registered peers with their tunnel
  addresses and allowed IPs.
  ```
  genesis my-env do list-peers
  ```

- `generate-wg-config [-q] <name>` (alias `gw`) - Emit a wg-quick
  client configuration for a registered peer.  With `-q`, also render
  it as a terminal QR code (requires `qrencode`) for direct import
  into mobile clients.
  ```
  genesis my-env do generate-wg-config laptop
  ```

For detailed information on addon commands, see the [Addon Commands documentation](docs/addons.md).

# Examples

To use custom cloud config types:

```
---
kit:
  name:    jumpbox
  version: 0.4.0

genesis:
  env: acme-us-east-1-prod

params:
  jumpbox_network:   access
  jumpbox_disk_pool: big-and-cheap
  jumpbox_vm_type:   medium
```

# Troubleshooting

## Common Issues

### Deployment Fails with User-Related Errors

If your deployment fails with errors related to users:

1. Verify that your `users` parameter or `users_file` is correctly formatted
2. Check for duplicate usernames
3. Ensure SSH keys are valid and properly formatted

### OpenVPN Connection Issues

If users cannot connect to the VPN:

1. Verify that the OpenVPN service is running on the jumpbox
2. Check that security groups allow traffic on port 443 (or your configured VPN port)
3. Ensure users have valid certificates
4. Review the OpenVPN server logs for errors

### SSH Access Issues

If users cannot SSH into the jumpbox:

1. Verify that their SSH keys are correctly added to the deployment
2. Check that security groups allow SSH access (port 22)
3. Ensure network connectivity to the jumpbox

## Resolving BOSH Deployment Lock Issues

If your jumpbox deployment is locked and cannot be updated:

1. Check if any users are currently logged in:
   ```
   genesis my-env do who
   ```

2. If necessary, notify users and wait for them to log out before
   attempting the deployment again. The jumpbox BOSH release does
   not forcibly terminate user sessions during updates.

For more troubleshooting guidance, see the [Troubleshooting Guide](docs/troubleshooting.md).

# Caveats

Jumpbox deployments cannot be updated by BOSH while people are
logged in.  The jumpbox BOSH release made a conscious decision not
to implement a drain script that terminated user sessions, in
order to avoid inconveniencing operators and risking data loss.

# History

Version 0.4.0 was the first version to support Genesis 2.6 hooks
for addon scripts and `genesis info`.

Up through version 0.3.4 of this kit, there was a subkit / feature
called `shield` which colocated the SHIELD agent for performing
local backups of the consul cluster.  As of version 0.4.0, this
model is no longer supported; operators are encouraged to use BOSH
runtime configs to colocate addon jobs instead.