#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs; do
  [ -f "$f" ] && cp -p "$f" "$f.savewatch.$TS"
done

cat > /tmp/write_savewatch_shims.py <<'PY'
from pathlib import Path

template = r'''#!/usr/bin/env perl
use strict; use warnings;
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);

my $SEP='::_::';
my $WRAPPER='__WRAPPER__';
my $EDITOR='__EDITOR__';

sub msg { print "bedit: $_[0]\n"; }

sub home {
  return $ENV{BEDIT_HOME} if $ENV{BEDIT_HOME};
  return "$ENV{HOME}/bedit";
}

my $ROOT=home();

my %C=(
  Access=>"${ROOT}/access",
  Backups=>"${ROOT}/backups",
  Edits=>"${ROOT}/edits",
  Dirs=>"${ROOT}/dirs",
  keepBackupIfNoEdit=>1
);

for my $d (values %C){ make_path($d) unless -d $d }

sub res {
  my($a)=@_;
  my $f=($a=~m{^/})?$a:getcwd()."/$a";
  return($f,dirname($f),basename($f));
}

sub watch_loop {
  my ($files)=@_;

  my %last;

  for my $f (@$files){
    next unless -e $f;
    my @s=stat($f);
    $last{$f}="$s[9]:$s[7]";
  }

  while(1){
    sleep 1;

    for my $f (@$files){
      next unless -e $f;

      my @s=stat($f);
      my $now="$s[9]:$s[7]";

      if(!defined $last{$f} || $now ne $last{$f}){
        $last{$f}=$now;

        msg("detected save on $f");
      }
    }
  }
}

my @files = grep { $_ !~ /^-/ } @ARGV;

my $pid=fork();
if($pid==0){
  watch_loop(\@files);
  exit 0;
}

system($EDITOR, @ARGV);
kill 9, $pid;
'''

wrappers = {
    "bin/bed": ("bed","ed"),
    "bin/bvi": ("bvi","vi"),
    "bin/bnano": ("bnano","nano"),
    "bin/bpico": ("bpico","pico"),
    "bin/bemacs": ("bemacs","emacs"),
}

for fn,(w,e) in wrappers.items():
    p=Path(fn)
    if p.exists():
        p.write_text(template.replace("__WRAPPER__",w).replace("__EDITOR__",e))
PY

python3 /tmp/write_savewatch_shims.py

chmod +x bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs

echo "[patched] save watcher basic version installed"
