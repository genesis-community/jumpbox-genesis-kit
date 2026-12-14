package Genesis::Hook::Addon::Jumpbox::Users v3.1.0;
our $VERSION = 'v3.0.0';

use v5.20;
use warnings; # Genesis min perl version is 5.20

BEGIN {
	push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib';
	require File::Basename;
	push @INC, File::Basename::dirname(__FILE__).'/lib';
}

use parent qw(Genesis::Hook::Addon);
use VaultUserManager;
use Service::Github;

use Genesis qw/
	run bail info error warning
	load_yaml_file save_to_yaml_file save_to_json_file
	mkfile_or_fail mkdir_or_fail slurp
/;
use File::Basename;
use File::Spec;
use File::Temp;
use JSON::PP;

sub init {
  my $class = shift;
  my $obj = $class->SUPER::init(@_);
  $obj->check_minimum_genesis_version('3.1.0');

  # Configuration
  $obj->{config} = {
    MAX_USERNAMES   => 50,              # Maximum number of usernames to process
    OUTPUT_FILE     => $obj->env->top->path('ops/users.yml'),
    VALID_ACTIONS   => {                # Valid action mappings
      'add'    => 'add',
      'a'      => 'add',
      'remove' => 'remove',
      'r'      => 'remove',
    },
    VALID_SOURCES   => {                # Valid source names
      'github'  => 'github.com',
      'gitlab'  => 'gitlab.com',
    },
    DEFAULT_SOURCE  => 'github',        # Default source if none specified
    PUB_KEY_PATTERN => qr/^(.+)\.pub$/, # Pattern to match username from filename
    # Public key types the addon accepts
    KEY_TYPES       => [qw(
      ssh-rsa ssh-dss ssh-ed25519
      ecdsa-sha2-nistp256 ecdsa-sha2-nistp384 ecdsa-sha2-nistp521
      sk-ssh-ed25519@openssh.com sk-ecdsa-sha2-nistp256@openssh.com
    )],
  };

  # Initialize counters for summary
  $obj->{processed} = 0;
  $obj->{successful} = 0;
  $obj->{failed} = 0;
  $obj->{removed} = 0;

  # Cache Service::Github instances per domain
  $obj->{github_services} = {};

  return $obj;
}

sub cmd_details {
  return
  "Manage users from GitHub/GitLab SSH keys in ./ops/users.yml\n".
  "Usage: genesis <env> do users <init|add|a|remove|r> <[github|gitlab/]username_1> [username_2 ...]\n".
  "Examples:\n".
  "  genesis <env> do users init                        # Copy users from the OCFP config into vault, then add them\n".
  "  genesis <env> do users add                         # Add the users stored in the environment's vault\n".
  "  genesis <env> do users add dennisjbell gitlab/wayneeseguin github/krutten\n".
  "  genesis <env> do users remove jsmith\n".
  "  genesis <env> do users add ./keys/jsmith.pub       # Local pubkey file\n".
  "  genesis <env> do users add /path/to/pubkeys/       # Directory of pubkeys\n";
}

sub perform {
  my ($self) = @_;

  # Check if we have enough arguments
  unless (scalar(@{$self->{args}}) >= 1) {
    error("Usage: genesis <env> do users <init|add|a|remove|r> <[github|gitlab/]username_1> [username_2 ...]");
    info("Examples:\n  genesis <env> do users init\n  genesis <env> do users add dennisjbell gitlab/wayneeseguin github/krutten");
    return 0;
  }

  # Get action
  my $action = shift @{$self->{args}};

  # Handle init command
  return $self->handle_init_command() if $action eq 'init';

  # Validate regular action
  unless (exists $self->{config}{VALID_ACTIONS}{$action}) {
    error("Invalid action. Must be one of: init, %s", join(", ", sort keys %{$self->{config}{VALID_ACTIONS}}));
    return 0;
  }
  $action = $self->{config}{VALID_ACTIONS}{$action};

  # With no usernames, add the users stored in the environment's vault
  return $self->add_from_vault() if scalar(@{$self->{args}}) == 0 && $action eq 'add';
  unless (scalar(@{$self->{args}})) {
    error("users remove needs the usernames to remove");
    return 0;
  }

  # Validate input
  if (scalar(@{$self->{args}}) > $self->{config}{MAX_USERNAMES}) {
    error("Too many usernames (max %d)", $self->{config}{MAX_USERNAMES});
    return 0;
  }

  info("Script started with action '%s' for %d usernames", $action, scalar(@{$self->{args}}));

  # Read existing YAML into users hash
  my $users = $self->parse_yaml($self->{config}{OUTPUT_FILE});

  if ($action eq 'add') {
    foreach my $input (@{$self->{args}}) {
      $self->{processed}++;

      eval {
        my $result = $self->detect_and_process_input($input);
        my @results = ref($result) eq 'ARRAY' ? @$result : ($result);

        foreach my $res (@results) {
          if ($res->{success}) {
            $self->process_user_keys($users, $res->{username}, $res->{keys});
            $self->{successful}++;
            my $source = $res->{source} // "file";
            info("Found %d valid keys for %s from %s",
              scalar(@{$res->{keys}}),
              $res->{username},
              $source
            );
          } else {
            $self->{failed}++;
          }
        }
      };
      if ($@) {
        $self->{failed}++;
        my $error = $@;
        chomp $error;
        error("Failed processing %s: %s", $input, $error);
      }

      sleep 1 unless -f $input || -d $input; # Only sleep for remote requests
    }
  } elsif ($action eq 'remove') {
    foreach my $username_spec (@{$self->{args}}) {
      my $info = $self->parse_username_with_source($username_spec);
      my $username = $info->{username};
      if (delete $users->{$username}) {
        $self->{removed}++;
        info("Removed user %s", $username);
      } else {
        warning("User %s is not in %s", $username, $self->{config}{OUTPUT_FILE});
      }
    }

    unless ($self->{removed}) {
      info("\n=== Summary ===");
      info("Action performed: remove");
      info("Users removed: 0");
      info("No users were removed, so %s is unchanged", $self->{config}{OUTPUT_FILE});
      return $self->done();
    }
  }

  return $self->write_users_file($action, $users);
}

# write_users_file - write ops/users.yml and report what was done {{{
sub write_users_file {
  my ($self, $action, $users) = @_;

  # Write the file when there are users, or when a removal emptied it
  if (keys %$users || ($action eq 'remove' && -f $self->{config}{OUTPUT_FILE})) {
    info("\nGenerating YAML file...");

    eval {
      my $output_dir = File::Basename::dirname($self->{config}{OUTPUT_FILE});

      # Create directory if it doesn't exist
      mkdir_or_fail($output_dir, 0755) unless -d $output_dir;

      # Write YAML using Genesis functions
      $self->write_yaml($self->{config}{OUTPUT_FILE}, $users);

      info("YAML file '%s' has been updated successfully", $self->{config}{OUTPUT_FILE});
    };
    if ($@) {
      error("Failed to write YAML file: %s", $@);
      return 0;
    }
  } else {
    warning("No users remain in YAML file");
  }

  # Print summary
  info("\n=== Summary ===");
  info("Action performed: %s", $action);
  if ($action eq 'add') {
    info("Total users processed: %d", $self->{processed});
    info("Successful: %d", $self->{successful});
    error("Failed: %d", $self->{failed}) if $self->{failed};
  } else {
    info("Users removed: %d", $self->{removed});
  }

  info("Successfully updated users ops file: %s", $self->{config}{OUTPUT_FILE});
  $self->users_file_hint;

	return $self->done();
}

# users_file_hint - say how ops/users.yml reaches the deployment, when it does not yet {{{
sub users_file_hint {
  my ($self) = @_;
  my $name = $self->env->name;

  my $set = eval { $self->env->lookup('params.users_file') };
  if (!defined($set) || $set eq '') {
    warning(
      "%s does not set params.users_file, so the deployment does not load %s.  ".
      "Add `users_file: ops/users.yml` under params in %s.yml to deploy these users.",
      $name, $self->{config}{OUTPUT_FILE}, $name
    );
  } elsif ($set =~ s{^(?:\./)+}{}r ne 'ops/users.yml') {
    warning(
      "%s sets params.users_file to %s, so the deployment loads that file and not %s.",
      $name, $set, $self->{config}{OUTPUT_FILE}
    );
  }

  my @features = eval { $self->env->features };
  warning(
    "%s lists a users feature, which merges ops/users.yml as a whole manifest and fails on its list of users.  ".
    "Remove users from kit.features and set params.users_file instead.",
    $name
  ) if grep { $_ eq 'users' } @features;
}

# }}}

# }}}
# Core processing functions
sub detect_and_process_input {
  my ($self, $input) = @_;

  # Case 1: Directory
  if (-d $input) {
    info("Processing directory: %s", $input);
    return $self->process_directory($input);
  }

  # Case 2: .pub file
  if ($input =~ $self->{config}{PUB_KEY_PATTERN} && -f $input) {
    info("Processing public key file: %s", $input);
    return $self->process_pubkey_file($input);
  }

  # Case 3: gitlab/ prefix or default github
  return $self->process_remote_user($input);
}

# Function to process a public key file
sub process_pubkey_file {
  my ($self, $filepath) = @_;
  my $filename = File::Basename::basename($filepath);

  # Extract username from filename
  unless ($filename =~ $self->{config}{PUB_KEY_PATTERN}) {
    error("Invalid public key filename format: %s", $filename);
    return { success => 0, username => undef, keys => [] };
  }
  my $username = $1;

  # Validate username
  eval { $self->validate_username($username) };
  if ($@) {
    error("Invalid username from file %s: %s", $filename, $@);
    return { success => 0, username => $username, keys => [] };
  }

  # Read and validate key content (Genesis handles UTF-8)
  my $content = slurp($filepath);

  my @valid_keys = $self->accept_keys(
    [split /\n/, $content],
    sub { sprintf("line %d of %s for user %s", $_[0], $filepath, $username) }
  );

  if (@valid_keys) {
    return {
      success => 1,
      username => $username,
      keys => \@valid_keys
    };
  } else {
    error("No valid SSH keys found in %s", $filepath);
    return {
      success => 0,
      username => $username,
      keys => []
    };
  }
}

# Function to process a directory of .pub files
sub process_directory {
  my ($self, $directory) = @_;
  my @results;

  my @pub_files = glob("$directory/*.pub");
  foreach my $filepath (@pub_files) {
    push @results, $self->process_pubkey_file($filepath);
  }

  return \@results;
}

# Function to process remote user (github/gitlab)
sub process_remote_user {
  my ($self, $username_spec) = @_;
  my $info = $self->parse_username_with_source($username_spec);
  my $username = $info->{username};
  my $source = $info->{source};

  # Map source to domain
  my $domain = $self->{config}{VALID_SOURCES}{$source};
  unless ($domain) {
    error("Unknown source: %s", $source);
    return {
      success => 0,
      username => $username,
      keys => [],
      source => $source
    };
  }

  # Use Service::Github to fetch keys (works for both GitHub and GitLab!)
  # Cache service instances per domain
  $self->{github_services}{$domain} //= Service::Github->new(domain => $domain);
  my ($keys, $err) = $self->{github_services}{$domain}->get_user_ssh_keys($username);

  if ($err) {
    error("Failed to fetch keys for $username from $source: $err");
    return {
      success => 0,
      fetch_failed => 1,
      username => $username,
      keys => [],
      source => $source
    };
  }

  $keys = [$self->accept_keys(
    $keys,
    sub { sprintf("key %d fetched for %s from %s", $_[0], $username, $source) }
  )];

  if (@$keys) {
    return {
      success => 1,
      username => $username,
      keys => $keys,
      source => $source
    };
  } else {
    error("No valid SSH keys found for $username from $source");
    return {
      success => 0,
      username => $username,
      keys => [],
      source => $source
    };
  }
}

# Public key checks
#
# The release writes each key inside single quotes in a bash script that
# runs as root, so a key is accepted only in the form
# `<type> <base64> [comment]`, with a known type, and with none of the
# characters that could end the quoting, the line, or the command.
sub looks_like_key {
  my ($self, $text) = @_;
  my ($type) = ($text // '') =~ /^\s*(\S+)/;
  return defined($type) && scalar(grep { $_ eq $type } @{$self->{config}{KEY_TYPES}});
}

sub key_problem {
  my ($self, $key) = @_;
  return "it holds a quote, backtick, dollar sign, backslash, semicolon, pipe, ampersand, angle bracket, ".
         "or a control or non-ASCII character, which a public key may not contain"
    if $key =~ /['`\$\\";|&<>]|[^\x20-\x7e]/;
  my $types = join('|', map { quotemeta } @{$self->{config}{KEY_TYPES}});
  return "it is not a public key in the form <type> <base64> [comment] with a known key type"
    unless $key =~ m{^(?:$types) +[A-Za-z0-9+/]+={0,3}(?: +\S.*)?$};
  return undef;
}

# accept_keys - the keys that pass key_problem, reporting each refusal by position {{{
sub accept_keys {
  my ($self, $candidates, $describe) = @_;
  my @keys;
  my $n = 0;
  foreach my $candidate (@$candidates) {
    $n++;
    (my $key = $candidate // '') =~ s/^\s+|\s+$//g;
    next unless length($key);
    if (my $why = $self->key_problem($key)) {
      warning("Refused %s: %s", $describe->($n), $why);
      next;
    }
    push @keys, $key;
  }
  return @keys;
}

# }}}
# User key processing
sub process_user_keys {
  my ($self, $users_ref, $username, $new_keys) = @_;

  # Create user if doesn't exist
  if (!exists $users_ref->{$username}) {
    $users_ref->{$username} = {
      shell => '/bin/bash',
      ssh_keys => []
    };
  }

  # Track existing keys for deduplication
  my %existing_keys = map { $_ => 1 } @{$users_ref->{$username}->{ssh_keys}};

  # Add new keys if they don't exist
  foreach my $key (@$new_keys) {
    next if exists $existing_keys{$key};  # Skip if already present
    push @{$users_ref->{$username}->{ssh_keys}}, $key;
    $existing_keys{$key} = 1;
  }
}

# YAML handling functions
#
# ops/users.yml is what params.users_file loads into params.users, so it
# holds a plain list of users.  It is read through the same (( load ))
# operator the deployment uses, which also accepts the older map with a
# top-level users key; the next write converts that to a list.
sub read_users_file {
  my ($self, $file) = @_;
  return [] unless -f $file;

  my $dir = File::Temp::tempdir(CLEANUP => 1);
  save_to_json_file(
    {meta => {path => File::Spec->rel2abs($file)}, users => '(( load meta.path ))'},
    "$dir/wrapper.json"
  );
  my (undef, $rc) = run({ stderr => 0 }, 'spruce merge --prune meta "$1" > "$2"', "$dir/wrapper.json", "$dir/users.yml");
  my $data = $rc ? undef : load_yaml_file("$dir/users.yml");
  bail("Could not read %s as YAML", $file) unless ref($data) eq 'HASH';

  my $list = $data->{users};
  $list = $list->{users} if ref($list) eq 'HASH';
  $list = [] unless defined($list);
  bail("%s must hold a list of users", $file) unless ref($list) eq 'ARRAY';
  return [grep { ref($_) eq 'HASH' && defined($_->{name}) } @$list];
}

sub parse_yaml {
  my ($self, $file) = @_;
  my %users;  # Hash to store user data

  # Every field is kept, so a rewrite never drops sudo, env, password, or
  # any other setting the addon does not manage.
  foreach my $user (@{$self->read_users_file($file)}) {
    my %fields = %$user;
    delete $fields{name};
    $fields{shell} ||= '/bin/bash';
    $fields{ssh_keys} = [grep { $_ ne '(( append ))' } @{$user->{ssh_keys} || []}];
    $users{$user->{name}} = \%fields;
  }

  return \%users;
}

sub write_yaml {
  my ($self, $file, $users_ref) = @_;

  # Convert hash format to a list of users
  my @users_array;
  foreach my $username (sort keys %$users_ref) {
    my $user = $users_ref->{$username};
    push @users_array, {
      %$user,
      name => $username,
      ssh_keys => [@{$user->{ssh_keys}}]
    };
  }

  # spruce writes the list under a users key at the left margin, so the
  # file is that output without its first line.  Reading the result back
  # proves it holds exactly the list before it replaces the old file.
  my $tmp = "$file.new";
  my $text = '[]'."\n";
  if (@users_array) {
    save_to_yaml_file({users => \@users_array}, $tmp);
    $text = slurp($tmp);
    bail("Could not write %s: unexpected YAML layout", $file)
      unless $text =~ s/\A(?:---[ \t]*\n)?users:[ \t]*\n(?=-)//;
  }
  mkfile_or_fail($tmp, 0644, $text);
  my $json = JSON::PP->new->canonical;
  unless ($json->encode($self->read_users_file($tmp)) eq $json->encode(\@users_array)) {
    unlink($tmp);
    bail("Could not write %s: the written list did not read back unchanged", $file);
  }
  rename($tmp, $file) or bail("Could not replace %s: %s", $file, $!);
}

# Network connectivity and rate limiting handled by Service::Github via Genesis curl()

# Utility functions - logging now handled by Genesis functions (info, warning, error)

sub validate_username {
  my ($self, $username) = @_;

  # Check length
  bail "Username too short" if length($username) < 1;
  bail "Username too long" if length($username) > 39;

  # Check valid characters and pattern
  bail "Invalid username format"
    unless $username =~ /^[a-zA-Z0-9](?:[a-zA-Z0-9]|-(?=[a-zA-Z0-9])){0,38}$/;

  # Check for consecutive hyphens
  bail "Invalid username format: consecutive hyphens" if $username =~ /--/;

  # Check start/end characters
  bail "Invalid username format: cannot start with hyphen" if $username =~ /^-/;
  bail "Invalid username format: cannot end with hyphen" if $username =~ /-$/;

  return 1;
}

sub parse_username_with_source {
  my ($self, $username_spec) = @_;

  # Default source if no prefix
  my $source = $self->{config}{DEFAULT_SOURCE};
  my $username = $username_spec;

  # Check for source prefix (e.g., "github/username" or "gitlab/username")
  if ($username_spec =~ m{^([\w-]+)/(.+)$}) {
    my $prefix = lc($1);
    $username = $2;

    # Validate source prefix
    bail("Invalid source prefix '%s'. Valid sources are: %s", $prefix,
      join(", ", sort keys %{$self->{config}{VALID_SOURCES}}))
      unless exists $self->{config}{VALID_SOURCES}{$prefix};
    $source = $prefix;
  }

  return {
    username => $username,
    source => $source,
  };
}

# handle_init_command - copy the OCFP config users into vault, then add them {{{
sub handle_init_command {
  my ($self) = @_;

  if (@{$self->{args}}) {
    error("users init takes no arguments");
    return 0;
  }

  my $manager = VaultUserManager->new(env => $self->env);
  my $config_path = $manager->config_path;
  unless (defined($config_path)) {
    error(
      "users init copies users from the OCFP config, and %s does not use the ocfp feature.  ".
      "Name the users to add instead, as in: genesis %s do users add <username>",
      $self->env->name, $self->env->name
    );
    return 0;
  }

  my $config_users = $manager->config_users;
  unless (%$config_users) {
    error("No users are stored in the OCFP config at %s", $config_path);
    return 0;
  }

  # Only users with valid account names are copied, so nothing that the
  # next steps would refuse reaches vault.
  my %copy;
  foreach my $name (sort keys %$config_users) {
    if (my $why = $self->account_name_problem($name)) {
      error("Skipped OCFP config user %s: %s", $name, $why);
      next;
    }
    $copy{$name} = $config_users->{$name};
  }
  unless (%copy) {
    error("None of the users stored in the OCFP config at %s could be copied", $config_path);
    return 0;
  }

  # Every key is resolved before anything is written, so a run that fails
  # leaves vault and ops/users.yml as they were.
  my $vault_users = {%{$manager->env_users}, %copy};
  my $resolved = $self->resolve_vault_users($vault_users);
  unless (grep { @{$_->{keys}} } values %$resolved) {
    error("None of the users stored in vault at %s or copied from %s could be added", $manager->env_path, $config_path);
    return 0;
  }

  my $count = $manager->save_env_users(\%copy);
  info("Copied %d users from %s to %s", $count, $config_path, $manager->env_path);

  return $self->add_resolved_users($resolved, {map { $_ => 1 } keys %copy});
}

# }}}
# add_from_vault - add the users stored in the environment's vault to ops/users.yml {{{
sub add_from_vault {
  my ($self) = @_;
  my $manager = VaultUserManager->new(env => $self->env);

  my $path = $manager->env_path;
  my $vault_users = $manager->env_users;
  unless (%$vault_users) {
    error(
      "No usernames were given, and no users are stored in vault at %s.  %s",
      $path,
      defined($manager->config_path)
        ? sprintf("Run `genesis %s do users init` to copy them from the OCFP config, or name the users to add.", $self->env->name)
        : "Name the users to add."
    );
    return 0;
  }
  info("Adding %d users stored in vault at %s", scalar(keys %$vault_users), $path);

  my $resolved = $self->resolve_vault_users($vault_users);
  unless (grep { @{$_->{keys}} } values %$resolved) {
    error("None of the users stored in vault at %s could be added", $path);
    return 0;
  }

  return $self->add_resolved_users($resolved);
}

# }}}
# resolve_vault_users - the keys of each usable vault user, fetched and checked {{{
sub resolve_vault_users {
  my ($self, $vault_users) = @_;
  my %resolved;

  foreach my $name (sort keys %$vault_users) {
    $self->{processed}++;

    if (my $why = $self->account_name_problem($name)) {
      error("Skipped vault user %s: %s", $name, $why);
      $self->{failed}++;
      next;
    }

    my (@keys, $incomplete);
    my $n = 0;
    foreach my $entry (@{$vault_users->{$name}}) {
      $n++;
      if ($self->looks_like_key($entry)) {
        push @keys, $self->accept_keys([$entry], sub { sprintf("entry %d for vault user %s", $n, $name) });
      } elsif ($entry =~ m{^(github|gitlab)/(\S+)$}) {
        # Keys fetched for an account belong to the vault username
        my $result = eval { $self->process_remote_user("$1/$2") };
        push @keys, @{$result->{keys}} if $result && $result->{success};
        $incomplete = 1 if $@ || !$result || $result->{fetch_failed};
        error("Failed processing entry %d for vault user %s: %s", $n, $name, $@ =~ s/^\s+|\s+$//gr) if $@;
      } else {
        warning("Skipped entry %d for vault user %s: it is neither an SSH public key nor a github/ or gitlab/ account", $n, $name);
      }
    }

    $resolved{$name} = {keys => \@keys, complete => !$incomplete};
    if (@keys) {
      $self->{successful}++;
      info("Found %d valid keys for %s in vault", scalar(@keys), $name);
    } else {
      error("No valid SSH keys found for vault user %s", $name);
      $self->{failed}++;
    }
  }

  return \%resolved;
}

# }}}
# add_resolved_users - write the resolved vault users' keys to ops/users.yml {{{
#
# The keys of a user named in $sync, which users init copied from the OCFP
# config, become exactly the keys resolved from that config, so a key taken
# out of the config leaves ops/users.yml.  Every other user's keys are only
# added to.  When an account in a synced user's entries could not be
# fetched, that user's keys are only added to as well, so an outage at
# GitHub or GitLab never removes a key.
sub add_resolved_users {
  my ($self, $resolved, $sync) = @_;
  $sync //= {};
  my $users = $self->parse_yaml($self->{config}{OUTPUT_FILE});

  foreach my $name (sort keys %$resolved) {
    my $keys = $resolved->{$name}{keys};
    if ($sync->{$name} && $resolved->{$name}{complete}) {
      next unless @$keys || $users->{$name};
      $users->{$name} //= {shell => '/bin/bash'};
      my %kept = map { $_ => 1 } @$keys;
      my $dropped = grep { !$kept{$_} } @{$users->{$name}{ssh_keys} || []};
      my %seen;
      $users->{$name}{ssh_keys} = [grep { !$seen{$_}++ } @$keys];
      if (!@$keys) {
        warning("Removed every key of %s from ops/users.yml, because none of its entries in the OCFP config is a usable key", $name);
      } elsif ($dropped) {
        info("Removed %d %s of %s from ops/users.yml that %s no longer in the OCFP config",
          $dropped, $dropped == 1 ? 'key' : 'keys', $name, $dropped == 1 ? 'is' : 'are');
      }
    } else {
      warning("Kept every key of %s in ops/users.yml, because an account in its entries could not be fetched", $name)
        if $sync->{$name};
      $self->process_user_keys($users, $name, $keys) if @$keys;
    }
  }

  return $self->write_users_file('add', $users);
}

# }}}
# account_name_problem - why a vault username cannot be a Linux account, or undef {{{
sub account_name_problem {
  my ($self, $name) = @_;
  return undef if ($name // '') =~ /\A[a-z_][a-z0-9_.-]{0,31}\z/;
  return "its name is not a valid Linux account name, which starts with a lowercase letter or an underscore, ".
         "holds only lowercase letters, digits, underscores, hyphens, and dots, and has at most 32 characters";
}

# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
