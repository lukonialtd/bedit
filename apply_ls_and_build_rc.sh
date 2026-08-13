#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

cp -p bin/bedit "bin/bedit.bak.$TS"
cp -p build_rc.sh "build_rc.sh.bak.$TS" 2>/dev/null || true

cat > bin/bedit <<'EOF_BEDIT'
#!/usr/bin/env perl
use strict; use warnings;
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);
use POSIX qw(strftime);

my $SEP='::_::';

sub home {
  return $ENV{BEDIT_HOME} if defined $ENV{BEDIT_HOME} && $ENV{BEDIT_HOME} ne '';
  return "$ENV{HOME}/bedit" if defined $ENV{HOME} && $ENV{HOME} ne '';
  my @pw = getpwuid($<);
  return "$pw[7]/bedit" if @pw;
  die "no home\n";
}

my $ROOT = home();

my %C = (
  Access  => "$ROOT/access",
  Backups => "$ROOT/backups",
  Edits   => "$ROOT/edits",
  Dirs    => "$ROOT/dirs",
  keepBackupIfNoEdit => 1,
  ColorDiff => 1,
  DiffTailLines => 20,
  exclude => '*.log,*::_::a,*::_::b,*::_::d',
);

for my $d ($C{Access}, $C{Backups}, $C{Edits}, $C{Dirs}) {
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
  my $b=shift;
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
  my $m=0;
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

sub read_text_file {
  my ($path)=@_;
  open(my $fh,'<',$path) or die "cannot read $path\n";
  local $/ = undef;
  my $txt = <$fh>;
  close($fh);
  return $txt;
}

sub revision_backup_path {
  my ($k,$l,$r)=@_;
  return "$C{Backups}/$k$SEP$l$SEP$r$SEP".'b';
}

sub revision_diff_path {
  my ($k,$l,$r)=@_;
  return "$C{Edits}/$k$SEP$l$SEP$r$SEP".'d';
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

sub access_row_for {
  my ($path, $rev) = @_;
  my @rows = all_access_rows();
  for my $row (@rows) {
    return $row if $row->{path} eq $path && $row->{rev} == $rev;
  }
  return undef;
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

sub cmd_history {
  my ($q)=@_;
  my @rows = matching_rows_for_query($q);
  @rows = sort {
    $a->{path} cmp $b->{path} ||
    $a->{rev}  <=> $b->{rev}  ||
    $a->{epoch} <=> $b->{epoch}
  } @rows;

  print "REV FILE\n";
  for my $row (@rows) {
    print "$row->{rev} $row->{path}\n";
  }
}

sub cmd_ls {
  my ($q)=@_;

  my %wanted;
  if (defined $q && $q ne '') {
    my @rows = matching_rows_for_query($q);
    %wanted = map { $_->{path} => 1 } @rows;
  }

  my @items;

  opendir(my $rootdh, $C{Dirs}) or die "cannot open dirs\n";
  while (my $k = readdir($rootdh)) {
    next if $k eq '.' || $k eq '..';
    my $dir = "$C{Dirs}/$k";
    next unless -d $dir;

    my $branch_file = "$dir/.branch";
    my $branch = '';
    if (-f $branch_file) {
      open(my $bfh, '<', $branch_file) or die "cannot read $branch_file\n";
      $branch = <$bfh>;
      close($bfh);
      chomp($branch) if defined $branch;
    }

    opendir(my $dh, $dir) or next;
    while (my $f = readdir($dh)) {
      next if $f eq '.' || $f eq '..' || $f eq '.branch';
      next unless $f =~ /^(.*?)\Q$SEP\E(\d+)\Q$SEP\E([abd])$/;
      my ($leaf, $rev, $kind) = ($1, int($2), $3);
      my $path = ($branch ne '') ? "$branch/$leaf" : $leaf;
      next if %wanted && !$wanted{$path};

      my $type = $kind eq 'a' ? 'access'
               : $kind eq 'b' ? 'backup'
               : 'diff';

      my $row = access_row_for($path, $rev);
      my $when = $row ? $row->{stamp} : '';
      my $user = $row ? $row->{editor} : '';

      push @items, {
        path => $path,
        rev  => $rev,
        type => $type,
        when => $when,
        user => $user,
      };
    }
    closedir($dh);
  }
  closedir($rootdh);

  @items = sort {
    $a->{path} cmp $b->{path} ||
    $a->{rev}  <=> $b->{rev}  ||
    $a->{type} cmp $b->{type}
  } @items;

  print "FILE REV TYPE WHEN USER\n";
  for my $item (@items) {
    print "$item->{path} $item->{rev} $item->{type}";
    print " $item->{when}" if defined $item->{when} && $item->{when} ne '';
    print " $item->{user}" if defined $item->{user} && $item->{user} ne '';
    print "\n";
  }
}

sub cmd_get {
  my ($cmd,$q,$r)=@_;
  die usage_text() unless defined $q && $q ne '';

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);
  my $latest = 0;
  if (!defined $r || $r eq '') {
    $r = latest_rev($k,$l);
    $latest = 1;
  }
  die "Revision not found\n" unless defined $r && $r =~ /^\d+$/ && $r >= 1;

  my %mode = parse_get_mode($cmd);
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
  die "usage: bedit -s TERM\n       bedit -s FILE TERM\n" unless defined $needle && $needle ne '';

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
  die "usage: bedit -d FILE REV1 REV2\n" unless defined $q && defined $r1 && defined $r2;
  die "usage: bedit -d FILE REV1 REV2\n" unless $r1 =~ /^\d+$/ && $r2 =~ /^\d+$/;

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);
  my $left  = revision_backup_path($k,$l,$r1);
  my $right = revision_backup_path($k,$l,$r2);
  die "Revision not found\n" unless -f $left && -f $right;

  my $t = diffu($left,$right,"$f\@$r1","$f\@$r2");
  print $t;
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
  my ($cmd,$q,$r)=@_;
  die usage_text() unless defined $q && $q ne '';

  my ($f,$b,$l)=resolve_file_target($q);
  my $k = key($b);
  $r = latest_rev($k,$l) if !defined $r || $r eq '';
  die "Revision not found\n" unless defined $r && $r =~ /^\d+$/ && $r >= 1;

  my %mode = parse_restore_mode($cmd);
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

sub usage_text {
  return join('',
    "GET:\n",
    "  bedit -g FILE [REV]\n",
    "  bedit -g[b|d] FILE [REV]\n",
    "\n",
    "RESTORE:\n",
    "  bedit -r FILE [REV]\n",
    "  bedit -r[b|d] FILE [REV]\n",
    "\n",
    "OTHER:\n",
    "  bedit -s TERM\n",
    "  bedit -s FILE TERM\n",
    "  bedit -w FILE\n",
    "  bedit -ls [FILE]\n",
    "  bedit -d FILE REV1 REV2\n",
    "  bedit -h [FILE]\n",
  );
}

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
if ($args[0] eq '-ls') {
  cmd_ls($args[1]);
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
EOF_BEDIT

chmod +x bin/bedit

cat > build_rc.sh <<'EOF_BUILD'
#!/usr/bin/env bash
set -u

VERSION="${1:-}"

if [ -z "$VERSION" ]; then
  echo "usage: ./build_rc.sh v11.1.1"
  exit 1
fi

OUTFILE="bedit-${VERSION}.tar.gz"

rm -f "$OUTFILE"

tar \
  --exclude="./${OUTFILE}" \
  --exclude='./*.tar.gz' \
  -czf "$OUTFILE" \
  .

echo "[built] $OUTFILE"
EOF_BUILD

chmod +x build_rc.sh

echo "[done]"
