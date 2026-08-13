#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.tags.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("bin/bedit")
s = p.read_text()

# 1) add Tags config key
s = s.replace(
"""  Edits               => "$ROOT/edits",
  Dirs                => "$ROOT/dirs",""",
"""  Edits               => "$ROOT/edits",
  Dirs                => "$ROOT/dirs",
  Tags                => "$ROOT/tags","""
)

# 2) let config loader read Tags=
s = s.replace(
"""    if ($k =~ /^(Access|Backups|Edits|Dirs)$/) {""",
"""    if ($k =~ /^(Access|Backups|Edits|Dirs|Tags)$/) {"""
)

# 3) create Tags dir
s = s.replace(
"""for my $d ($C{Access}, $C{Backups}, $C{Edits}, $C{Dirs}) {""",
"""for my $d ($C{Access}, $C{Backups}, $C{Edits}, $C{Dirs}, $C{Tags}) {"""
)

# 4) add tag helpers after revision_diff_path
marker = """sub revision_diff_path {
  my ($k,$l,$r)=@_;
  return "$C{Edits}/$k$SEP$l$SEP$r$SEP".'d';
}
"""
insert = marker + r'''

sub revision_tag_path {
  my ($k,$l,$r)=@_;
  return "$C{Tags}/$k$SEP$l$SEP$r$SEP".'t';
}

sub read_tag {
  my ($k,$l,$r)=@_;
  my $tp = revision_tag_path($k,$l,$r);
  return '' unless -f $tp;
  my $t = read_text_file($tp);
  $t =~ s/\r//g;
  $t =~ s/\n+\z//;
  return $t;
}

sub write_tag {
  my ($f,$b,$l,$r,$text)=@_;
  die "empty tag\n" unless defined $text;
  $text =~ s/\r//g;
  $text =~ s/^\s+//;
  $text =~ s/\s+$//;
  die "empty tag\n" unless length $text;

  my $k  = key($b);
  my $tp = revision_tag_path($k,$l,$r);

  open(my $fh,'>',$tp) or die "cannot write tag\n";
  print $fh $text, "\n";
  close($fh);
}

sub tag_paint {
  my ($text)=@_;
  return $text unless -t STDOUT;
  return "\e[33m$text\e[0m";
}

sub cmd_tag {
  my ($q,$r,@words)=@_;
  die "usage: bedit -tag FILE TAG\n       bedit -tag FILE REV TAG\n"
    unless defined $q && @words;

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);

  my $tag;
  if (defined $r && $r =~ /^\d+$/) {
    $tag = join(' ', @words);
  } else {
    unshift @words, $r if defined $r && $r ne '';
    $r = latest_rev($k,$l);
    $tag = join(' ', @words);
  }

  die "Revision not found\n" unless defined $r && $r =~ /^\d+$/ && $r >= 1;
  my $bp = revision_backup_path($k,$l,$r);
  die "Revision not found\n" unless -f $bp;

  write_tag($f,$b,$l,$r,$tag);
  print "bedit: tagged $f rev $r: $tag\n";
}
'''
if marker not in s:
    raise SystemExit("revision_diff_path marker not found")
s = s.replace(marker, insert, 1)

# 5) replace cmd_history with tag-aware version
start = s.index("sub cmd_history {")
end = s.index("\nsub cmd_get {", start)
new_history = r'''sub cmd_history {
  my ($q)=@_;
  my @rows = matching_rows_for_query($q);

  my $local_target;
  if (defined $q && $q ne '' && $q !~ m{^/}) {
    my $cwd = abs_path(getcwd()) || getcwd();
    $local_target = "$cwd/$q";
  }

  my @primary;
  my @other;

  if (defined $local_target) {
    for my $row (@rows) {
      if ($row->{path} eq $local_target) {
        push @primary, $row;
      } else {
        push @other, $row;
      }
    }
  } else {
    @primary = @rows;
  }

  @primary = sort {
    $b->{epoch} <=> $a->{epoch} ||
    $b->{rev}   <=> $a->{rev}
  } @primary;

  @other = sort {
    $b->{epoch} <=> $a->{epoch} ||
    $a->{path}  cmp $b->{path}  ||
    $b->{rev}   <=> $a->{rev}
  } @other;

  my $max_file = length("FILE");
  my $max_when = length("WHEN");
  my $max_edit = length("EDITOR");
  my $max_user = length("USER");
  my $max_tag  = length("TAG");

  for my $row (@primary, @other) {
    my $path_text = $row->{path};
    $path_text = "other $path_text" if defined $local_target && $row->{path} ne $local_target;

    my $when_text = short_stamp($row->{epoch});
    my $edit_text = substr(($row->{editor}//''),0,4);
    my $user_text = getpwuid($<) || '';

    my $tag_text = read_tag($row->{key}, $row->{leaf}, $row->{rev});

    $max_file = length($path_text) if length($path_text) > $max_file;
    $max_when = length($when_text) if length($when_text) > $max_when;
    $max_edit = length($edit_text) if length($edit_text) > $max_edit;
    $max_user = length($user_text) if length($user_text) > $max_user;
    $max_tag  = length($tag_text)  if length($tag_text)  > $max_tag;
  }

  my $hdr = "\e[38;5;33m";
  my $rst = "\e[0m";

  my $rev_hdr  = sprintf("%3s", "REV");
  my $file_hdr = sprintf("%-*s", $max_file, "FILE");
  my $when_hdr = sprintf("%-*s", $max_when, "WHEN");
  my $edit_hdr = sprintf("%-*s", $max_edit, "EDITOR");
  my $user_hdr = sprintf("%-*s", $max_user, "USER");
  my $tag_hdr  = sprintf("%-*s", $max_tag,  "TAG");

  print join("  ",
    $hdr.$rev_hdr.$rst,
    $hdr.$file_hdr.$rst,
    $hdr.$when_hdr.$rst,
    $hdr.$edit_hdr.$rst,
    $hdr.$user_hdr.$rst,
    $hdr.$tag_hdr.$rst
  ), "\n";

  for my $row (@primary) {
    my $tag_raw   = read_tag($row->{key}, $row->{leaf}, $row->{rev});
    my $file_text = paint_sync(sprintf("%-*s", $max_file, $row->{path}), $row->{path}, $row->{rev});
    my $rev_text  = paint_sync(sprintf("%3d", $row->{rev}), $row->{path}, $row->{rev});
    my $when_text = sprintf("%-*s", $max_when, short_stamp($row->{epoch}));
    my $edit_text = sprintf("%-*s", $max_edit, substr(($row->{editor}//''),0,4));
    my $user_text = sprintf("%-*s", $max_user, (getpwuid($<) || ''));
    my $tag_text  = sprintf("%-*s", $max_tag, $tag_raw);
    $tag_text = tag_paint($tag_text) if $tag_raw ne '';

    print join("  ",
      $rev_text,
      $file_text,
      $when_text,
      $edit_text,
      $user_text,
      $tag_text
    ), "\n";
  }

  if (@primary && @other) {
    print "\n";
  }

  for my $row (@other) {
    my $tag_raw    = read_tag($row->{key}, $row->{leaf}, $row->{rev});
    my $other_path = "other ".$row->{path};
    my $file_text  = paint_sync(sprintf("%-*s", $max_file, $other_path), $row->{path}, $row->{rev});
    my $rev_text   = paint_sync(sprintf("%3d", $row->{rev}), $row->{path}, $row->{rev});
    my $when_text  = sprintf("%-*s", $max_when, short_stamp($row->{epoch}));
    my $edit_text  = sprintf("%-*s", $max_edit, substr(($row->{editor}//''),0,4));
    my $user_text  = sprintf("%-*s", $max_user, (getpwuid($<) || ''));
    my $tag_text   = sprintf("%-*s", $max_tag, $tag_raw);
    $tag_text = tag_paint($tag_text) if $tag_raw ne '';

    print join("  ",
      $rev_text,
      $file_text,
      $when_text,
      $edit_text,
      $user_text,
      $tag_text
    ), "\n";
  }
}
'''
s = s[:start] + new_history + s[end:]

# 6) usage text
s = s.replace(
'''    "  bedit -d FILE REV1 REV2\n",
    "  bedit -h [FILE]\n",''',
'''    "  bedit -d FILE REV1 REV2\n",
    "  bedit -tag FILE TAG\n",
    "  bedit -tag FILE REV TAG\n",
    "  bedit -h [FILE]\n",'''
)

# 7) arg parser
s = s.replace(
"""if ($args[0] eq '-d' || $args[0] eq '-diff' || $args[0] eq '-dif') {
  cmd_diff($args[1],$args[2],$args[3]);
  exit;
}""",
"""if ($args[0] eq '-d' || $args[0] eq '-diff' || $args[0] eq '-dif') {
  cmd_diff($args[1],$args[2],$args[3]);
  exit;
}
if ($args[0] eq '-tag') {
  cmd_tag(@args[1..$#args]);
  exit;
}"""
)

p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] tagging added"
