#!/usr/bin/env perl
# Unit tests for hooks/lib/VaultUserManager.pm.
#
# The users addon reads jumpbox users from two vault secrets.  The OCFP
# config secret, <ocfp_config_base>/jumpbox/users, is written by the ocfp
# CLI.  The environment secret, <secrets_base>users, is the addon's own
# copy.  Both hold one key per user, whose value is that user's entries
# joined with newlines.  Each entry is an SSH public key or a github/ or
# gitlab/ account.
#
# The fake vault and environment below follow the real Service::Vault and
# Genesis::Env calls in Genesis 3.2: get(path) answers an empty hash for a
# path with nothing stored, set_path(path, data) adds and replaces keys and
# keeps the others, and secrets_base ends in a slash.
#
# Required cases:
#   (a) the module loads, and needs an environment.
#   (b) the environment path has no doubled slash.
#   (c) a path with nothing stored yields no users.
#   (d) saved users read back, and a save keeps the users it does not name.
#   (e) the OCFP config users are read from the secret the ocfp CLI writes.
#   (f) an environment without the ocfp feature has no config users.
#   (g) a read that raises, as the development Genesis lib's get does when
#       a read fails, reaches the caller rather than reading as no users.
use strict;
use warnings;
use FindBin;
use Test::More;

my $lib;
BEGIN { $lib = $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib' }
use lib $lib;
use lib "$FindBin::Bin/../../hooks/lib";

package FakeVault {
	sub new { bless({store => {}, calls => [], fail => {}}, shift) }
	sub get {
		my ($s, $p) = @_;
		push @{$s->{calls}}, $p;
		die "Could not read $p from vault\n" if $s->{fail}{$p};
		return {%{$s->{store}{$p} || {}}};
	}
	sub set_path {
		my ($s, $p, $d) = @_;
		push @{$s->{calls}}, $p;
		die "set_path given a non-string value\n" if grep { ref } values %$d;
		$s->{store}{$p}{$_} = $d->{$_} for keys %$d;
		return $d;
	}
}
package FakeEnv {
	sub new              { my ($c, %a) = @_; bless({ocfp => 1, %a}, $c) }
	sub vault            { $_[0]{vault} }
	sub secrets_base     { '/secret/lab/jumpbox/' }
	sub is_ocfp          { $_[0]{ocfp} }
	sub ocfp_config_base { die "ocfp_config_base on an env without ocfp\n" unless $_[0]{ocfp}; '/secret/config/lab/mgmt' }
}
package main;

my $alice_keys = "ssh-ed25519 AAAAC3NzaFAKEKEYONE alice\@example\nssh-ed25519 AAAAC3NzaFAKEKEYTWO alice\@laptop";

subtest '(a) the module loads, and needs an environment' => sub {
	ok(eval { require VaultUserManager; 1 }, 'VaultUserManager loads') or diag($@);
	ok(!eval { VaultUserManager->new(); 1 }, 'new without an environment dies');
};

my $vault = FakeVault->new;
my $manager = VaultUserManager->new(env => FakeEnv->new(vault => $vault));

subtest '(b) the environment path has no doubled slash' => sub {
	is($manager->env_path, '/secret/lab/jumpbox/users', 'the users secret sits under secrets_base');
};

subtest '(c) a path with nothing stored yields no users' => sub {
	is_deeply($manager->env_users, {}, 'no users');
};

subtest '(d) saved users read back' => sub {
	is($manager->save_env_users({alice => [split /\n/, $alice_keys], bob => ['github/bob-gh']}), 2, 'saved two users');
	is_deeply($vault->{store}{'/secret/lab/jumpbox/users'},
		{alice => $alice_keys, bob => 'github/bob-gh'},
		'one key per user, with entries joined by newlines');
	$manager->save_env_users({carol => ['gitlab/carol']});
	is_deeply([sort keys %{$manager->env_users}], [qw(alice bob carol)], 'a later save keeps the other users');
	is_deeply($manager->env_users->{alice}, [split /\n/, $alice_keys], 'entries read back as a list');
	ok(!grep({ m{//} } @{$vault->{calls}}), 'no vault call used a doubled slash');
};

subtest '(e) the OCFP config users' => sub {
	is($manager->config_path, '/secret/config/lab/mgmt/jumpbox/users', 'the path the ocfp CLI writes');
	$vault->{store}{'/secret/config/lab/mgmt/jumpbox/users'} = {
		alice => "$alice_keys\n",
		dave  => "  github/dave-gh  \n\n",
		erin  => '',
	};
	is_deeply($manager->config_users, {
		alice => [split /\n/, $alice_keys],
		dave  => ['github/dave-gh'],
	}, 'entries are trimmed, and a user with none is left out');
};

subtest '(f) an environment without the ocfp feature' => sub {
	my $plain = VaultUserManager->new(env => FakeEnv->new(vault => $vault, ocfp => 0));
	is($plain->config_path, undef, 'has no config path');
	is_deeply($plain->config_users, {}, 'and no config users');
};

subtest '(g) a read that raises reaches the caller' => sub {
	my $failing = FakeVault->new;
	$failing->{fail}{$_} = 1 for '/secret/lab/jumpbox/users', '/secret/config/lab/mgmt/jumpbox/users';
	my $m = VaultUserManager->new(env => FakeEnv->new(vault => $failing));
	ok(!eval { $m->env_users; 1 }, 'env_users raises');
	like($@, qr/Could not read/, 'with the read error');
	ok(!eval { $m->config_users; 1 }, 'config_users raises');
};

done_testing;
