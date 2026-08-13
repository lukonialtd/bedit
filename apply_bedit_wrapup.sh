#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

cp -p bin/bedit "bin/bedit.bak.$TS"
cp -p smoke_test.sh "smoke_test.sh.bak.$TS"

echo "[backup] bin/bedit -> bin/bedit.bak.$TS"
echo "[backup] smoke_test.sh -> smoke_test.sh.bak.$TS"

cat > bin/bedit <<'BEDIT'
#!/usr/bin/env perl
use strict; use warnings;
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);
use POSIX qw(strftime);

my $SEP='::_::';
my $WRAPPER='bedit';
my $EDITOR='vi';

sub home {
  return $ENV{BEDIT_HOME} if defined $ENV{BEDIT_HOME} && $ENV{BEDIT_HOME} ne '';
  return '/root/bedit' if $> == 0;
  return "$ENV{HOME}/bedit" if $ENV{HOME};
  my @pw = getpwuid($<);
  return "$pw[7]/bedit" if @pw;
  die "no home\n";
}

my $ROOT = home();
my $RC = ($ENV{HOME} // '/root') . "/.bedit";

my %C = (
  Access => "$ROOT/access",
  Backups => "$ROOT/backups",
  Edits => "$ROOT/edits",
  Dirs => "$ROOT/dirs",
  keepBackupIfNoEdit => 1,
  ColorDiff => 1,
  DiffTailLines => 20,
  exclude => '*.log,*::_::a,*::_::b,*::_::d',
);

if (-f $RC) {
  open(my $fh,'<',$RC) or die "cannot open $RC\n";
  while (<$fh>) {
    chomp;
    next if /^\s*#/ || /^\s*$/;
    next unless /^\s*([A-Za-z]\w*)\s*=\s*(.*?)\s*$/;
    my ($k,$v)=($1,$2);
    my $home = $ENV{HOME} // '/root';
    $v =~ s{^~}{$home};
    $C{$k} = $v;
  }
  close($fh);
}

for my $d ($C{Access},$C{Backups},$C{Edits},$C{Dirs}) {
  make_path($d) unless -d $d;
}

sub res {
  my ($a)=@_;
  die "no file\n" unless defined $a && $a ne '';
  my $f = ($a =~ m{^/}) ? $a : getcwd()."/$a";
  my $b = dirname($f);
  my $l = basename($f);
  my $r = abs_path($b);
  $b = $r if defined $r;
  return ("$b/$l",$b,$l);
}

sub key {
  my $b = shift;
  $b =~ s{^/}{};
  $b =~ s{/+}{_}g;
  $b =~ s{[^A-Za-z0-9._-]}{_}g;
  return $b eq '' ? 'root' : $b;
}

sub parse_access_file {
  my ($f)=@_;
  open(my $fh,'<',$f) or return;
  my $line = <$fh>;
  close($fh);
  chomp($line) if defined $line;
  return split(/\t|\0+/,($line // ''),4);
}

sub latest_rev {
  my ($k,$l)=@_;
  my $m = 0;
  opendir(my $dh,$C{Backups}) or return 0;
  while (my $f = readdir($dh)) {
    next unless $f =~ /^(.*?)\Q$SEP\E(.*?)\Q$SEP\E(\d+)\Q$SEP\Eb$/;
    $m = $3 if $1 eq $k && $2 eq $l && $3 > $m;
  }
  closedir($dh);
  return $m;
}

sub meta {
  my ($k,$b)=@_;
  my $d = "$C{Dirs}/$k";
  make_path($d) unless -d $d;
  open(my $fh,'>',"$d/.branch") or die "cannot write branch meta\n";
  print $fh "$b\n";
  close($fh);
}

sub linki {
  my ($kind,$k,$l,$r,$p)=@_;
  my $d = "$C{Dirs}/$k";
  make_path($d) unless -d $d;
  my $ln = "$d/$l$SEP$r$SEP$kind";
  unlink $ln if -e $ln || -l $ln;
  symlink($p,$ln);
}

sub diffu {
  my ($l,$r,$ll,$rl)=@_;
  my $t = qx(diff -u -- "$l" "$r");
  my $s = $? >> 8;
  die "diff failed\n" if $s > 1;
  $t =~ s{^\Q--- $l\E}{--- $ll}m;
  $t =~ s{^\Q\+\+\+ $r\E}{+++ $rl}m;
  return $t;
}

sub color {
  my ($x)=@_;
  return $x unless $C{ColorDiff} && -t STDOUT;
  return "\e[32m$x\e[0m" if $x =~ /^\+/ && $x !~ /^\+\+\+/;
  return "\e[31m$x\e[0m" if $x =~ /^-/ && $x !~ /^---/;
  return "\e[36m$x\e[0m" if $x =~ /^@@/;
  return $x;
}

sub dtail {
  my ($d)=@_;
  my @l = split /\n/,$d;
  my $n = $C{DiffTailLines};
  $n = 20 unless defined $n && $n =~ /^\d+$/;
  @l = @l[-$n..-1] if @l > $n;
  print color($_),"\n" for @l;
}

sub excluded {
  my ($path,$leaf)=@_;
  my @p = grep { $_ ne '' } split(/\s*,\s*/,($C{exclude}//''));
  for my $pat (@p) {
    my $re = quotemeta($pat);
    $re =~ s/\\\*/.*/g;
    return 1 if $path =~ /^$re$/ || $leaf =~ /^$re$/;
  }
  return 0;
}

sub revision_backup_path { my ($k,$l,$r)=@_; return "$C{Backups}/$k$SEP$l$SEP$r$SEP".'b'; }
sub revision_diff_path   { my ($k,$l,$r)=@_; return "$C{Edits}/$k$SEP$l$SEP$r$SEP".'d'; }

sub read_text_file {
  my ($path)=@_;
  open(my $fh,'<',$path) or die "cannot read $path\n";
  local $/ = undef;
  my $txt = <$fh>;
  close($fh);
  return $txt;
}

sub write_revision_from_source {
  my ($full,$b,$l,$editor,$source_path,$diff_text)=@_;
  my $k = key($b);
  meta($k,$b);
  my $r = latest_rev($k,$l) + 1;
  my $t = time();
  my $stamp = strftime('%Y-%m-%d %H:%M:%S %z',gmtime($t));

  my $a = "$C{Access}/$k$SEP$l$SEP$r$SEP".'a';
  open(my $af,'>',$a) or die "cannot write access record\n";
  print $af "$t\t$stamp\t$full\t$editor\n";
  close($af);
  linki('a',$k,$l,$r,$a);

  my $bp = revision_backup_path($k,$l,$r);
  system('cp','--',$source_path,$bp) == 0 or die "backup failed to $bp\n";
  linki('b',$k,$l,$r,$bp);

  if (defined $diff_text && length($diff_text)) {
    my $df = revision_diff_path($k,$l,$r);
    open(my $fh,'>',$df) or die "cannot write diff record\n";
    print $fh $diff_text;
    close($fh);
    linki('d',$k,$l,$r,$df);
  }

  return $r;
}

sub all_access_rows {
  opendir(my $dh,$C{Access}) or return ();
  my @rows;
  while (my $f = readdir($dh)) {
    next unless $f =~ /^(.*?)\Q$SEP\E(.*?)\Q$SEP\E(\d+)\Q$SEP\Ea$/;
    my ($epoch,$stamp,$path,$editor)=parse_access_file("$C{Access}/$f");
    next unless defined $path && $path ne '';
    push @rows,{
      key => $1,
      leaf => $2,
      rev => int($3),
      epoch => int($epoch || 0),
      stamp => ($stamp // ''),
      path => $path,
      editor => ($editor // ''),
    };
  }
  closedir($dh);
  return @rows;
}

sub matching_rows_for_query {
  my ($q)=@_;
  my @rows = all_access_rows();
  return @rows unless defined $q && $q ne '';

  if ($q =~ m{^/}) {
    my ($full)=res($q);
    @rows = grep { $_->{path} eq $full } @rows;
  } else {
    @rows = grep { $_->{leaf} eq $q } @rows;
  }
  return @rows;
}

sub resolve_file_target {
  my ($q)=@_;
  die "no file\n" unless defined $q && $q ne '';
  return res($q) if $q =~ m{^/};
  my @rows = sort { $b->{epoch} <=> $a->{epoch} } matching_rows_for_query($q);
  return @rows ? res($rows[0]{path}) : res($q);
}

sub short_stamp {
  my ($epoch)=@_;
  return '' unless defined $epoch && $epoch =~ /^\d+$/ && $epoch > 0;
  my @now = localtime(time());
  my @then = localtime($epoch);
  return strftime('%b %e %H:%M',localtime($epoch)) if $now[5] == $then[5];
  return strftime('%b %e  %Y',localtime($epoch));
}

sub usage_text {
  return join('',
    "GET:\n",
    "  bedit -g FILE [REV]\n",
    "  bedit -g[b|d] FILE [REV]\n",
    "    b = backup\n",
    "    d = diff\n",
    "    -g    print backup (default)\n",
    "    -gb   print backup\n",
    "    -gbd  print rendered (backup + diff)\n",
    "    -gd   print diff\n",
    "\n",
    "RESTORE:\n",
    "  bedit -r FILE [REV]\n",
    "  bedit -r[b|d] FILE [REV]\n",
    "    -r    restore backup (default)\n",
    "    -rb   restore backup\n",
    "    -rbd  restore rendered\n",
    "    -rd   apply diff to current file (warns if mismatch)\n",
    "\n",
    "OTHER:\n",
    "  bedit -s TERM\n",
    "  bedit -s FILE TERM\n",
    "  bedit -w FILE\n",
    "  bedit -d FILE REV1 REV2\n",
    "  bedit -h [FILE]\n",
    "  bedit --help\n",
    "\n",
    "REV defaults to latest if omitted\n",
  );
}

sub cmd_history {
  my ($q)=@_;
  my @rows = matching_rows_for_query($q);
  @rows = sort {
    $a->{path} cmp $b->{path} ||
    $b->{rev} <=> $a->{rev} ||
    $b->{epoch} <=> $a->{epoch}
  } @rows;

  print "REV  WHEN         FILE\n";
  print "---- ------------ ------------------------------\n";
  for my $row (@rows) {
    printf "%-4s %-12s %s\n",$row->{rev},short_stamp($row->{epoch}),$row->{path};
  }
}

sub render_backup_plus_diff_text {
  my ($backup_path,$diff_path)=@_;
  return read_text_file($backup_path) unless -f $diff_path;

  my $tmpdir = "$ROOT/.render.$$";
  make_path($tmpdir) unless -d $tmpdir;
  my $base = "$tmpdir/base";
  my $out  = "$tmpdir/out";

  system('cp','--',$backup_path,$base) == 0 or die "cannot stage backup\n";
  system('patch','-s','-o',$out,$base,$diff_path) == 0 or die "cannot apply diff\n";

  my $txt = read_text_file($out);
  unlink $base if -e $base;
  unlink $out  if -e $out;
  rmdir $tmpdir;
  return $txt;
}

sub print_get_header {
  my (%args)=@_;
  print "FILE: $args{file}\n";
  print "REV: $args{rev}";
  print " (latest)" if $args{latest};
  print "\n";
  print "TYPE: $args{type}\n\n";
}

sub parse_get_mode {
  my ($cmd)=@_;
  my $rest = $cmd;
  $rest =~ s/^-g//;
  die usage_text() unless $rest =~ /^[bd]*$/;
  return (
    want_backup => ($rest eq '' || $rest =~ /b/) ? 1 : 0,
    want_diff   => ($rest =~ /d/) ? 1 : 0,
  );
}

sub parse_restore_mode {
  my ($cmd)=@_;
  my $rest = $cmd;
  $rest =~ s/^-r//;
  die usage_text() unless $rest =~ /^[bd]*$/;
  return (
    want_backup => ($rest eq '' || $rest =~ /b/) ? 1 : 0,
    want_diff   => ($rest =~ /d/) ? 1 : 0,
  );
}

sub cmd_get {
  my ($mode_cmd,$q,$r)=@_;
  die usage_text() unless defined $q && $q ne '';

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);
  my $latest = 0;
  if (!defined $r || $r eq '') {
    $r = latest_rev($k,$l);
    $latest = 1;
  }
  die "Revision not found\n" unless defined $r && $r =~ /^\d+$/ && $r >= 1;

  my %mode = parse_get_mode($mode_cmd);
  my $bp = revision_backup_path($k,$l,$r);
  my $dp = revision_diff_path($k,$l,$r);

  if ($mode{want_backup} && !$mode{want_diff}) {
    die "Revision not found\n" unless -f $bp;
    print_get_header(file=>$f,rev=>$r,latest=>$latest,type=>'backup');
    print read_text_file($bp);
    return;
  }

  if (!$mode{want_backup} && $mode{want_diff}) {
    die "Diff not found\n" unless -f $dp;
    print_get_header(file=>$f,rev=>$r,latest=>$latest,type=>'diff');
    print read_text_file($dp);
    return;
  }

  if ($mode{want_backup} && $mode{want_diff}) {
    die "Revision not found\n" unless -f $bp;
    print_get_header(file=>$f,rev=>$r,latest=>$latest,type=>'rendered');
    print render_backup_plus_diff_text($bp,$dp);
    return;
  }

  die usage_text();
}

sub search_blob {
  my ($text,$needle)=@_;
  my @hits;
  my $line_no = 0;
  for my $line (split /\n/,$text,-1) {
    $line_no++;
    next if index($line,$needle) < 0;
    push @hits,[$line_no,$line];
  }
  return @hits;
}

sub cmd_search {
  my ($file,$needle)=@_;
  die "usage: bedit -s TERM\n       bedit -s FILE TERM\n"
    unless defined $needle && $needle ne '';

  my @rows = matching_rows_for_query($file);
  my %seen_rev;
  my %out;

  for my $row (sort { $a->{path} cmp $b->{path} || $a->{rev} <=> $b->{rev} } @rows) {
    my $id = join("\0",$row->{path},$row->{rev});
    next if $seen_rev{$id}++;

    my $bp = revision_backup_path($row->{key},$row->{leaf},$row->{rev});
    if (-f $bp) {
      my @hits = search_blob(read_text_file($bp),$needle);
      push @{ $out{$row->{path}} }, { rev=>$row->{rev}, type=>'backup', hits=>\@hits } if @hits;
    }

    my $dp = revision_diff_path($row->{key},$row->{leaf},$row->{rev});
    if (-f $dp) {
      my @hits = search_blob(read_text_file($dp),$needle);
      push @{ $out{$row->{path}} }, { rev=>$row->{rev}, type=>'diff', hits=>\@hits } if @hits;
    }
  }

  for my $path (sort keys %out) {
    print "FILE: $path\n";
    for my $entry (sort { $a->{rev} <=> $b->{rev} || $a->{type} cmp $b->{type} } @{ $out{$path} }) {
      print "  rev $entry->{rev} $entry->{type}:\n";
      for my $hit (@{ $entry->{hits} }) {
        print "    $hit->[0]: $hit->[1]\n";
      }
    }
    print "\n";
  }
}

sub cmd_where {
  my ($q)=@_;
  die "usage: bedit -w FILE\n" unless defined $q && $q ne '';
  my @rows = matching_rows_for_query($q);
  my %seen;
  my @paths = sort grep { !$seen{$_}++ } map { $_->{path} } @rows;
  print "$_\n" for @paths;
}

sub cmd_diff {
  my ($q,$r1,$r2)=@_;
  die "usage: bedit -d FILE REV1 REV2\n"
    unless defined $q && defined $r1 && defined $r2;
  die "usage: bedit -d FILE REV1 REV2\n"
    unless $r1 =~ /^\d+$/ && $r2 =~ /^\d+$/;

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);
  my $left  = revision_backup_path($k,$l,$r1);
  my $right = revision_backup_path($k,$l,$r2);
  die "Revision not found\n" unless -f $left && -f $right;

  my $t = diffu($left,$right,"$f\@$r1","$f\@$r2");
  print color($_),"\n" for split /\n/,$t;
}

sub current_file_matches_backup {
  my ($current_file,$backup_path)=@_;
  return 0 unless -e $current_file && -f $backup_path;
  my $cmp = system('cmp','-s','--',$current_file,$backup_path);
  return ($cmp == 0) ? 1 : 0;
}

sub prompt_yes_no {
  my ($msg)=@_;
  print "$msg [y/N] ";
  my $ans = <STDIN>;
  return 0 unless defined $ans;
  chomp $ans;
  return $ans =~ /^(y|yes)$/i ? 1 : 0;
}

sub cmd_restore {
  my ($mode_cmd,$q,$r)=@_;
  die usage_text() unless defined $q && $q ne '';

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);
  $r = latest_rev($k,$l) if !defined $r || $r eq '';
  die "Revision not found\n" unless defined $r && $r =~ /^\d+$/ && $r >= 1;

  my %mode = parse_restore_mode($mode_cmd);
  my $bp = revision_backup_path($k,$l,$r);
  my $dp = revision_diff_path($k,$l,$r);

  die "Revision not found\n" unless -f $bp;
  die "Target file not found\n" unless -e $f;

  my $tmp_before = "$ROOT/.restore-before-$$-".basename($f);
  system('cp','--',$f,$tmp_before) == 0 or die "cannot snapshot current file\n";

  if ($mode{want_backup} && !$mode{want_diff}) {
    system('cp','--',$bp,$f) == 0 or die "restore failed\n";
  } elsif (!$mode{want_backup} && $mode{want_diff}) {
    die "Diff not found\n" unless -f $dp;
    if (!current_file_matches_backup($f,$bp)) {
      my $ok = prompt_yes_no("WARNING: current file differs from revision $r backup. Apply diff anyway?");
      if (!$ok) {
        unlink $tmp_before if -e $tmp_before;
        die "Aborted\n";
      }
    }
    my $patched = "$ROOT/.restore-patched-$$-".basename($f);
    system('patch','-s','-o',$patched,$f,$dp) == 0 or die "cannot apply diff\n";
    system('cp','--',$patched,$f) == 0 or die "cannot replace target\n";
    unlink $patched if -e $patched;
  } elsif ($mode{want_backup} && $mode{want_diff}) {
    if (-f $dp) {
      my $rendered = "$ROOT/.restore-rendered-$$-".basename($f);
      system('patch','-s','-o',$rendered,$bp,$dp) == 0 or die "cannot apply diff\n";
      system('cp','--',$rendered,$f) == 0 or die "cannot replace target\n";
      unlink $rendered if -e $rendered;
    } else {
      system('cp','--',$bp,$f) == 0 or die "restore failed\n";
    }
  } else {
    unlink $tmp_before if -e $tmp_before;
    die usage_text();
  }

  my $d = diffu($tmp_before,$f,"$f\@before_restore","$f\@$r.restored");
  my $mode_desc = ($mode{want_backup} && $mode{want_diff}) ? 'restore-rendered'
                : (!$mode{want_backup} && $mode{want_diff}) ? 'restore-diff'
                : 'restore-backup';
  my $nr = write_revision_from_source($f,$b,$l,$mode_desc,$f,$d);
  unlink $tmp_before if -e $tmp_before;
  print "restored $f from rev $r as new rev $nr\n";
}

if ($WRAPPER eq 'bedit') {
  my @args = grep { $_ ne '--' } @ARGV;
  die usage_text() unless @args;

  if ($args[0] eq '--help' || $args[0] eq '-?') {
    print usage_text();
    exit;
  }
  if ($args[0] eq '-h' || $args[0] eq '-history') {
    cmd_history($args[1]);
    exit;
  }
  if ($args[0] =~ /^-g[bd]*$/) {
    cmd_get($args[0],$args[1],$args[2]);
    exit;
  }
  if ($args[0] =~ /^-r[bd]*$/) {
    cmd_restore($args[0],$args[1],$args[2]);
    exit;
  }
  if ($args[0] eq '-s' || $args[0] eq '-search') {
    if (@args == 2) { cmd_search(undef,$args[1]); exit; }
    if (@args == 3) { cmd_search($args[1],$args[2]); exit; }
    die usage_text();
  }
  if ($args[0] eq '-w' || $args[0] eq '-where') {
    cmd_where($args[1]);
    exit;
  }
  if ($args[0] eq '-d' || $args[0] eq '-diff' || $args[0] eq '-dif') {
    cmd_diff($args[1],$args[2],$args[3]);
    exit;
  }
  die usage_text();
} else {
  my @files = @ARGV;
  die "$WRAPPER takes file targets only; use bedit for repo commands\n" unless @files;
  for (@files) {
    die "$WRAPPER takes file targets only; use bedit for repo commands\n" if /^-/;
  }

  my @tracked;
  my @all;
  for my $arg (@files) {
    my ($f,$b,$l)=res($arg);
    push @all,$f;
    next if excluded($f,$l);
    if (!-e $f) {
      open(my $fh,'>',$f) or die "cannot create $f\n";
      close($fh);
    }
    my $tmp = "$ROOT/.before-$$-$l";
    system('cp','--',$f,$tmp) == 0 or die "cannot snapshot\n";
    push @tracked,[$f,$b,$l,$tmp];
  }

  system($EDITOR,@all) == 0 or die "Editor failed\n";

  for my $t (@tracked) {
    my ($f,$b,$l,$tmp)=@$t;
    my $d = diffu($tmp,$f,$tmp,$f);
    if (length $d) {
      dtail($d);
      my $r = write_revision_from_source($f,$b,$l,$EDITOR,$tmp,$d);
      print "accessed and edited $l, revision $r\n";
    } else {
      print "accessed but didn't edit $l\n";
    }
    unlink $tmp if -e $tmp;
  }
}
BEDIT

chmod 755 bin/bedit

cat > smoke_test.sh <<'SMOKE'
#!/bin/sh
set -u

SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TEST_ROOT=$(mktemp -d /tmp/bedit-v10.1.5.XXXXXX)
TEST_STORE="$TEST_ROOT/repo"

export BEDIT_HOME="$TEST_STORE"

mkdir -p "$TEST_ROOT/one" "$TEST_ROOT/two"
printf 'one\n' > "$TEST_ROOT/one/a.txt"
printf 'other\n' > "$TEST_ROOT/two/a.txt"
printf 'logline\n' > "$TEST_ROOT/one/app.log"

echo '[smoke] edit one/a.txt to two'
"$SELF_DIR/bin/bed" "$TEST_ROOT/one/a.txt" >/tmp/bedit-smoke-1.$$ 2>&1 <<'EOF_SMOKE_ED1'
1c
two
.
w
q
EOF_SMOKE_ED1
cat /tmp/bedit-smoke-1.$$

echo '[smoke] edit one/a.txt to three'
"$SELF_DIR/bin/bed" "$TEST_ROOT/one/a.txt" >/tmp/bedit-smoke-2.$$ 2>&1 <<'EOF_SMOKE_ED2'
1c
three
.
w
q
EOF_SMOKE_ED2
cat /tmp/bedit-smoke-2.$$

echo '[smoke] excluded log edit'
"$SELF_DIR/bin/bed" "$TEST_ROOT/one/app.log" >/tmp/bedit-smoke-3.$$ 2>&1 <<'EOF_SMOKE_ED3'
1c
logline2
.
w
q
EOF_SMOKE_ED3
cat /tmp/bedit-smoke-3.$$

echo '[smoke] history all'
"$SELF_DIR/bin/bedit" -h

echo '[smoke] history file'
"$SELF_DIR/bin/bedit" -h a.txt

echo '[smoke] get latest backup'
"$SELF_DIR/bin/bedit" -g "$TEST_ROOT/one/a.txt"

echo '[smoke] get explicit backup rev 1'
"$SELF_DIR/bin/bedit" -gb "$TEST_ROOT/one/a.txt" 1

echo '[smoke] get explicit diff rev 2'
"$SELF_DIR/bin/bedit" -gd "$TEST_ROOT/one/a.txt" 2

echo '[smoke] get rendered rev 2'
"$SELF_DIR/bin/bedit" -gbd "$TEST_ROOT/one/a.txt" 2

echo '[smoke] grouped search all revs'
"$SELF_DIR/bin/bedit" -s one

echo '[smoke] grouped search file all revs'
"$SELF_DIR/bin/bedit" -s "$TEST_ROOT/one/a.txt" three

echo '[smoke] where'
"$SELF_DIR/bin/bedit" -w a.txt

echo '[smoke] diff 1 2'
"$SELF_DIR/bin/bedit" -d "$TEST_ROOT/one/a.txt" 1 2

echo '[smoke] restore backup rev 1'
"$SELF_DIR/bin/bedit" -rb "$TEST_ROOT/one/a.txt" 1

echo '[smoke] file after restore backup'
cat "$TEST_ROOT/one/a.txt"

echo '[smoke] restore rendered rev 2'
"$SELF_DIR/bin/bedit" -rbd "$TEST_ROOT/one/a.txt" 2

echo '[smoke] file after restore rendered'
cat "$TEST_ROOT/one/a.txt"

echo '[smoke] ensure app.log absent'
find "$TEST_STORE" -type f | grep 'app.log' && exit 1 || true

echo '[smoke] filesystem contents before cleanup'
find "$TEST_ROOT"

rm -f /tmp/bedit-smoke-1.$$ /tmp/bedit-smoke-2.$$ /tmp/bedit-smoke-3.$$
rm -rf "$TEST_ROOT"
echo '[smoke] complete'
SMOKE

chmod 755 smoke_test.sh

echo
echo "[verify] perl syntax"
perl -c bin/bedit
echo
echo "[verify] smoke shell syntax"
sh -n smoke_test.sh
echo
echo "[done]"
