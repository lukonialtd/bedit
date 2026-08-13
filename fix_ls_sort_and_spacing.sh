#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.ls.sortspacing.$TS"

cat > ls_patch.new <<'LS'
# --- SORT (newest first per file) ---
@items = sort {
  $a->{path} cmp $b->{path} ||
  $b->{rev}  <=> $a->{rev}  ||
  $a->{type} cmp $b->{type}
} @items;

# --- WIDTH CALC ---
my $max_file = 4;
my $max_edit = 4;
my $max_user = 4;

for my $item (@items) {
  my $flen = length($item->{path});
  my $elen = length($item->{editor} // '');
  my $ulen = length($item->{user}   // '');

  $max_file = $flen if $flen > $max_file;
  $max_edit = $elen if $elen > $max_edit;
  $max_user = $ulen if $ulen > $max_user;
}

my $fmt = "%-${max_file}s  %3s  %-7s  %-12s  %-${max_edit}s  %-${max_user}s\n";

# --- HEADER ---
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
/^@items = sort/ && done==0 {
  while ((getline line < "ls_patch.new") > 0) print line;
  close("ls_patch.new");
  done=1;
  next
}
done==1 && /^my \$max_file/ {skip=1; next}
skip==1 && /^printf/ {skip=0; next}
skip==1 {next}
{print}
' bin/bedit > bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f ls_patch.new

echo "[patched] ls sort + spacing fixed"
