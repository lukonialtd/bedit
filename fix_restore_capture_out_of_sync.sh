#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.restorecapture.$TS"

awk '
BEGIN { skip=0 }
/^sub cmd_restore \{/ { skip=1; print_new(); next }
/^\}/ && skip==1 { skip=0; next }
skip==1 { next }
{ print }

function print_new() {
print "sub cmd_restore {"
print "  my ($cmd,$q,$r)=@_;"
print "  die usage_text() unless defined $q && $q ne \x27\x27;"
print ""
print "  my ($f,$b,$l)=resolve_file_target($q);"
print "  my $k = key($b);"
print "  $r = latest_rev($k,$l) if !defined $r || $r eq \x27\x27;"
print "  die \"Revision not found\\n\" unless defined $r && $r =~ /^\\d+$/ && $r >= 1;"
print ""
print "  my %mode = parse_restore_mode($cmd);"
print "  my $bp = revision_backup_path($k,$l,$r);"
print "  my $dp = revision_diff_path($k,$l,$r);"
print ""
print "  die \"Revision not found\\n\" unless -f $bp;"
print "  die \"Target file not found\\n\" unless -e $f;"
print ""
print "  my $latest_r = latest_rev($k,$l);"
print "  if ($latest_r >= 1 && !is_in_sync($f,$latest_r)) {"
print "    write_revision_from_source($f,$b,$l,\x27sync\x27,$f,\x27\x27);"
print "  }"
print ""
print "  my $tmp_before = \"$ROOT/.restore-before-$$-\".basename($f);"
print "  system(\x27cp\x27,\x27--\x27,$f,$tmp_before) == 0 or die \"cannot snapshot current file\\n\";"
print ""
print "  if ($mode{want_backup} && !$mode{want_diff}) {"
print "    system(\x27cp\x27,\x27--\x27,$bp,$f) == 0 or die \"restore failed\\n\";"
print "  } elsif (!$mode{want_backup} && $mode{want_diff}) {"
print "    die \"Diff not found\\n\" unless -f $dp;"
print "    if (!current_file_matches_backup($f,$bp)) {"
print "      my $ok = prompt_yes_no(\"WARNING: current file differs from revision $r backup. Apply diff anyway?\");"
print "      if (!$ok) {"
print "        unlink $tmp_before if -e $tmp_before;"
print "        die \"Aborted\\n\";"
print "      }"
print "    }"
print "    my $patched = \"$ROOT/.restore-patched-$$-\".basename($f);"
print "    patch_quiet_ok(\x27patch\x27,\x27-s\x27,\x27-N\x27,\x27-o\x27,$patched,$f,$dp) or die \"cannot apply diff\\n\";"
print "    system(\x27cp\x27,\x27--\x27,$patched,$f) == 0 or die \"cannot replace target\\n\";"
print "    unlink $patched if -e $patched;"
print "  } elsif ($mode{want_backup} && $mode{want_diff}) {"
print "    if (-f $dp) {"
print "      my $rendered = \"$ROOT/.restore-rendered-$$-\".basename($f);"
print "      patch_quiet_ok(\x27patch\x27,\x27-s\x27,\x27-N\x27,\x27-o\x27,$rendered,$bp,$dp) or die \"cannot apply diff\\n\";"
print "      system(\x27cp\x27,\x27--\x27,$rendered,$f) == 0 or die \"cannot replace target\\n\";"
print "      unlink $rendered if -e $rendered;"
print "    } else {"
print "      system(\x27cp\x27,\x27--\x27,$bp,$f) == 0 or die \"restore failed\\n\";"
print "    }"
print "  } else {"
print "    unlink $tmp_before if -e $tmp_before;"
print "    die usage_text();"
print "  }"
print ""
print "  my $d = diffu($tmp_before,$f,\"$f\\@before_restore\",\"$f\\@$r.restored\");"
print "  my $mode_desc = ($mode{want_backup} && $mode{want_diff}) ? \x27restore-rendered\x27"
print "                : (!$mode{want_backup} && $mode{want_diff}) ? \x27restore-diff\x27"
print "                : \x27restore-backup\x27;"
print "  my $nr = write_revision_from_source($f,$b,$l,$mode_desc,$f,$d);"
print "  unlink $tmp_before if -e $tmp_before;"
print "  print \"restored $f from rev $r as new rev $nr\\n\";"
print "}"
}
' bin/bedit > bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit

echo "[patched] restore now captures out-of-sync live file before restoring"
