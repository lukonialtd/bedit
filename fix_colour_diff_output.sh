#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.diffcolor.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("bin/bedit")
s = p.read_text()

# ------------------------------------------------------------
# add color_diff function
# ------------------------------------------------------------
if "sub color_diff {" not in s:
    insert_point = s.index("sub diffu {")
    helper = r'''
sub color_diff {
  my ($text)=@_;
  return $text unless color_enabled();

  my @out;

  for my $line (split /\n/, $text, -1) {
    if ($line =~ /^\+/ && $line !~ /^\+\+\+/) {
      push @out, "\e[32m$line\e[0m";   # green additions
    }
    elsif ($line =~ /^-/ && $line !~ /^---/) {
      push @out, "\e[31m$line\e[0m";   # red deletions
    }
    elsif ($line =~ /^(@@|---|\+\+\+)/) {
      push @out, "\e[36m$line\e[0m";   # cyan headers
    }
    else {
      push @out, $line;
    }
  }

  return join("\n", @out);
}
'''
    s = s[:insert_point] + helper + s[insert_point:]

# ------------------------------------------------------------
# wrap ALL diffu() print sites
# ------------------------------------------------------------
s = s.replace(
    "print $t;",
    "print color_diff($t);"
)

p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] diff output now colourised"
