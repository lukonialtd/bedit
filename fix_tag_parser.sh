#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.tagparse.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("bin/bedit")
s = p.read_text()

old = r'''sub cmd_tag {
  my ($q,$r,@words)=@_;
  die "usage: bedit -tag FILE TAG\n       bedit -tag FILE REV TAG\n"
    unless defined $q && @words;

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);

  my $tag;
  if (defined $r && $r =~ /^\d+$/) {
    $tag = join(' ', @words);
  } else {
    unshift @words, $r if defined $r && $r ne '';
    $r = latest_rev($k,$l);
    $tag = join(' ', @words);
  }

  die "Revision not found\n" unless defined $r && $r =~ /^\d+$/ && $r >= 1;
  my $bp = revision_backup_path($k,$l,$r);
  die "Revision not found\n" unless -f $bp;

  write_tag($f,$b,$l,$r,$tag);
  print "bedit: tagged $f rev $r: $tag\n";
}'''

new = r'''sub cmd_tag {
  my ($q,@rest)=@_;
  die "usage: bedit -tag FILE TAG\n       bedit -tag FILE REV TAG\n"
    unless defined $q && @rest;

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);

  my ($r,$tag);

  if (@rest >= 2 && defined $rest[0] && $rest[0] =~ /^\d+$/) {
    $r   = shift @rest;
    $tag = join(' ', @rest);
  } else {
    $r   = latest_rev($k,$l);
    $tag = join(' ', @rest);
  }

  $tag =~ s/\r//g;
  $tag =~ s/^\s+//;
  $tag =~ s/\s+$//;

  die "usage: bedit -tag FILE TAG\n       bedit -tag FILE REV TAG\n"
    unless defined $tag && length $tag;

  die "Revision not found\n" unless defined $r && $r =~ /^\d+$/ && $r >= 1;
  my $bp = revision_backup_path($k,$l,$r);
  die "Revision not found\n" unless -f $bp;

  write_tag($f,$b,$l,$r,$tag);
  print "bedit: tagged $f rev $r: $tag\n";
}'''

if old not in s:
    raise SystemExit("cmd_tag block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] tag parser fixed"
