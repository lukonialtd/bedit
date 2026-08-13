#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.ls.header.$TS"

cat > ls_patch.new <<'LS'
  # ---- widths ----
  my $max_file = length("FILE");
  my $max_edit = length("EDIT");
  my $max_user = length("USER");

  for my $item (@items) {
    $max_file = length($item->{path})   if length($item->{path})   > $max_file;
    $max_edit = length($item->{editor}) if length($item->{editor}) > $max_edit;
    $max_user = length($item->{user})   if length($item->{user})   > $max_user;
  }

  my $fmt = "%-${max_file}s  %3s  %-7s  %-12s  %-${max_edit}s  %-${max_user}s\n";

  # ---- header ----
  my $hdr = "\e[38;5;33m";
  my $rst = "\e[0m";

  printf $fmt,
    $hdr."FILE".$rst,
    $hdr."REV".$rst,
    $hdr."TYPE".$rst,
    $hdr."WHEN".$rst,
    $hdr."EDIT".$rst,
    $hdr."USER".$rst;
LS

awk '
BEGIN {done=0}
/# ---- widths ----/ && done==0 {
  while ((getline line < "ls_patch.new") > 0) print line;
  close("ls_patch.new");
  done=1;
  skip=1;
  next
}
skip==1 && /^  # ---- rows ----/ {skip=0}
skip==1 {next}
{print}
' bin/bedit > bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f ls_patch.new

echo "[patched] ls header alignment fixed"
