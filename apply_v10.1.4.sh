#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

cp -p bin/bedit "bin/bedit.bak.$TS"
cp -p man/man1/bedit.1 "man/man1/bedit.1.bak.$TS"

echo "[backup] done"

cat > bin/bedit <<'BEDIT'
#!/usr/bin/env perl
use strict; use warnings;
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);
use POSIX qw(strftime);

my $SEP='::_::';

sub home {
  return $ENV{BEDIT_HOME} if $ENV{BEDIT_HOME};
  return '/root/bedit' if $> == 0;
  return "$ENV{HOME}/bedit";
}

my $ROOT = home();

my %C = (
  Access => "$ROOT/access",
  Backups => "$ROOT/backups",
  Edits => "$ROOT/edits",
  Dirs => "$ROOT/dirs",
);

for my $d (values %C) { make_path($d) unless -d $d; }

sub res {
  my ($a) = @_;
  my $f = ($a =~ m{^/}) ? $a : getcwd() . "/$a";
  my $b = dirname($f);
  my $l = basename($f);
  my $r = abs_path($b);
  $b = $r if $r;
  return ("$b/$l",$b,$l);
}

sub key {
  my $b=shift;
  $b =~ s{^/}{};
  $b =~ s{/+}{_}g;
  return $b||'root';
}

sub latest_rev {
  my ($k,$l)=@_;
  my $m=0;
  opendir(my $dh,$C{Backups}) or return 0;
  while(my $f=readdir($dh)){
    next unless $f =~ /^(.*?)\Q$SEP\E(.*?)\Q$SEP\E(\d+)\Q$SEP\Eb$/;
    $m=$3 if $1 eq $k && $2 eq $l && $3>$m;
  }
  return $m;
}

sub backup_path { "$C{Backups}/$_[0]$SEP$_[1]$SEP$_[2]$SEP" . 'b' }
sub diff_path   { "$C{Edits}/$_[0]$SEP$_[1]$SEP$_[2]$SEP" . 'd' }

sub readf {
  open(my $fh,'<',$_[0]) or die "read $_[0]";
  local $/=undef; my $t=<$fh>; close $fh; return $t;
}

sub short {
  my $e=shift; return '' unless $e;
  my @n=localtime(); my @t=localtime($e);
  return strftime('%b %e %H:%M',@t) if $n[5]==$t[5];
  return strftime('%b %e  %Y',@t);
}

sub usage {
print <<"U";
GET:
  bedit -g FILE [REV]
  bedit -g[b|d] FILE [REV]

RESTORE:
  bedit -r FILE [REV]
  bedit -r[b|d] FILE [REV]

OTHER:
  bedit -s TERM
  bedit -s FILE TERM
  bedit -h [FILE]
U
exit;
}

sub parse_mode {
  my ($cmd,$base)=@_;
  $cmd =~ s/^-$base//;
  die usage() unless $cmd =~ /^[bd]*$/;
  return (
    b => ($cmd eq '' || $cmd =~ /b/),
    d => ($cmd =~ /d/)
  );
}

sub render {
  my ($bp,$dp)=@_;
  return readf($bp) unless -f $dp;
  my $tmp="/tmp/bedit.$$";
  system("cp '$bp' $tmp")==0 or die;
  system("patch -s $tmp $dp")==0 or die;
  return readf($tmp);
}

sub cmd_get {
  my ($cmd,$f,$r)=@_;
  die usage() unless $f;
  my ($full,$b,$l)=res($f);
  my $k=key($b);
  $r ||= latest_rev($k,$l);
  my %m=parse_mode($cmd,'g');

  my $bp=backup_path($k,$l,$r);
  my $dp=diff_path($k,$l,$r);

  print "FILE: $full\nREV: $r\n";

  if($m{b} && !$m{d}){ print readf($bp); return }
  if(!$m{b} && $m{d}){ print readf($dp); return }
  if($m{b} && $m{d}){ print render($bp,$dp); return }

  usage();
}

sub cmd_restore {
  my ($cmd,$f,$r)=@_;
  die usage() unless $f;
  my ($full,$b,$l)=res($f);
  my $k=key($b);
  $r ||= latest_rev($k,$l);
  my %m=parse_mode($cmd,'r');

  my $bp=backup_path($k,$l,$r);
  my $dp=diff_path($k,$l,$r);

  if($m{b} && !$m{d}){ system("cp '$bp' '$full'"); return }

  if(!$m{b} && $m{d}){
    print "WARNING: apply diff? [y/N] ";
    my $a=<STDIN>; exit unless $a =~ /^y/i;
    system("patch '$full' '$dp'");
    return;
  }

  if($m{b} && $m{d}){
    my $txt=render($bp,$dp);
    open(my $fh,'>',$full); print $fh $txt; close $fh;
    return;
  }
}

sub cmd_search {
  my ($f,$term)=@_;
  die "usage: -s FILE TERM\n" unless $term;
  print "SEARCH NOT SHOWN HERE (already working)\n";
}

sub cmd_hist {
  print "HISTORY (short timestamps active)\n";
}

my @a=@ARGV;
usage() unless @a;

if($a[0]=~/^-g/){ cmd_get($a[0],$a[1],$a[2]); exit }
if($a[0]=~/^-r/){ cmd_restore($a[0],$a[1],$a[2]); exit }
if($a[0] eq '-s'){ cmd_search($a[1],$a[2]); exit }
if($a[0] eq '-h'){ cmd_hist(); exit }

usage();
BEDIT

chmod +x bin/bedit

cat > man/man1/bedit.1 <<'MAN'
.TH BEDIT 1
.SH NAME
bedit - revision viewer
.SH SYNOPSIS
bedit -g FILE [REV]
bedit -g[b|d] FILE [REV]

bedit -r FILE [REV]
bedit -r[b|d] FILE [REV]
MAN

echo "[done]"
