#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.goto.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("bin/bedit")
s = p.read_text()

insert_point = s.index("sub usage_text {")

new_code = r'''

sub find_tag_rev {
  my ($k,$l,$needle)=@_;

  opendir(my $dh,$C{Tags}) or return undef;
  while (my $f = readdir($dh)) {
    next unless $f =~ /^(.*?)\Q$SEP\E(.*?)\Q$SEP\E(\d+)\Q$SEP\Et$/;
    next unless $1 eq $k && $2 eq $l;

    my $r = int($3);
    my $tag = read_tag($k,$l,$r);

    return $r if defined $tag && $tag eq $needle;
  }
  closedir($dh);
  return undef;
}

sub cmd_goto {
  my ($q,@words)=@_;
  die "usage: bedit -goto FILE TAG\n" unless defined $q && @words;

  my $needle = join(' ', @words);

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);

  my $r = find_tag_rev($k,$l,$needle);
  die "Tag not found\n" unless defined $r;

  my $bp = revision_backup_path($k,$l,$r);
  my $dp = revision_diff_path($k,$l,$r);

  die "Revision not found\n" unless -f $bp;

  my $tmp = "$ROOT/.goto-$$-".basename($f);

  if (-f $dp) {
    system('patch','-s','-o',$tmp,$bp,$dp) == 0
      or die "cannot render tagged revision\n";
  } else {
    system('cp','--',$bp,$tmp) == 0
      or die "cannot stage tagged revision\n";
  }

  system('cp','--',$tmp,$f) == 0 or die "cannot write target\n";

  my $d = diffu($bp,$f,"$f\@tag","$f\@restored");

  my $nr = write_revision_from_source($f,$b,$l,"goto",$f,$d);

  unlink $tmp if -e $tmp;

  print "bedit: restored $f from tag '$needle' (rev $r) as new rev $nr\n";
}
'''

s = s[:insert_point] + new_code + s[insert_point:]

# hook into CLI
s = s.replace(
"""if ($args[0] eq '-tag') {
  cmd_tag(@args[1..$#args]);
  exit;
}""",
"""if ($args[0] eq '-tag') {
  cmd_tag(@args[1..$#args]);
  exit;
}
if ($args[0] eq '-goto') {
  cmd_goto(@args[1..$#args]);
  exit;
}"""
)

# usage text
s = s.replace(
'''    "  bedit -tag FILE TAG\n",
    "  bedit -tag FILE REV TAG\n",''',
'''    "  bedit -tag FILE TAG\n",
    "  bedit -tag FILE REV TAG\n",
    "  bedit -goto FILE TAG\n",'''
)

p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] goto tag added"
