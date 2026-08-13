#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.quietpatch.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("bin/bedit")
s = p.read_text()

helper = r'''
sub patch_quiet_ok {
  my (@cmd)=@_;

  open(my $oldout, '>&', \*STDOUT) or die "dup stdout failed\n";
  open(my $olderr, '>&', \*STDERR) or die "dup stderr failed\n";

  open(STDOUT, '>', '/dev/null') or die "redirect stdout failed\n";
  open(STDERR, '>', '/dev/null') or die "redirect stderr failed\n";

  my $rc = system(@cmd);

  open(STDOUT, '>&', $oldout) or die "restore stdout failed\n";
  open(STDERR, '>&', $olderr) or die "restore stderr failed\n";

  close($oldout);
  close($olderr);

  return $rc == 0 ? 1 : 0;
}
'''

marker = "sub diffu {\n"
if helper.strip() not in s:
    s = s.replace(marker, helper + "\n" + marker, 1)

s = s.replace(
    "  system('patch','-s','-N','-o',$out,$base,$diff_path) == 0 or die \"cannot apply diff\\n\";",
    "  patch_quiet_ok('patch','-s','-N','-o',$out,$base,$diff_path) or die \"cannot apply diff\\n\";"
)

s = s.replace(
    "    system('patch','-s','-N','-o',$patched,$f,$dp) == 0 or die \"cannot apply diff\\n\";",
    "    patch_quiet_ok('patch','-s','-N','-o',$patched,$f,$dp) or die \"cannot apply diff\\n\";"
)

s = s.replace(
    "      system('patch','-s','-N','-o',$rendered,$bp,$dp) == 0 or die \"cannot apply diff\\n\";",
    "      patch_quiet_ok('patch','-s','-N','-o',$rendered,$bp,$dp) or die \"cannot apply diff\\n\";"
)

s = s.replace(
    "      system('patch','-s','-N','-o',$tmp_left,$bp1,$dp1) == 0",
    "      patch_quiet_ok('patch','-s','-N','-o',$tmp_left,$bp1,$dp1)"
)

s = s.replace(
    "      system('patch','-s','-N','-o',$tmp_right,$bp2,$dp2) == 0",
    "      patch_quiet_ok('patch','-s','-N','-o',$tmp_right,$bp2,$dp2)"
)

s = s.replace(
    "    system('patch','-s','-N','-o',$tmp_render,$bp,$dp) == 0",
    "    patch_quiet_ok('patch','-s','-N','-o',$tmp_render,$bp,$dp)"
)

p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] patch render/apply is now quiet"
