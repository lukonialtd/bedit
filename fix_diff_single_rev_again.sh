#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.diffsingle2.$TS"

python3 - <<'PY'
from pathlib import Path
import re

p = Path("bin/bedit")
s = p.read_text()

# Replace cmd_diff with correct version supporting both modes
pattern = r"sub cmd_diff \{.*?\n\}"
replacement = r'''sub cmd_diff {
  my ($q,$r1,$r2)=@_;
  die "usage: bedit -d FILE REV\n       bedit -d FILE REV1 REV2\n"
    unless defined $q && defined $r1;

  die "usage: bedit -d FILE REV\n       bedit -d FILE REV1 REV2\n"
    unless $r1 =~ /^\d+$/ && (!defined($r2) || $r2 eq '' || $r2 =~ /^\d+$/);

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);

  my $bp1 = revision_backup_path($k,$l,$r1);
  my $dp1 = revision_diff_path($k,$l,$r1);
  die "Revision not found\n" unless -f $bp1;

  my $tmp_left = "$ROOT/.diff-left-$$-".basename($f);

  if (-f $dp1) {
    patch_quiet_ok('patch','-s','-N','-o',$tmp_left,$bp1,$dp1)
      or die "cannot render revision $r1\n";
  } else {
    system('cp','--',$bp1,$tmp_left) == 0
      or die "cannot stage revision $r1\n";
  }

  # two-rev mode
  if (defined $r2 && $r2 ne '') {
    my $bp2 = revision_backup_path($k,$l,$r2);
    my $dp2 = revision_diff_path($k,$l,$r2);
    die "Revision not found\n" unless -f $bp2;

    my $tmp_right = "$ROOT/.diff-right-$$-".basename($f);

    if (-f $dp2) {
      patch_quiet_ok('patch','-s','-N','-o',$tmp_right,$bp2,$dp2)
        or die "cannot render revision $r2\n";
    } else {
      system('cp','--',$bp2,$tmp_right) == 0
        or die "cannot stage revision $r2\n";
    }

    my $t = diffu($tmp_left,$tmp_right,"$f\@$r1","$f\@$r2");

    unlink $tmp_left  if -e $tmp_left;
    unlink $tmp_right if -e $tmp_right;

    print $t;
    return;
  }

  # single-rev mode → compare to live
  die "Target file not found\n" unless -e $f;

  my $t = diffu($tmp_left,$f,"$f\@$r1","$f\@live");

  unlink $tmp_left if -e $tmp_left;

  print $t;
}'''

s_new = re.sub(pattern, replacement, s, flags=re.S)

if s == s_new:
    raise SystemExit("cmd_diff not replaced")

p.write_text(s_new)
PY

chmod +x bin/bedit
echo "[patched] single-rev diff restored"
