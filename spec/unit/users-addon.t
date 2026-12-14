#!/usr/bin/env perl
# Unit tests for hooks/addon-users~us.pm.
#
# The addon runs through the real Genesis::Hook::Addon, against a fake
# environment and vault that follow the Genesis 3.2 calls: get(path)
# answers an empty hash for a path with nothing stored, and set_path(path,
# data) adds and replaces keys and keeps the others.  GitHub and GitLab
# lookups are answered from a table, so no test reaches the network.  A
# path can be marked to fail, which models the development Genesis lib,
# whose get raises when a read fails rather than when nothing is stored.  The
# ops/users.yml file is written and read with spruce, as Genesis does.
#
# Required cases:
#   (a) init copies the OCFP config users into the environment's secret,
#       and writes ops/users.yml from that secret.
#   (b) init refuses an environment without the ocfp feature.
#   (c) init refuses when the OCFP config holds no users.
#   (d) add with no usernames writes the environment's vault users into
#       ops/users.yml, keeping the users already there.
#   (e) add with no usernames refuses when vault holds no users.
#   (f) a vault entry that is not a key or an account, or a username that
#       is not valid, is skipped.
#   (g) add with a .pub file still works.
#   (h) remove takes the last user out of the file, reports a user who
#       is not there, and needs a username.
#   (i) ops/users.yml is a plain list, and merging the kit manifests with
#       params.users_file puts its users in the job's users property.
#   (j) a file in the older map shape is read, and rewritten as a list.
#   (k) the addon says when params.users_file does not load ops/users.yml.
#   (l) a rewrite keeps every field of the users already in the file.
#   (m) a key that could break the release's shell quoting is refused from
#       every source, and reported by user and position without its text.
#   (n) vault usernames follow the Linux account rule, with no GitHub
#       lookup for literal keys, and init writes nothing when it will fail.
#   (o) init makes each copied user's keys equal the config's keys, while
#       a bare add and a named add only add keys.
#   (p) a remove that changes nothing says so, and writes nothing.
#   (q) a vault read that raises stops the addon before it writes anything.
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use Test::More;

my $lib;
BEGIN { $lib = $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib' }
use lib $lib;
use lib "$FindBin::Bin/../../hooks/lib";

package FakeVault {
	sub new { bless({store => {}, fail => {}}, shift) }
	sub get {
		my ($s, $p) = @_;
		die "Could not read $p from vault\n" if $s->{fail}{$p};
		return {%{$s->{store}{$p} || {}}};
	}
	sub set_path {
		my ($s, $p, $d) = @_;
		die "set_path given a non-string value\n" if grep { ref } values %$d;
		$s->{store}{$p}{$_} = $d->{$_} for keys %$d;
		return $d;
	}
}
package FakeTop {
	sub new  { bless({dir => $_[1]}, $_[0]) }
	sub path { "$_[0]{dir}/$_[1]" }
}
package FakeKit {
	sub new { bless({}, shift) }
	sub id  { 'jumpbox/dev' }
}
package FakeEnv {
	sub new              { my ($c, %a) = @_; bless({ocfp => 1, params => {users_file => 'ops/users.yml'}, features => [], %a}, $c) }
	sub lookup           { my ($s, $k) = @_; $k =~ s/^params\.// ? $s->{params}{$k} : undef }
	sub features         { @{$_[0]{features}} }
	sub name             { 'lab-jumpbox' }
	sub vault            { $_[0]{vault} }
	sub top              { $_[0]{top} }
	sub secrets_base     { '/secret/lab/jumpbox/' }
	sub is_ocfp          { $_[0]{ocfp} }
	sub ocfp_config_base { die "ocfp_config_base on an env without ocfp\n" unless $_[0]{ocfp}; '/secret/config/lab/mgmt' }
}
package main;

use Genesis qw(load_yaml_file mkfile_or_fail run save_to_json_file);
use JSON::PP;
require "$FindBin::Bin/../../hooks/addon-users~us.pm";

my $CONFIG = '/secret/config/lab/mgmt/jumpbox/users';
my $ENVSEC = '/secret/lab/jumpbox/users';
my %key = map { $_ => "ssh-ed25519 AAAAC3NzaFAKE".uc($_)." $_\@example" } qw(alice alice2 bob zed carol dave old zold);

my %remote = ('github.com/bob-gh' => [$key{bob}]);
my $lookups = 0;
{
	no warnings qw(redefine once);
	*Genesis::Hook::check_minimum_genesis_version = sub { 1 };
	*Service::Github::get_user_ssh_keys = sub {
		my ($s, $user) = @_;
		$lookups++;
		my $keys = $remote{"$s->{domain}/$user"};
		return $keys ? ($keys, undef) : ([], "no such user");
	};
}

sub fresh {
	my (%opts) = @_;
	my $dir = tempdir(CLEANUP => 1);
	my $vault = FakeVault->new;
	my $env = FakeEnv->new(vault => $vault, top => FakeTop->new($dir), %opts);
	return ($env, $vault, "$dir/ops/users.yml");
}

sub run_addon {
	my ($env, @args) = @_;
	my $hook = Genesis::Hook::Addon::Jumpbox::Users->init(
		env => $env, kit => FakeKit->new, script => 'users', args => [@args],
	);
	my ($rc, $log) = (undef, '');
	{
		local *STDERR;
		open(STDERR, '>', \$log) or die "Cannot capture stderr: $!";
		$rc = eval { $hook->perform };
		$log .= "DIED: $@" if $@;
	}
	return ($rc, $log);
}

# loaded - the file as params.users_file loads it: spruce's (( load )) operator
sub loaded {
	my ($file) = @_;
	return undef unless -f $file;
	my $dir = tempdir(CLEANUP => 1);
	save_to_json_file({meta => {path => $file}, users => '(( load meta.path ))'}, "$dir/w.json");
	my (undef, $rc) = run({stderr => 0}, 'spruce merge --prune meta "$1" > "$2"', "$dir/w.json", "$dir/out.yml");
	die "spruce could not load $file\n" if $rc;
	return load_yaml_file("$dir/out.yml")->{users};
}

sub users_in {
	my ($file) = @_;
	my $list = loaded($file);
	return undef unless defined($list);
	die "$file does not hold a list\n" unless ref($list) eq 'ARRAY';
	return {map { $_->{name} => [grep { $_ ne '(( append ))' } @{$_->{ssh_keys}}] } @$list};
}

sub entry_for {
	my ($file, $name) = @_;
	my ($user) = grep { $_->{name} eq $name } @{loaded($file)};
	return $user;
}

subtest '(a) init copies the OCFP config users and writes ops/users.yml' => sub {
	my ($env, $vault, $file) = fresh();
	$vault->{store}{$CONFIG} = {alice => "$key{alice}\n$key{alice2}", bob => 'github/bob-gh'};
	$vault->{store}{$ENVSEC} = {alice => $key{old}, zed => $key{zed}};

	my ($rc, $log) = run_addon($env, 'init');
	ok($rc, 'init succeeds') or diag($log);
	is_deeply($vault->{store}{$ENVSEC},
		{alice => "$key{alice}\n$key{alice2}", bob => 'github/bob-gh', zed => $key{zed}},
		'the config users replace their copies, and other environment users stay');
	is_deeply(users_in($file), {
		alice => [$key{alice}, $key{alice2}],
		bob   => [$key{bob}],
		zed   => [$key{zed}],
	}, 'ops/users.yml holds each user, with account keys under the vault username');
	unlike($log, qr/env_type|mgmt, ocf/, 'no stale environment type messages');
};

subtest '(b) init refuses an environment without the ocfp feature' => sub {
	my ($env, $vault, $file) = fresh(ocfp => 0);
	my ($rc, $log) = run_addon($env, 'init');
	ok(!$rc, 'init fails');
	like($log, qr/ocfp/, 'and says the ocfp feature is needed');
	ok(!-e $file, 'no ops/users.yml is written');
	is_deeply($vault->{store}, {}, 'nothing is written to vault');
};

subtest '(c) init refuses when the OCFP config holds no users' => sub {
	my ($env, $vault, $file) = fresh();
	my ($rc, $log) = run_addon($env, 'init');
	ok(!$rc, 'init fails');
	like($log, qr/\Q$CONFIG\E/, 'and names the path it read');
	ok(!-e $file, 'no ops/users.yml is written');
};

subtest '(d) add with no usernames writes the vault users' => sub {
	my ($env, $vault, $file) = fresh();
	mkdir(File::Basename::dirname($file));
	mkfile_or_fail($file, "users:\n- name: carol\n  shell: /bin/zsh\n  ssh_keys:\n  - (( append ))\n  - $key{carol}\n");
	$vault->{store}{$ENVSEC} = {alice => $key{alice}, bob => 'github/bob-gh'};

	my ($rc, $log) = run_addon($env, 'add');
	ok($rc, 'add succeeds') or diag($log);
	is_deeply(users_in($file), {
		alice => [$key{alice}],
		bob   => [$key{bob}],
		carol => [$key{carol}],
	}, 'the vault users are added beside the users already there');
	is(entry_for($file, 'carol')->{shell}, '/bin/zsh', 'an existing shell is kept');
};

subtest '(e) add with no usernames refuses when vault holds no users' => sub {
	my ($env, $vault, $file) = fresh();
	my ($rc, $log) = run_addon($env, 'add');
	ok(!$rc, 'add fails');
	like($log, qr/\Q$ENVSEC\E/, 'and names the path it read');
	like($log, qr/users init/, 'and points at users init');
	ok(!-e $file, 'no ops/users.yml is written');

	my ($plain) = fresh(ocfp => 0);
	($rc, $log) = run_addon($plain, 'add');
	ok(!$rc, 'add fails without the ocfp feature too');
	unlike($log, qr/users init/, 'and does not point at users init, which needs it');
};

subtest '(f) entries and usernames that cannot be used are skipped' => sub {
	my ($env, $vault, $file) = fresh();
	$vault->{store}{$ENVSEC} = {
		alice       => $key{alice},
		frank       => 'not-a-key',
		'bad_name!' => $key{dave},
		gina        => 'github/no-such-user',
	};
	my ($rc, $log) = run_addon($env, 'add');
	ok($rc, 'add still succeeds for the usable users') or diag($log);
	is_deeply(users_in($file), {alice => [$key{alice}]}, 'only the usable user is written');
	like($log, qr/frank/, 'the entry that is not a key is reported');
	like($log, qr/bad_name!/, 'the invalid username is reported');
	unlike($log, qr/AAAAC3Nza/, 'no key is printed');
};

subtest '(g) add with a .pub file still works' => sub {
	my ($env, $vault, $file) = fresh();
	my $dir = tempdir(CLEANUP => 1);
	mkfile_or_fail("$dir/dave.pub", "$key{dave}\n");
	my ($rc, $log) = run_addon($env, 'add', "$dir/dave.pub");
	ok($rc, 'add succeeds') or diag($log);
	is_deeply(users_in($file), {dave => [$key{dave}]}, 'the file user is written');
};

subtest '(h) remove' => sub {
	my ($env, $vault, $file) = fresh();
	my $dir = tempdir(CLEANUP => 1);
	mkfile_or_fail("$dir/dave.pub", "$key{dave}\n");
	run_addon($env, 'add', "$dir/dave.pub");

	my ($rc, $log) = run_addon($env, 'remove', 'nobody');
	ok($rc, 'removing a user who is not there succeeds');
	like($log, qr/nobody is not in/, 'and says the user is not there');
	like($log, qr/Users removed: 0/, 'and counts no removals');

	($rc, $log) = run_addon($env, 'remove', 'dave');
	ok($rc, 'removing the last user succeeds') or diag($log);
	is_deeply(users_in($file), {}, 'and the file holds no users');

	($rc, $log) = run_addon($env, 'remove');
	ok(!$rc, 'remove with no usernames fails');
};

subtest '(i) the kit manifests load ops/users.yml into the job users' => sub {
	my ($env, $vault, $file) = fresh();
	$vault->{store}{$ENVSEC} = {alice => $key{alice}, bob => 'github/bob-gh'};
	my ($rc, $log) = run_addon($env, 'add');
	ok($rc, 'add succeeds') or diag($log);
	is(ref(loaded($file)), 'ARRAY', 'ops/users.yml holds a plain list');
	unlike(scalar(do { local (@ARGV, $/) = ($file); <> }), qr/\(\(/, 'and no spruce operator');

	(my $root = $file) =~ s{/ops/users\.yml$}{};
	my $kit = "$FindBin::Bin/../..";
	my $dir = tempdir(CLEANUP => 1);
	mkfile_or_fail("$dir/cloud.yml", "networks:\n- name: jumpbox\n  subnets:\n  - range: 10.0.0.0/24\n    static: [10.0.0.10]\n");
	mkfile_or_fail("$dir/env.yml", "params:\n  hostname: lab\n  users_file: ops/users.yml\n");
	local $ENV{GENESIS_ROOT} = $root;
	my ($out, $mrc) = run({stderr => 0},
		'spruce merge --prune meta --prune networks "$1" "$2" "$3" "$4" > "$5"',
		"$dir/cloud.yml", "$kit/manifests/jumpbox.yml", "$kit/manifests/users.yml", "$dir/env.yml", "$dir/manifest.yml");
	is($mrc, 0, 'the kit manifests merge') or diag($out);
	my $manifest = load_yaml_file("$dir/manifest.yml");
	my ($ig) = grep { $_->{name} eq 'jumpbox' } @{$manifest->{instance_groups}};
	my ($job) = grep { $_->{name} eq 'jumpbox' } @{$ig->{jobs}};
	is_deeply($job->{properties}{jumpbox}{users}, [
		{name => 'alice', shell => '/bin/bash', ssh_keys => [$key{alice}]},
		{name => 'bob',   shell => '/bin/bash', ssh_keys => [$key{bob}]},
	], 'the job users property is the list of users, with their keys');
};

subtest '(j) a file in the older map shape is rewritten as a list' => sub {
	my ($env, $vault, $file) = fresh();
	mkdir(File::Basename::dirname($file));
	mkfile_or_fail($file, "users:\n- name: carol\n  shell: /bin/zsh\n  ssh_keys:\n  - (( append ))\n  - $key{carol}\n");
	$vault->{store}{$ENVSEC} = {alice => $key{alice}};
	my ($rc, $log) = run_addon($env, 'add');
	ok($rc, 'add succeeds') or diag($log);
	is(ref(loaded($file)), 'ARRAY', 'the file is now a plain list');
	is_deeply(users_in($file), {alice => [$key{alice}], carol => [$key{carol}]}, 'with the users from both');
};

subtest '(k) the addon says when params.users_file does not load ops/users.yml' => sub {
	my ($env, $vault) = fresh(params => {});
	$vault->{store}{$ENVSEC} = {alice => $key{alice}};
	my ($rc, $log) = run_addon($env, 'add');
	ok($rc, 'add succeeds') or diag($log);
	my @said = ($log =~ /users_file: ops\/users\.yml/g);
	is(scalar(@said), 1, 'and says once to set params.users_file');

	($env, $vault) = fresh();
	$vault->{store}{$ENVSEC} = {alice => $key{alice}};
	($rc, $log) = run_addon($env, 'add');
	unlike($log, qr/does not set params\.users_file|kit\.features/, 'and says nothing when it is set');

	($env, $vault) = fresh(params => {users_file => 'other.yml'}, features => ['users']);
	$vault->{store}{$ENVSEC} = {alice => $key{alice}};
	($rc, $log) = run_addon($env, 'add');
	like($log, qr/users_file to other\.yml/, 'it names a users_file that loads another file');
	like($log, qr/users feature/, 'and a users feature that would merge the list as a manifest');
};

subtest '(l) a rewrite keeps every field of the users already in the file' => sub {
	for my $how (['add'], ['init'], ['remove', 'nobody-else']) {
		my ($env, $vault, $file) = fresh();
		mkdir(File::Basename::dirname($file));
		mkfile_or_fail($file, join("\n",
			"- name: carol", "  shell: /bin/zsh", "  sudo: false", "  password: '!'",
			"  env: {EDITOR: vi}", "  extra: [1, two]", "  ssh_keys:", "  - $key{carol}",
			"- name: nobody-else", "  ssh_keys: [$key{dave}]", ""));
		$vault->{store}{$CONFIG} = $vault->{store}{$ENVSEC} = {carol => $key{alice}};
		my ($rc, $log) = run_addon($env, @$how);
		ok($rc, "$how->[0] succeeds") or diag($log);
		my $carol = entry_for($file, 'carol');
		ok(JSON::PP::is_bool($carol->{sudo}) && !$carol->{sudo}, "$how->[0] keeps sudo: false");
		is($carol->{password}, '!', "$how->[0] keeps the password");
		is_deeply($carol->{env}, {EDITOR => 'vi'}, "$how->[0] keeps env");
		is_deeply($carol->{extra}, [1, 'two'], "$how->[0] keeps a field it does not know");
		is($carol->{shell}, '/bin/zsh', "$how->[0] keeps the shell");
	}
};

subtest '(m) keys that could break shell quoting are refused from every source' => sub {
	my $good = "ssh-ed25519 AAAAC3NzaFAKEGOOD ok\@example";
	my @bad = (
		"ssh-ed25519 AAAAC3NzaFAKEBAD1 bob's laptop",
		"ssh-ed25519 AAAAC3NzaFAKEBAD2 x`id`",
		"ssh-ed25519 AAAAC3NzaFAKEBAD3 \$(id)",
		"ssh-ed25519 AAAAC3NzaFAKEBAD4 a\\b",
		"ssh-ed25519 AAAAC3NzaFAKEBAD5 \"q\"",
		"ssh-ed25519 AAAAC3NzaFAKEBAD6 a;b",
		"ssh-ed25519 AAAAC3NzaFAKEBAD7 a|b",
		"ssh-ed25519 AAAAC3NzaFAKEBAD8 a&b",
		"ssh-ed25519 AAAAC3NzaFAKEBAD9 <a>",
		"ssh-ed25519 AAAAC3NzaFAKEBADA a\tb",
		"ssh-ed25519 AAAAC3NzaFAKEBADB a\x07b",
		"ssh-ed25519 AAAAC3Nza!FAKEBADC",
		"ssh-ed25519",
		"accepts AAAAC3NzaFAKEBADD",
		"ssh-foo AAAAC3NzaFAKEBADE",
	);

	my ($env, $vault, $file) = fresh();
	$vault->{store}{$ENVSEC} = {alice => join("\n", $good, @bad)};
	my ($rc, $log) = run_addon($env, 'add');
	$log =~ s/\s+/ /g;
	ok($rc, 'a bare add succeeds') or diag($log);
	is_deeply(users_in($file), {alice => [$good]}, 'only the safe vault key is written');
	like($log, qr/entry @{[$_ + 2]} for vault user alice/, "vault entry @{[$_ + 2]} is reported") for 0 .. $#bad;
	unlike($log, qr/FAKEBAD/, 'no refused key is printed');

	($env, $vault, $file) = fresh();
	my $dir = tempdir(CLEANUP => 1);
	mkfile_or_fail("$dir/erin.pub", "$good\r\n$bad[0]\n\n$bad[2]\n");
	($rc, $log) = run_addon($env, 'add', "$dir/erin.pub");
	$log =~ s/\s+/ /g;
	ok($rc, 'adding a .pub file succeeds') or diag($log);
	is_deeply(users_in($file), {erin => [$good]}, 'only the safe file key is written');
	like($log, qr/line 2 of \S+erin\.pub for user erin/, 'the refused line is reported');
	like($log, qr/line 4 of \S+erin\.pub for user erin/, 'by its line number');
	unlike($log, qr/FAKEBAD/, 'no refused key is printed');

	($env, $vault, $file) = fresh();
	local $remote{'github.com/frank-gh'} = [$bad[6], $good];
	($rc, $log) = run_addon($env, 'add', 'frank-gh');
	$log =~ s/\s+/ /g;
	ok($rc, 'adding a GitHub account succeeds') or diag($log);
	is_deeply(users_in($file), {'frank-gh' => [$good]}, 'only the safe fetched key is written');
	like($log, qr/key 1 fetched for frank-gh from github/, 'the refused fetched key is reported');
	unlike($log, qr/FAKEBAD/, 'no refused key is printed');
};

subtest '(n) vault usernames follow the Linux account rule' => sub {
	my ($env, $vault, $file) = fresh();
	$vault->{store}{$ENVSEC} = {
		'john.smith' => $key{alice},
		svc_ci       => $key{bob},
		_x9          => $key{zed},
		Upper        => $key{carol},
		'a=b'        => $key{dave},
		'1abc'       => $key{dave},
		('a' x 33)   => $key{dave},
	};
	$lookups = 0;
	my ($rc, $log) = run_addon($env, 'add');
	ok($rc, 'a bare add succeeds') or diag($log);
	is_deeply(users_in($file), {'john.smith' => [$key{alice}], svc_ci => [$key{bob}], _x9 => [$key{zed}]},
		'Linux account names are added, and the others are not');
	like($log, qr/Skipped vault user \Q$_\E:/, "$_ is reported") for ('Upper', 'a=b', '1abc', 'a' x 33);
	is($lookups, 0, 'no account is looked up for users whose entries are keys');

	($env, $vault, $file) = fresh();
	$vault->{store}{$CONFIG} = {'a=b' => $key{alice}, Bad => $key{bob}};
	($rc, $log) = run_addon($env, 'init');
	ok(!$rc, 'init fails when no config user has a valid name');
	ok(!exists $vault->{store}{$ENVSEC}, 'and writes nothing to vault');
	ok(!-e $file, 'or to ops/users.yml');

	($env, $vault, $file) = fresh();
	$vault->{store}{$CONFIG} = {'a=b' => $key{alice}, 'first.last' => $key{bob}};
	($rc, $log) = run_addon($env, 'init');
	ok($rc, 'init succeeds when a config user has a valid name') or diag($log);
	is_deeply($vault->{store}{$ENVSEC}, {'first.last' => $key{bob}}, 'and copies only that user to vault');

	($env, $vault, $file) = fresh();
	$vault->{store}{$CONFIG} = {alice => 'not-a-key', bob => 'github/no-such-user'};
	($rc, $log) = run_addon($env, 'init');
	ok(!$rc, 'init fails when no copied user has a usable key');
	ok(!exists $vault->{store}{$ENVSEC}, 'and writes nothing to vault');
	ok(!-e $file, 'or to ops/users.yml');
};

subtest '(o) init syncs the copied users, and add only adds' => sub {
	my $seed = sub {
		my ($file) = @_;
		mkdir(File::Basename::dirname($file));
		mkfile_or_fail($file, "- name: alice\n  sudo: false\n  ssh_keys: [$key{old}]\n- name: zed\n  ssh_keys: [$key{zold}]\n");
	};

	my ($env, $vault, $file) = fresh();
	$seed->($file);
	$vault->{store}{$CONFIG} = {alice => $key{alice}};
	$vault->{store}{$ENVSEC} = {zed => $key{zed}};
	my ($rc, $log) = run_addon($env, 'init');
	ok($rc, 'init succeeds') or diag($log);
	is_deeply(users_in($file), {alice => [$key{alice}], zed => [$key{zold}, $key{zed}]},
		'a copied user has exactly the config keys, and a user only in vault gains keys');
	ok(!entry_for($file, 'alice')->{sudo}, 'and the synced user keeps its other fields');
	like($log =~ s/\s+/ /gr, qr/Removed 1 key of alice from ops\/users\.yml that is no longer/, 'and it counts the removed key');

	($env, $vault, $file) = fresh();
	$seed->($file);
	$vault->{store}{$ENVSEC} = {alice => $key{alice}};
	($rc, $log) = run_addon($env, 'add');
	ok($rc, 'a bare add succeeds') or diag($log);
	is_deeply(users_in($file)->{alice}, [$key{old}, $key{alice}], 'a bare add keeps the old key');

	($env, $vault, $file) = fresh();
	$seed->($file);
	my $dir = tempdir(CLEANUP => 1);
	mkfile_or_fail("$dir/alice.pub", "$key{alice}\n");
	($rc, $log) = run_addon($env, 'add', "$dir/alice.pub");
	ok($rc, 'a named add succeeds') or diag($log);
	is_deeply(users_in($file)->{alice}, [$key{old}, $key{alice}], 'a named add keeps the old key');

	($env, $vault, $file) = fresh();
	$seed->($file);
	$vault->{store}{$CONFIG} = {alice => "github/no-such-user\n$key{alice}"};
	($rc, $log) = run_addon($env, 'init');
	ok($rc, 'init succeeds when an account cannot be fetched') or diag($log);
	is_deeply(users_in($file)->{alice}, [$key{old}, $key{alice}], 'and keeps that user\'s old keys');
	like($log, qr/Kept every key of alice/, 'and says so');

	($env, $vault, $file) = fresh();
	$seed->($file);
	$vault->{store}{$CONFIG} = {alice => 'not-a-key', bob => 'github/bob-gh'};
	($rc, $log) = run_addon($env, 'init');
	ok($rc, 'init succeeds when one copied user has no usable key') or diag($log);
	is_deeply(users_in($file)->{alice}, [], 'and removes that user\'s keys');
	like($log, qr/Removed every key of alice/, 'and says so');
};

subtest '(p) a remove that changes nothing says so' => sub {
	my ($env, $vault, $file) = fresh();
	my ($rc, $log) = run_addon($env, 'remove', 'nobody');
	ok($rc, 'removing a user from no file succeeds');
	ok(!-e $file, 'and writes no file');
	like($log, qr/unchanged/, 'and says the file is unchanged');
	unlike($log, qr/Successfully updated|has been updated/, 'and does not claim an update');

	mkdir(File::Basename::dirname($file));
	my $text = "- name: carol\n  ssh_keys: [$key{carol}]\n";
	mkfile_or_fail($file, $text);
	($rc, $log) = run_addon($env, 'remove', 'nobody');
	ok($rc, 'removing a user who is not in the file succeeds');
	is(do { local (@ARGV, $/) = ($file); <> }, $text, 'and leaves the file as it was');
	unlike($log, qr/Successfully updated|has been updated/, 'and does not claim an update');
};

subtest '(q) a vault read that raises stops the addon before any write' => sub {
	for my $case (
		[init => $CONFIG], [init => $ENVSEC], [add => $ENVSEC],
	) {
		my ($action, $failing) = @$case;
		my ($env, $vault, $file) = fresh();
		$vault->{store}{$CONFIG} = {alice => $key{alice}};
		$vault->{store}{$ENVSEC} = {zed => $key{zed}};
		$vault->{fail}{$failing} = 1;
		my ($rc, $log) = run_addon($env, $action);
		ok(!$rc, "$action fails when $failing cannot be read");
		like($log, qr/Could not read \Q$failing\E/, 'and the read error reaches the operator');
		is_deeply($vault->{store}{$ENVSEC}, {zed => $key{zed}}, 'and vault is unchanged');
		ok(!-e $file, 'and no ops/users.yml is written');
	}
};

done_testing;
