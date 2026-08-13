#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.nopipecolour.$TS"

python3 - <<'PY'
from pathlib import Path
p = Path("bin/bedit")
s = p.read_text()

# helper: only color on tty
if "sub color_enabled {" not in s:
    marker = "sub short_stamp {\n"
    helper = """sub color_enabled {
  return -t STDOUT ? 1 : 0;
}

"""
    if marker not in s:
        raise SystemExit("short_stamp marker not found")
    s = s.replace(marker, helper + marker, 1)

# paint_sync should respect color_enabled()
s = s.replace(
"""sub paint_sync {
  my ($text,$path,$rev)=@_;
  return $text unless -t STDOUT;""",
"""sub paint_sync {
  my ($text,$path,$rev)=@_;
  return $text unless color_enabled();"""
)

# tag_paint should respect color_enabled()
s = s.replace(
"""sub tag_paint {
  my ($text)=@_;
  return $text unless -t STDOUT;""",
"""sub tag_paint {
  my ($text)=@_;
  return $text unless color_enabled();"""
)

# history header colors only on tty
s = s.replace(
"""  my $hdr = "\\e[38;5;33m";
  my $rst = "\\e[0m";""",
"""  my $hdr = color_enabled() ? "\\e[38;5;33m" : "";
  my $rst = color_enabled() ? "\\e[0m" : "";""",
1
)

# ls header colors only on tty (first occurrence in cmd_ls)
s = s.replace(
"""  my $hdr = "\\e[38;5;33m";
  my $rst = "\\e[0m";

  my $file_hdr = sprintf("%-*s", $max_file, "FILE");""",
"""  my $hdr = color_enabled() ? "\\e[38;5;33m" : "";
  my $rst = color_enabled() ? "\\e[0m" : "";

  my $file_hdr = sprintf("%-*s", $max_file, "FILE");""",
1
)

p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] no ANSI colours when output is piped"
