#!/usr/bin/env perl
# Unit tests for hooks/lib/VaultUserManager.pm.
#
# The users addon keeps each user's teams and SSH keys in the vault as JSON
# strings, and a manifest of every user as one more.  The module encodes and
# decodes them with JSON::PP, which ships with Perl, so the addon loads on a
# machine that has no CPAN modules.
#
# Required cases:
#   (a) the module loads.
#   (b) a saved user is stored as JSON strings and reads back unchanged.
#   (c) the manifest lists every saved user, with its keys in a stable order.
#   (d) a manifest or user whose JSON cannot be decoded yields no data.
use strict;
use warnings;
use FindBin;
use Test::More;

my $lib;
BEGIN { $lib = $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib' }
use lib $lib;
use lib "$FindBin::Bin/../../hooks/lib";

# An in-memory vault, with the three calls the module makes.
package FakeVault {
	sub new         { bless({store => {}}, shift) }
	sub get_path    { my ($s, $p) = @_; die "missing\n" unless exists $s->{store}{$p}; $s->{store}{$p} }
	sub set_path    { my ($s, $p, $d) = @_; $s->{store}{$p} = $d; 1 }
	sub delete_path { my ($s, $p) = @_; delete $s->{store}{$p}; 1 }
}
package FakeEnv {
	sub new          { bless({vault => $_[1]}, $_[0]) }
	sub vault        { $_[0]{vault} }
	sub secrets_base { 'secret/lab/jumpbox' }
}
package Genesis::Hook::Addon::Fake {
	sub new { bless({env => $_[1]}, $_[0]) }
	sub env { $_[0]{env} }
}
package main;

subtest '(a) the module loads' => sub {
	ok(eval { require VaultUserManager; 1 }, 'VaultUserManager loads') or diag($@);
};

my $vault = FakeVault->new;
my $manager = VaultUserManager->new(addon => Genesis::Hook::Addon::Fake->new(FakeEnv->new($vault)));
{
	# The module lists vault paths with `safe paths`; answer from the fake.
	no warnings qw(redefine once);
	*VaultUserManager::list = sub { [sort keys %{$vault->{store}}] };
}

my $alice = {
	name     => 'alice',
	shell    => '/bin/zsh',
	teams    => ['ops', 'dev'],
	ssh_keys => ['ssh-ed25519 AAAAexample alice@example'],
};

subtest '(b) a saved user round-trips' => sub {
	ok($manager->save_user($alice), 'saved');
	my $stored = $vault->{store}{'secret/lab/jumpbox/users/alice/metadata'};
	is($stored->{teams}, '["ops","dev"]', 'teams are stored as a JSON string');
	is_deeply($manager->get_user('alice'), $alice, 'reads back unchanged');
	is($manager->get_user('nobody'), undef, 'an unknown user is undef');
};

subtest '(c) the manifest lists every user' => sub {
	ok($manager->save_user({name => 'bob'}), 'saved a second user');
	my $manifest = $vault->{store}{'secret/lab/jumpbox/users/manifest'}{users};
	like($manifest, qr/^\[\{"name":"alice","shell":"\/bin\/zsh","ssh_keys":/, 'keys are in a stable order');
	is_deeply(
		[map { $_->{name} } @{$manager->get_all_users}], ['alice', 'bob'],
		'both users are listed'
	);
	is($manager->get_user('bob')->{shell}, '/bin/bash', 'the shell defaults to bash');
};

subtest '(d) JSON that cannot be decoded' => sub {
	$vault->{store}{'secret/lab/jumpbox/users/manifest'} = {users => 'not json'};
	is_deeply($manager->get_all_users, [], 'a bad manifest lists no users');
	$vault->{store}{'secret/lab/jumpbox/users/carol/metadata'} = {teams => '{broken'};
	is_deeply($manager->get_user('carol')->{teams}, [], 'bad teams become none');
};

done_testing;
