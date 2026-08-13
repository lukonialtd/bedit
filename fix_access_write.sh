#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.accessfix.$TS"

cat > write_fix.new <<'FIX'
sub write_revision_from_source {
  my ($full,$b,$l,$editor,$source_path,$diff_text)=@_;

  my $k = key($b);

  # 🔥 FORCE correct repo root
  make_path($C{Access}) unless -d $C{Access};
  make_path($C{Backups}) unless -d $C{Backups};
  make_path($C{Edits}) unless -d $C{Edits};

  my $r = latest_rev($k,$l) + 1;
  my $t = time();
  my $stamp = strftime('%Y-%m-%d %H:%M:%S %z',gmtime($t));

  # access
  my $a = "$C{Access}/$k$SEP$l$SEP$r$SEP" . 'a';
  open(my $af,'>',$a) or die "cannot write access record $a\n";
  print $af "$t\t$stamp\t$full\t$editor\n";
  close($af);

  # backup
  my $bp = "$C{Backups}/$k$SEP$l$SEP$r$SEP" . 'b';
  system('cp','--',$source_path,$bp) == 0 or die "backup failed $bp\n";

  # diff
  if (defined $diff_text && length($diff_text)) {
    my $df = "$C{Edits}/$k$SEP$l$SEP$r$SEP" . 'd';
    open(my $fh,'>',$df) or die "cannot write diff record $df\n";
    print $fh $diff_text;
    close($fh);
  }

  return $r;
}
FIX

awk '
BEGIN {skip=0}
NR==1 {print; next}
/^sub write_revision_from_source/ {skip=1; next}
skip==1 && /^}/ {skip=0; next}
skip==0 {print}
' bin/bedit > bin/bedit.tmp

cat write_fix.new >> bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f write_fix.new

echo "[patched] write path fixed"
