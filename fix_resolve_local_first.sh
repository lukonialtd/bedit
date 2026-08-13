#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.resolvelocal.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("bin/bedit")
s = p.read_text()

old = r'''sub resolve_file_target {
  my ($q)=@_;
  die "no file\n" unless defined $q && $q ne '';
  return res($q) if $q =~ m{^/};
  my @rows = sort { $b->{epoch} <=> $a->{epoch} } matching_rows_for_query($q);
  return @rows ? res($rows[0]{path}) : res($q);
}'''

new = r'''sub resolve_file_target {
  my ($q)=@_;
  die "no file\n" unless defined $q && $q ne '';

  return res($q) if $q =~ m{^/};

  my @rows = matching_rows_for_query($q);

  my $cwd = abs_path(getcwd()) || getcwd();
  my $local = "$cwd/$q";

  for my $row (@rows) {
    return res($local) if $row->{path} eq $local;
  }

  @rows = sort { $b->{epoch} <=> $a->{epoch} } @rows;
  return @rows ? res($rows[0]{path}) : res($q);
}'''

if old not in s:
    raise SystemExit("resolve_file_target block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] local file resolution now preferred for get/diff/restore/goto/tag"
