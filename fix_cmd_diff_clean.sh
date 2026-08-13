#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.cmddiffclean.$TS"

awk '
BEGIN { skip=0 }
/^sub cmd_diff \{/ { skip=1; print_new(); next }
/^\}/ && skip==1 { skip=0; next }
skip==1 { next }
{ print }

function print_new() {
print "sub cmd_diff {"
print "  my ($q,$r1,$r2)=@_;"
print "  die \"usage: bedit -d FILE REV\\n       bedit -d FILE REV1 REV2\\n\""
print "    unless defined $q && defined $r1;"
print ""
print "  die \"usage: bedit -d FILE REV\\n       bedit -d FILE REV1 REV2\\n\""
print "    unless $r1 =~ /^[0-9]+$/ && (!defined($r2) || $r2 eq \"\" || $r2 =~ /^[0-9]+$/);"
print ""
print "  my ($f,$b,$l)=resolve_file_target($q);"
print "  my $k = key($b);"
print ""
print "  my $bp1 = revision_backup_path($k,$l,$r1);"
print "  my $dp1 = revision_diff_path($k,$l,$r1);"
print "  die \"Revision not found\\n\" unless -f $bp1;"
print ""
print "  my $tmp_left = \"$ROOT/.diff-left-$$-\".basename($f);"
print ""
print "  if (-f $dp1) {"
print "    patch_quiet_ok(\"patch\",\"-s\",\"-N\",\"-o\",$tmp_left,$bp1,$dp1)"
print "      or die \"cannot render revision $r1\\n\";"
print "  } else {"
print "    system(\"cp\",\"--\",$bp1,$tmp_left) == 0"
print "      or die \"cannot stage revision $r1\\n\";"
print "  }"
print ""
print "  if (defined $r2 && $r2 ne \"\") {"
print "    my $bp2 = revision_backup_path($k,$l,$r2);"
print "    my $dp2 = revision_diff_path($k,$l,$r2);"
print "    die \"Revision not found\\n\" unless -f $bp2;"
print ""
print "    my $tmp_right = \"$ROOT/.diff-right-$$-\".basename($f);"
print ""
print "    if (-f $dp2) {"
print "      patch_quiet_ok(\"patch\",\"-s\",\"-N\",\"-o\",$tmp_right,$bp2,$dp2)"
print "        or die \"cannot render revision $r2\\n\";"
print "    } else {"
print "      system(\"cp\",\"--\",$bp2,$tmp_right) == 0"
print "        or die \"cannot stage revision $r2\\n\";"
print "    }"
print ""
print "    my $t = diffu($tmp_left,$tmp_right,\"$f\\@$r1\",\"$f\\@$r2\");"
print ""
print "    unlink $tmp_left  if -e $tmp_left;"
print "    unlink $tmp_right if -e $tmp_right;"
print ""
print "    print $t;"
print "    return;"
print "  }"
print ""
print "  die \"Target file not found\\n\" unless -e $f;"
print ""
print "  my $t = diffu($tmp_left,$f,\"$f\\@$r1\",\"$f\\@live\");"
print ""
print "  unlink $tmp_left if -e $tmp_left;"
print ""
print "  print $t;"
print "}"
}
' bin/bedit > bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit

echo "[fixed] cmd_diff cleanly replaced"
