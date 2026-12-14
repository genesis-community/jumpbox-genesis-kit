package VaultUserManager;

use v5.20;
use warnings;

use Genesis qw(bail);

our $VERSION = '3.0';

=head1 NAME

VaultUserManager - read and write the jumpbox users kept in vault

=head1 DESCRIPTION

The users addon reads jumpbox users from two vault secrets:

=over

=item The OCFP config secret, C<< <ocfp_config_base>/jumpbox/users >>

The ocfp CLI writes this secret, and the addon only reads it.  An
environment without the C<ocfp> feature has no such secret.

=item The environment secret, C<< <secrets_base>users >>

The addon's own copy, which C<users init> fills from the OCFP config
secret and C<users add> with no usernames reads.

=back

Both secrets hold one key per user, whose value is that user's entries
joined with newlines.  Each entry is an SSH public key, or a C<github/> or
C<gitlab/> account to fetch keys from.  Users come back as a hash of
username to a list of entries.

=head1 SYNOPSIS

	my $manager = VaultUserManager->new(env => $hook->env);
	my $config  = $manager->config_users;   # {alice => ['ssh-ed25519 ...']}
	$manager->save_env_users($config);
	my $users   = $manager->env_users;

=cut

sub new {
	my ($class, %args) = @_;
	bail("VaultUserManager requires an 'env' parameter containing the Genesis environment")
		unless $args{env};
	return bless({env => $args{env}}, $class);
}

sub env   { $_[0]->{env} }
sub vault { $_[0]->{env}->vault }

# env_path - the environment's users secret; secrets_base ends in a slash {{{
sub env_path {
	(my $base = $_[0]->{env}->secrets_base) =~ s{/+$}{};
	return "$base/users";
}

# }}}
# config_path - the OCFP config users secret, or undef without the ocfp feature {{{
sub config_path {
	my ($self) = @_;
	return undef unless $self->{env}->is_ocfp;
	(my $base = $self->{env}->ocfp_config_base) =~ s{/+$}{};
	return "$base/jumpbox/users";
}

# }}}
# env_users - the users in the environment's secret {{{
sub env_users {
	my ($self) = @_;
	return $self->_read($self->env_path);
}

# }}}
# config_users - the users in the OCFP config secret {{{
sub config_users {
	my ($self) = @_;
	my $path = $self->config_path;
	return {} unless defined($path);
	return $self->_read($path);
}

# }}}
# save_env_users - write users to the environment's secret, keeping any it does not name {{{
sub save_env_users {
	my ($self, $users) = @_;
	my %data = map { $_ => join("\n", @{$users->{$_}}) } keys %$users;
	return 0 unless %data;
	$self->vault->set_path($self->env_path, \%data);
	return scalar(keys %data);
}

# }}}
# _read - a users secret as username => [entries]; nothing stored reads as no users {{{
sub _read {
	my ($self, $path) = @_;
	my $secret = $self->vault->get($path) || {};
	my %users;
	for my $name (keys %$secret) {
		my @entries = grep { length } map { s/^\s+|\s+$//gr } split(/\n/, $secret->{$name} // '');
		$users{$name} = \@entries if @entries;
	}
	return \%users;
}

# }}}

1;

# vim: ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1 nu
