#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.lssort.$TS"

python3 - <<'PY'
from pathlib import Path
p = Path("bin/bedit")
s = p.read_text()

# ---- replace sort block ----
s = s.replace(
"""@items = sort {
    $a->{path} cmp $b->{path} ||
    $b->{rev}  <=> $a->{rev}  ||
    $a->{type} cmp $b->{type}
  } @items;""",
"""# ---- sorting ----
  if ($mode eq 'file') {
    @items = sort {
      $a->{path} cmp $b->{path} ||
      $b->{rev}  <=> $a->{rev}  ||
      $a->{type} cmp $b->{type}
    } @items;
  }
  elsif ($mode eq 'user') {
    @items = sort {
      $a->{user} cmp $b->{user} ||
      $b->{epoch} <=> $a->{epoch}
    } @items;
  }
  else {
    # default = newest first (WHEN desc)
    @items = sort {
      $b->{epoch} <=> $a->{epoch} ||
      $a->{path} cmp $b->{path} ||
      $a->{type} cmp $b->{type}
    } @items;
  }"""
)

# ---- CLI parsing ----
s = s.replace(
"""if ($args[0] eq '-ls') {
  if (defined $args[1] && $args[1] eq '--group') {
    cmd_ls(undef, 'group');
  } elsif (defined $args[2] && $args[2] eq '--group') {
    cmd_ls($args[1], 'group');
  } else {
    cmd_ls($args[1], 'flat');
  }
  exit;
}""",
"""if ($args[0] =~ /^-ls/) {
  my $flag = $args[0];

  if ($flag eq '-lsf') {
    cmd_ls($args[1], 'file');
  }
  elsif ($flag eq '-lsu') {
    cmd_ls($args[1], 'user');
  }
  elsif ($flag eq '-lsg') {
    cmd_ls($args[1], 'group');
  }
  else {
    cmd_ls($args[1], 'flat');  # default = WHEN desc
  }
  exit;
}"""
)

p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] ls sorting modes added"
