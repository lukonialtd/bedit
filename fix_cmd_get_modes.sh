#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.getmodes.$TS"

cat > get_func.new <<'GET'
sub cmd_get {
  my ($cmd,$file,$rev)=@_;

  my ($full,$b,$l)=res($file);
  my $k=key($b);

  my $latest = 0;
  if (!defined $rev || $rev eq '') {
    $rev = latest_rev($k,$l);
    $latest = 1;
  }

  my $want_backup = ($cmd =~ /b/ || $cmd eq '-g');
  my $want_diff   = ($cmd =~ /d/);

  my $bp = backup_path($k,$l,$rev);
  my $dp = diff_path($k,$l,$rev);

  print "FILE: $full\n";
  print "REV: $rev";
  print " (latest)" if $latest;

  if ($want_diff && !$want_backup) {
    print "\nTYPE: diff\n\n";
    print readf($dp);
    return;
  }

  if ($want_backup && !$want_diff) {
    print "\nTYPE: backup\n\n";
    print readf($bp);
    return;
  }

  if ($want_backup && $want_diff) {
    print "\nTYPE: rendered\n\n";
    print readf($bp);
    return;
  }
}
GET

awk '
BEGIN {skip=0}
NR==1 {print; next}
/^sub cmd_get/ {skip=1; next}
skip==1 && /^}/ {skip=0; next}
skip==0 {print}
' bin/bedit > bin/bedit.tmp

cat get_func.new >> bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f get_func.new

echo "[patched] cmd_get modes fixed"
