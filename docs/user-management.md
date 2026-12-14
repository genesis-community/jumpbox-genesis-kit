# User Management in Jumpbox Genesis Kit

This document explains how to manage users in the Jumpbox Genesis Kit.

## Table of Contents

- [Overview](#overview)
- [Defining Users in Deployment Manifests](#defining-users-in-deployment-manifests)
  - [Basic User Definition](#basic-user-definition)
  - [Using a Separate Users File](#using-a-separate-users-file)
- [Managing Users with the `users` Addon](#managing-users-with-the-users-addon)
  - [Adding Users](#adding-users)
  - [Removing Users](#removing-users)
  - [Adding Users Stored in Vault](#adding-users-stored-in-vault)
  - [Key Source Options](#key-source-options)
- [Examples](#examples)
  - [Adding Users from GitHub](#adding-users-from-github)
  - [Adding Users from GitLab](#adding-users-from-gitlab)
  - [Adding Users from Local Public Key Files](#adding-users-from-local-public-key-files)
  - [Adding Users from a Directory of Public Keys](#adding-users-from-a-directory-of-public-keys)
  - [Removing Users](#removing-users-example)
- [Technical Details](#technical-details)
  - [The `ops/users.yml` File Structure](#the-opsusersyml-file-structure)
  - [Username Requirements](#username-requirements)
  - [SSH Key Validation](#ssh-key-validation)

## Overview

The Jumpbox Genesis Kit provides robust user management capabilities that allow you to:

1. Define users directly in your deployment manifest
2. Maintain users in a separate YAML file
3. Dynamically manage users with the `users` addon
4. Import SSH keys from multiple sources (GitHub, GitLab, local files)

## Defining Users in Deployment Manifests

### Basic User Definition

You can define users directly in your environment file using the `users` parameter:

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

For better maintainability, you can define users in a separate file:

1. Create a file, such as `ops/users.yml`, that holds the list of users itself, with no `users:` key above it and no `(( append ))` operator in it:

```yaml
- name: jsmith
  shell: /bin/bash
  ssh_keys:
    - ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ...
- name: auser
  shell: /bin/zsh
  sudo: false
  ssh_keys:
    - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI...
```

2. Reference this file in your environment file, by its path from the root of the deployment repository:

```yaml
params:
  users_file: ops/users.yml
```

The kit loads the file into `params.users`, and the environment file merges after it. A `users` list in the environment file therefore replaces the file's list, even when that list starts with `(( append ))`, so we keep every user either in the environment file or in the users file. A user without a `sudo` key gets sudo on the jumpbox, and `sudo: false` keeps that account out of the sudoers group.

## Managing Users with the `users` Addon

The `users` addon allows you to dynamically manage users by fetching SSH keys from various sources and updating the `ops/users.yml` file. The deployment loads that file only when the environment sets `params.users_file: ops/users.yml`, and the addon says so after it writes when the environment does not.

### Adding Users

To add users:

```bash
# Basic syntax
genesis do <env> -- users add <username>

# Examples
genesis do my-env -- users add jsmith                 # Add GitHub user
genesis do my-env -- users add github/jsmith          # Explicitly specify GitHub
genesis do my-env -- users add gitlab/jsmith          # Add GitLab user
genesis do my-env -- users add ./keys/jsmith.pub      # Add from local public key file
genesis do my-env -- users add /path/to/keys/dir/     # Add all users from a directory of .pub files
```

### Removing Users

To remove users:

```bash
# Basic syntax
genesis do <env> -- users remove <username>

# Examples
genesis do my-env -- users remove jsmith              # Remove a user
genesis do my-env -- users remove gitlab/jsmith       # Remove a user (source prefix is ignored)
```

A remove that names no user in `ops/users.yml` leaves the file as it was and says that it is unchanged.

### Adding Users Stored in Vault

The addon can add users that are kept in vault, so we don't have to name them on the command line.

```bash
# Add every user stored in the environment's users secret
genesis my-env do users add

# Copy the users in the OCFP config into that secret, then add them
genesis my-env do users init
```

The environment's users secret is `users` under the environment's secrets path, such as `secret/lab/mgmt/jumpbox/users` for an environment named `lab-mgmt`. It has one key per user, and each key holds the user's entries, one per line. An entry is either an SSH public key or a `github/<account>` or `gitlab/<account>` name, and the keys fetched for an account go to the vault username. A bare `users add` adds every user in that secret, and it stops with an error when the secret holds no users.

On an environment with the `ocfp` feature, `users init` reads the users that the `ocfp` CLI stores at `jumpbox/users` under the environment's OCFP config path, such as `secret/config/<bloc>/mgmt/jumpbox/users`. When nothing has written that secret, `users init` stops with an error that says no users are stored in the OCFP config. Otherwise it copies the users whose names are valid into the environment's users secret, where they replace any earlier copies of the same users and leave the other users alone. Then it adds every user in the environment's users secret to `ops/users.yml`. Without the `ocfp` feature, `users init` stops with an error.

The two commands treat existing keys differently:

- `users init`

  It makes the keys in `ops/users.yml` of each user it copied equal to that user's keys in the OCFP config, so a key taken out of the config leaves the file, and it keeps that user's other fields. When a `github/` or `gitlab/` account in a copied user's entries cannot be fetched, it only adds to that user's keys and says so. For the users that are only in the environment's users secret, it only adds keys.

- `users add`, bare or with names

  It only adds keys, and never removes a key from `ops/users.yml`. To revoke a key that it added, we run `users remove <name>` and then add the user again.

`users init` fetches and checks every key before it writes anything, so a run that cannot add any user leaves vault and `ops/users.yml` as they were. Both commands skip an entry that is neither a key nor an account, and they report it by its user and position without printing it.

### Key Source Options

The `users` addon supports multiple sources for SSH keys:

- **GitHub** (default if no source specified): fetches keys from `https://github.com/<username>.keys`
- **GitLab**: fetches keys from `https://gitlab.com/<username>.keys`
- **Local files**: reads keys from local `.pub` files
- **Directories**: processes all `.pub` files in a directory

## Examples

### Adding Users from GitHub

```bash
# Default source is GitHub
genesis do my-env -- users add jsmith

# Explicitly specify GitHub
genesis do my-env -- users add github/jsmith
```

This fetches SSH keys from `https://github.com/jsmith.keys` and adds them to the `ops/users.yml` file.

### Adding Users from GitLab

```bash
genesis do my-env -- users add gitlab/jsmith
```

This fetches SSH keys from `https://gitlab.com/jsmith.keys` and adds them to the `ops/users.yml` file.

### Adding Users from Local Public Key Files

```bash
genesis do my-env -- users add ./keys/jsmith.pub
```

This reads the SSH key from the local file `./keys/jsmith.pub` and adds it for user `jsmith` in the `ops/users.yml` file. The username is derived from the filename (without the `.pub` extension).

### Adding Users from a Directory of Public Keys

```bash
genesis do my-env -- users add ./team-keys-dir/
```

This processes all `.pub` files in the `./team-keys-dir/` directory and adds each user with their respective keys. For example, a file named `jsmith.pub` will add keys for user `jsmith`.

### Removing Users Example

```bash
genesis do my-env -- users remove jsmith
```

This removes the user `jsmith` from the `ops/users.yml` file.

## Technical Details

### The `ops/users.yml` File Structure

The `users` addon writes `ops/users.yml` as a plain list of users, which is the shape that `params.users_file` loads into `params.users`:

```yaml
- name: auser
  shell: /bin/zsh
  ssh_keys:
  - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI...
- name: jsmith
  shell: /bin/bash
  sudo: false
  ssh_keys:
  - ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ...
```

Every rewrite keeps the fields of each user that the addon does not manage, such as `sudo`, `env`, and `password`, and changes only the keys. The addon also reads an older file that holds a map with a top-level `users:` key and an `(( append ))` marker in each key list, and it rewrites that file as a list the next time it writes. We don't list `users` under `kit.features`, because the kit would then merge `ops/users.yml` as a whole manifest, and that merge fails on a list.

### Username Requirements

A GitHub or GitLab account name, and the name of a `.pub` file without its extension, must:

- Be between 1 and 39 characters long

- Start with an alphanumeric character

- Contain only alphanumeric characters and hyphens

- Not have consecutive hyphens

- Not start or end with a hyphen

A vault username becomes the Linux account name, so it follows the Linux rule instead. It must start with a lowercase letter or an underscore, hold only lowercase letters, digits, underscores, hyphens, and dots, and be at most 32 characters long.

### SSH Key Validation

The release writes each key into a shell script that runs as root, so the addon checks every key, whether it comes from vault, GitHub, GitLab, or a `.pub` file. A key must read `<type> <base64> [comment]`, and its type must be one of these:

- RSA (`ssh-rsa`)

- DSA (`ssh-dss`)

- Ed25519 (`ssh-ed25519`, and `sk-ssh-ed25519@openssh.com` for a security key)

- ECDSA (`ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `ecdsa-sha2-nistp521`, and `sk-ecdsa-sha2-nistp256@openssh.com` for a security key)

The addon refuses a key that holds a quote, backtick, dollar sign, backslash, semicolon, pipe, ampersand, angle bracket, or a control or non-ASCII character, because any of those could end the quoting around the key in that script. It reports a refused key by its user and position, and it never prints the key.
