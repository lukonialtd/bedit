#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

cp -p bin/bedit "bin/bedit.wrapfix.$TS"
for f in bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs; do
  [ -f "$f" ] && cp -p "$f" "$f.wrapfix.$TS"
done

python3 - <<'PY'
from pathlib import Path
import re

# ---------- patch bin/bedit ----------
p = Path("bin/bedit")
s = p.read_text()

if "sub msg {" not in s:
    s = s.replace(
        "sub short_stamp {\n",
        "sub msg {\n  my ($m)=@_;\n  print \"bedit: $m\\n\";\n}\n\nsub short_stamp {\n",
        1
    )

# cmd_diff: support `bedit -d FILE REV` => diff rev vs live file
s = re.sub(
r'''sub cmd_diff \{
  my \(\$q,\$r1,\$r2\)=\@_;
  die "usage: bedit -d FILE REV1 REV2\\n" unless defined \$q && defined \$r1 && defined \$r2;
  die "usage: bedit -d FILE REV1 REV2\\n" unless \$r1 =~ /\^\\d\+\$/ && \$r2 =~ /\^\\d\+\$/;

  my \(\$f,\$b,\$l\)=resolve_file_target\(\$q\);
  my \$k = key\(\$b\);
  my \$left  = revision_backup_path\(\$k,\$l,\$r1\);
  my \$right = revision_backup_path\(\$k,\$l,\$r2\);
  die "Revision not found\\n" unless -f \$left && -f \$right;

  my \$t = diffu\(\$left,\$right,"\$f\\\@\$r1","\$f\\\@\$r2"\);
  print \$t;
\}''',
'''sub cmd_diff {
  my ($q,$r1,$r2)=@_;
  die "usage: bedit -d FILE REV\\n       bedit -d FILE REV1 REV2\\n"
    unless defined $q && defined $r1;
  die "usage: bedit -d FILE REV\\n       bedit -d FILE REV1 REV2\\n"
    unless $r1 =~ /^\\d+$/ && (!defined($r2) || $r2 eq '' || $r2 =~ /^\\d+$/);

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);
  my $left = revision_backup_path($k,$l,$r1);
  die "Revision not found\\n" unless -f $left;

  if (defined $r2 && $r2 ne '') {
    my $right = revision_backup_path($k,$l,$r2);
    die "Revision not found\\n" unless -f $right;
    my $t = diffu($left,$right,"$f\\@$r1","$f\\@$r2");
    print $t;
    return;
  }

  die "Target file not found\\n" unless -e $f;
  my $t = diffu($left,$f,"$f\\@$r1","$f\\@live");
  print $t;
}''',
s,
flags=re.S
)

# restore status messages prefixed
s = s.replace(
    '  print "restored $f from rev $r as new rev $nr\\n";',
    '  msg("restored $f from rev $r as new rev $nr");'
)

# usage text tweak
s = s.replace(
    '    "  bedit -d FILE REV1 REV2\\n",\n',
    '    "  bedit -d FILE REV\\n",\n    "  bedit -d FILE REV1 REV2\\n",\n',
    1
)

p.write_text(s)

# ---------- rewrite editor shims ----------
shim_template = r'''#!/usr/bin/env perl
use strict; use warnings;
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);
use POSIX qw(strftime);

my $SEP='::_::';
my $WRAPPER='__WRAPPER__';
my $EDITOR='__EDITOR__';

sub msg {
  my ($m)=@_;
  print "bedit: $m\n";
}

sub home {
  return $ENV{BEDIT_HOME} if defined $ENV{BEDIT_HOME} && $ENV{BEDIT_HOME} ne '';
  return "$ENV{HOME}/bedit" if defined $ENV{HOME} && $ENV{HOME} ne '';
  my @pw=getpwuid($<);
  return "$pw[7]/bedit" if @pw;
  die "no home\n";
}

my $ROOT=home();

my %C=(
  Access              => "$ROOT/access",
  Backups             => "$ROOT/backups",
  Edits               => "$ROOT/edits",
  Dirs                => "$ROOT/dirs",
  keepBackupIfNoEdit  => 1,
  ColorDiff           => 1,
  DiffTailLines       => 20,
  EnableEditorLocks   => 0,
  exclude             => '*.log,*::_::a,*::_::b,*::_::d'
);

sub expand_home_path {
  my ($v)=@_;
  return $v unless defined $v;
  my $home = defined $ENV{HOME} && $ENV{HOME} ne '' ? $ENV{HOME} : (getpwuid($<))[7];
  return $v unless defined $home && $home ne '';
  $v =~ s{^~(?=/|$)}{$home};
  return $v;
}

sub load_config {
  my ($file)=@_;
  return unless defined $file && -f $file;

  open(my $fh,'<',$file) or die "cannot read $file\n";
  while (my $line = <$fh>) {
    chomp($line);
    $line =~ s/\r$//;
    $line =~ s/^\s+//;
    $line =~ s/\s+$//;
    next if $line eq '' || $line =~ /^\#/;
    next unless $line =~ /^([A-Za-z][A-Za-z0-9_]*)=(.*)$/;

    my ($k,$v)=($1,$2);
    $v =~ s/^\s+//;
    $v =~ s/\s+$//;
    $v = expand_home_path($v);

    if ($k =~ /^(Access|Backups|Edits|Dirs)$/) {
      $C{$k} = $v;
    } elsif ($k =~ /^(keepBackupIfNoEdit|ColorDiff|DiffTailLines|EnableEditorLocks)$/) {
      $C{$k} = $v;
    } elsif ($k eq 'exclude') {
      $C{$k} = $v;
    }
  }
  close($fh);
}

load_config(expand_home_path('~/.bedit'));

for my $d ($C{Access},$C{Backups},$C{Edits},$C{Dirs}) {
  make_path($d) unless -d $d;
}

sub res {
  my($a)=@_;
  die "no file\n" unless defined $a && $a ne '';
  my $f=($a=~m{^/})?$a:getcwd()."/$a";
  my $b=dirname($f);
  my $l=basename($f);
  my $r=abs_path($b);
  $b=$r if defined $r;
  return("$b/$l",$b,$l);
}

sub key {
  my $b=shift;
  $b =~ s{^/}{};
  $b =~ s{/+}{_}g;
  $b =~ s{[^A-Za-z0-9._-]}{_}g;
  return $b eq '' ? 'root' : $b;
}

sub latest {
  my($k,$l)=@_;
  my $m=0;
  opendir(my $dh,$C{Backups}) or return 0;
  while(my $f=readdir($dh)){
    next unless $f =~ /^(.*?)\Q$SEP\E(.*?)\Q$SEP\E(\d+)\Q$SEP\Eb$/;
    $m=$3 if $1 eq $k && $2 eq $l && $3>$m;
  }
  closedir($dh);
  return $m;
}

sub meta {
  my($k,$b)=@_;
  my $d="$C{Dirs}/$k";
  make_path($d) unless -d $d;
  open(my $fh,'>',"$d/.branch") or die "cannot write branch meta\n";
  print $fh "$b\n";
  close($fh);
}

sub linki {
  my($kind,$k,$l,$r,$p)=@_;
  my $d="$C{Dirs}/$k";
  make_path($d) unless -d $d;
  my $ln="$d/$l$SEP$r$SEP$kind";
  unlink $ln if -e $ln || -l $ln;
  symlink($p,$ln);
}

sub diffu {
  my($l,$r,$ll,$rl)=@_;
  my $t=qx(diff -u -- "$l" "$r");
  my $s=$? >> 8;
  die "diff failed\n" if $s>1;
  $t =~ s{^\Q--- $l\E}{--- $ll}m;
  $t =~ s{^\Q\+\+\+ $r\E}{+++ $rl}m;
  return $t;
}

sub color {
  my($x)=@_;
  return $x unless $C{ColorDiff} && -t STDOUT;
  return "\e[32m$x\e[0m" if $x =~ /^\+/ && $x !~ /^\+\+\+/;
  return "\e[31m$x\e[0m" if $x =~ /^-/ && $x !~ /^---/;
  return "\e[36m$x\e[0m" if $x =~ /^@@/;
  return $x;
}

sub dtail {
  my($d)=@_;
  my @l=split /\n/,$d;
  my $n=$C{DiffTailLines};
  $n=20 unless defined $n && $n =~ /^\d+$/;
  @l=@l[-$n..-1] if @l>$n;
  print color($_),"\n" for @l;
}

sub excluded {
  my($path,$leaf)=@_;
  my @p=grep { $_ ne '' } split(/\s*,\s*/,($C{exclude}//''));
  for my $pat (@p){
    my $re=quotemeta($pat);
    $re =~ s/\\\*/.*/g;
    return 1 if $path =~ /^$re$/ || $leaf =~ /^$re$/;
  }
  return 0;
}

sub revision_backup_path { my ($k,$l,$r)=@_; return "$C{Backups}/$k$SEP$l$SEP$r$SEP".'b'; }
sub revision_diff_path   { my ($k,$l,$r)=@_; return "$C{Edits}/$k$SEP$l$SEP$r$SEP".'d'; }

sub write_rev {
  my($full,$b,$l,$editor,$src,$diff)=@_;
  my $k=key($b);
  meta($k,$b);
  my $r=latest($k,$l)+1;
  my $t=time();
  my $a="$C{Access}/$k$SEP$l$SEP$r$SEP".'a';
  open(my $af,'>',$a) or die "cannot write access record\n";
  print $af "$t\t".strftime('%Y-%m-%d %H:%M:%S %z',gmtime($t))."\t$full\t$editor\n";
  close($af);
  linki('a',$k,$l,$r,$a);

  my $bp=revision_backup_path($k,$l,$r);
  system('cp','--',$src,$bp)==0 or die "Backup failed to $bp\n";
  linki('b',$k,$l,$r,$bp);

  if(defined $diff && length($diff)){
    my $df=revision_diff_path($k,$l,$r);
    open(my $fh,'>',$df) or die "cannot write diff record\n";
    print $fh $diff;
    close($fh);
    linki('d',$k,$l,$r,$df);
  }
  return $r;
}

sub option_takes_value {
  my ($arg)=@_;
  return 1 if $arg =~ /^-(?:t|T|c|S|u|U|i)$/;
  return 1 if $arg =~ /^-(?:o|O|p|q)$/ && $arg eq '-o' || $arg eq '-O' || $arg eq '-p' || $arg eq '-q';
  return 0;
}

sub collect_file_targets {
  my (@args)=@_;
  my @targets;
  my $consume_next = 0;

  for my $arg (@args) {
    if ($consume_next) {
      $consume_next = 0;
      next;
    }

    if ($arg eq '--') {
      next;
    }

    if ($arg =~ /^\+/) {
      next;
    }

    if (option_takes_value($arg)) {
      $consume_next = 1;
      next;
    }

    if ($arg =~ /^-/) {
      next;
    }

    push @targets, $arg;
  }

  return @targets;
}

my @editor_args=@ARGV;
my @file_targets=collect_file_targets(@editor_args);

my @tracked;
for my $arg (@file_targets){
  my($f,$b,$l)=res($arg);

  next if -d $f;
  next if excluded($f,$l);

  if(!-e $f){
    open(my $fh,'>',$f) or die "cannot create $f\n";
    close($fh);
  }

  my $tmp="$ROOT/.before-$$-$l";
  system('cp','--',$f,$tmp)==0 or die "Cannot snapshot\n";
  push @tracked,[$f,$b,$l,$tmp];
}

my $editor = $ENV{BEDIT_EDITOR} || $ENV{EDITOR} || $EDITOR;
system($editor,@editor_args);
my $rc = $? >> 8;
exit($rc) if $rc != 0;

for my $t (@tracked){
  my($f,$b,$l,$tmp)=@$t;
  my $d=diffu($tmp,$f,$tmp,$f);

  if(length $d){
    dtail($d);
    my $r=write_rev($f,$b,$l,$editor,$tmp,$d);
    msg("accessed and edited $l, revision $r");
  } else {
    if($C{keepBackupIfNoEdit}){
      my $r=write_rev($f,$b,$l,$editor,$tmp,'');
      msg("accessed but didn't edit $l, revision $r");
    } else {
      msg("accessed but didn't edit $l");
    }
  }

  unlink $tmp if -e $tmp;
}
'''

wrappers = {
    "bin/bed": ("bed", "ed"),
    "bin/bvi": ("bvi", "vi"),
    "bin/bnano": ("bnano", "nano"),
    "bin/bpico": ("bpico", "pico"),
    "bin/bemacs": ("bemacs", "emacs"),
}

for fn, (wrapper, editor) in wrappers.items():
    path = Path(fn)
    if path.exists():
        path.write_text(shim_template.replace("__WRAPPER__", wrapper).replace("__EDITOR__", editor))
PY

chmod +x bin/bedit bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs
echo "[patched] wrappers + msgs + diff"
