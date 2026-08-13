#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.configfix.$TS"
cp -p bin/bed   "bin/bed.configfix.$TS"

cat > bin/bedit <<'BEDIT'
#!/usr/bin/env perl
use strict; use warnings;
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);
use POSIX qw(strftime);

sub short_stamp {
  my ($epoch)=@_;
  return '' unless defined $epoch && $epoch =~ /^\d+$/ && $epoch > 0;

  my @now  = localtime(time());
  my @then = localtime($epoch);

  if ($now[5] == $then[5]) {
    return strftime('%b %e %H:%M', localtime($epoch));
  } else {
    return strftime('%b %e  %Y', localtime($epoch));
  }
}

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
  Access              => "$ROOT/access",
  Backups             => "$ROOT/backups",
  Edits               => "$ROOT/edits",
  Dirs                => "$ROOT/dirs",
  keepBackupIfNoEdit  => 1,
  ColorDiff           => 1,
  DiffTailLines       => 20,
  EnableEditorLocks   => 0,
  exclude             => '*.log,*::_::a,*::_::b,*::_::d',
);

sub expand_home_path {
  my ($v)=@_;
  return $v unless defined $v;
  my $home = defined $ENV{HOME} && $ENV{HOME} ne '' ? $ENV{HOME} : (getpwuid($<))[7];
  return $v unless defined $home && $home ne '';
  $v =~ s{^~(?=/|$)}{$home};
  return $v;
}

sub load_config {
  my ($file)=@_;
  return unless defined $file && -f $file;

  open(my $fh,'<',$file) or die "cannot read $file\n";
  while (my $line = <$fh>) {
    chomp($line);
    $line =~ s/\r$//;
    $line =~ s/^\s+//;
    $line =~ s/\s+$//;
    next if $line eq '' || $line =~ /^\#/;
    next unless $line =~ /^([A-Za-z][A-Za-z0-9_]*)=(.*)$/;

    my ($k,$v)=($1,$2);
    $v =~ s/^\s+//;
    $v =~ s/\s+$//;
    $v = expand_home_path($v);

    if ($k =~ /^(Access|Backups|Edits|Dirs)$/) {
      $C{$k} = $v;
    } elsif ($k =~ /^(keepBackupIfNoEdit|ColorDiff|DiffTailLines|EnableEditorLocks)$/) {
      $C{$k} = $v;
    } elsif ($k eq 'exclude') {
      $C{$k} = $v;
    }
  }
  close($fh);
}

load_config(expand_home_path('~/.bedit'));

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
      key    => $1,
      leaf   => $2,
      rev    => int($3),
      epoch  => int($epoch || 0),
      stamp  => ($stamp // ''),
      path   => $path,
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

sub is_latest_rev {
  my ($path,$rev)=@_;
  my ($f,$b,$l)=res($path);
  my $k=key($b);
  return $rev == latest_rev($k,$l);
}

sub is_in_sync {
  my ($path,$rev)=@_;
  my ($f,$b,$l)=res($path);
  my $k=key($b);

  my $bp = revision_backup_path($k,$l,$rev);
  my $dp = revision_diff_path($k,$l,$rev);

  return 0 unless -f $bp && -e $f;

  my $rendered;
  if (-f $dp) {
    eval { $rendered = render_backup_plus_diff_text($bp,$dp); };
    return 0 if $@;
  } else {
    $rendered = read_text_file($bp);
  }

  my $live = read_text_file($f);
  return $rendered eq $live ? 1 : 0;
}

sub paint_sync {
  my ($text,$path,$rev)=@_;
  return $text unless -t STDOUT;
  return "\e[37m$text\e[0m" unless is_latest_rev($path,$rev);
  return is_in_sync($path,$rev) ? "\e[32m$text\e[0m" : "\e[31m$text\e[0m";
}

sub cmd_ls {
  my ($q, $mode)=@_;
  $mode ||= 'flat';

  my %wanted;
  if (defined $q && $q ne '' && $q ne '--group') {
    my @rows = matching_rows_for_query($q);
    %wanted = map { $_->{path} => 1 } @rows;
  }

  my @items;

  opendir(my $rootdh, $C{Dirs}) or die;
  while (my $k = readdir($rootdh)) {
    next if $k =~ /^\.\.?$/;
    my $dir = "$C{Dirs}/$k";
    next unless -d $dir;

    my $branch = '';
    if (-f "$dir/.branch") {
      open(my $fh,'<',"$dir/.branch") or die;
      $branch = <$fh>;
      close($fh);
      chomp($branch);
    }

    opendir(my $dh,$dir) or next;
    while (my $f = readdir($dh)) {
      next if $f =~ /^\.\.?$/ || $f eq '.branch';
      next unless $f =~ /^(.*?)\Q$SEP\E(\d+)\Q$SEP\E([abd])$/;

      my ($leaf,$rev,$kind)=($1,int($2),$3);
      my $path = $branch ? "$branch/$leaf" : $leaf;
      next if %wanted && !$wanted{$path};

      my $row = access_row_for($path,$rev);

      push @items,{
        path=>$path,
        rev=>$rev,
        type=>($kind eq 'a'?'access':$kind eq 'b'?'backup':'diff'),
        epoch=>$row?$row->{epoch}:0,
        editor=>$row?$row->{editor}:'',
        user=>getpwuid($<)||''
      };
    }
    closedir($dh);
  }
  closedir($rootdh);

  @items = sort {
    $a->{path} cmp $b->{path} ||
    $b->{rev}  <=> $a->{rev}  ||
    $a->{type} cmp $b->{type}
  } @items;

  if ($mode eq 'group') {
    my %group;
    push @{$group{$_->{path}}}, $_ for @items;

    for my $path (sort keys %group) {
      print "\e[38;5;33mFILE:\e[0m $path\n";
      for my $r (sort { $b->{rev}<=>$a->{rev} || $a->{type} cmp $b->{type} } @{$group{$path}}) {
        my $rev_text  = paint_sync(sprintf("%3d",$r->{rev}), $path, $r->{rev});
        my $type_text = paint_sync(sprintf("%-7s",$r->{type}), $path, $r->{rev});
        printf "  %s  %s  %-12s  %-4.4s  %s\n",
          $rev_text,
          $type_text,
          short_stamp($r->{epoch}),
          $r->{editor},
          $r->{user};
      }
      print "\n";
    }
    return;
  }

  my $max_file = length("FILE");
  my $max_user = length("USER");
  for (@items) {
    $max_file = length($_->{path}) if length($_->{path}) > $max_file;
    $max_user = length($_->{user}) if length($_->{user}) > $max_user;
  }

  my $fmt = "%-${max_file}s  %3s  %-7s  %-12s  %-4s  %-${max_user}s\n";

  my $hdr = "\e[38;5;33m";
  my $rst = "\e[0m";

  printf $fmt,
    $hdr."FILE".$rst,
    $hdr."REV".$rst,
    $hdr."TYPE".$rst,
    $hdr."WHEN".$rst,
    $hdr."EDIT".$rst,
    $hdr."USER".$rst;

  for my $i (@items) {
    my $file_text = paint_sync($i->{path}, $i->{path}, $i->{rev});
    my $rev_text  = paint_sync(sprintf("%3d",$i->{rev}), $i->{path}, $i->{rev});
    my $type_text = paint_sync(sprintf("%-7s",$i->{type}), $i->{path}, $i->{rev});

    printf $fmt,
      $file_text,
      $rev_text,
      $type_text,
      short_stamp($i->{epoch}),
      substr(($i->{editor}//''),0,4),
      ($i->{user}//'');
  }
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
    "  bedit -ls [FILE] --group\n",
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
  if (defined $args[1] && $args[1] eq '--group') {
    cmd_ls(undef, 'group');
  } elsif (defined $args[2] && $args[2] eq '--group') {
    cmd_ls($args[1], 'group');
  } else {
    cmd_ls($args[1], 'flat');
  }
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
BEDIT

cat > bin/bed <<'BED'
#!/usr/bin/env perl
use strict; use warnings;
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);
use POSIX qw(strftime);

my $SEP='::_::'; my $WRAPPER='bed'; my $EDITOR='ed';

sub home {
  return $ENV{BEDIT_HOME} if defined $ENV{BEDIT_HOME} && $ENV{BEDIT_HOME} ne '';
  return "$ENV{HOME}/bedit" if defined $ENV{HOME} && $ENV{HOME} ne '';
  my @pw=getpwuid($<);
  return "$pw[7]/bedit" if @pw;
  die "no home\n";
}

my $ROOT=home();

my %C=(
  Access              => "$ROOT/access",
  Backups             => "$ROOT/backups",
  Edits               => "$ROOT/edits",
  Dirs                => "$ROOT/dirs",
  keepBackupIfNoEdit  => 1,
  ColorDiff           => 1,
  DiffTailLines       => 20,
  EnableEditorLocks   => 0,
  exclude             => '*.log,*::_::a,*::_::b,*::_::d'
);

sub expand_home_path {
  my ($v)=@_;
  return $v unless defined $v;
  my $home = defined $ENV{HOME} && $ENV{HOME} ne '' ? $ENV{HOME} : (getpwuid($<))[7];
  return $v unless defined $home && $home ne '';
  $v =~ s{^~(?=/|$)}{$home};
  return $v;
}

sub load_config {
  my ($file)=@_;
  return unless defined $file && -f $file;

  open(my $fh,'<',$file) or die "cannot read $file\n";
  while (my $line = <$fh>) {
    chomp($line);
    $line =~ s/\r$//;
    $line =~ s/^\s+//;
    $line =~ s/\s+$//;
    next if $line eq '' || $line =~ /^\#/;
    next unless $line =~ /^([A-Za-z][A-Za-z0-9_]*)=(.*)$/;

    my ($k,$v)=($1,$2);
    $v =~ s/^\s+//;
    $v =~ s/\s+$//;
    $v = expand_home_path($v);

    if ($k =~ /^(Access|Backups|Edits|Dirs)$/) {
      $C{$k} = $v;
    } elsif ($k =~ /^(keepBackupIfNoEdit|ColorDiff|DiffTailLines|EnableEditorLocks)$/) {
      $C{$k} = $v;
    } elsif ($k eq 'exclude') {
      $C{$k} = $v;
    }
  }
  close($fh);
}

load_config(expand_home_path('~/.bedit'));

for my $d ($C{Access},$C{Backups},$C{Edits},$C{Dirs}) {
  make_path($d) unless -d $d;
}

sub res {
  my($a)=@_;
  die "no file\n" unless defined $a && $a ne '';
  my $f=($a=~m{^/})?$a:getcwd()."/$a";
  my $b=dirname($f);
  my $l=basename($f);
  my $r=abs_path($b);
  $b=$r if defined $r;
  return("$b/$l",$b,$l);
}

sub key {
  my $b=shift;
  $b =~ s{^/}{};
  $b =~ s{/+}{_}g;
  $b =~ s{[^A-Za-z0-9._-]}{_}g;
  return $b eq '' ? 'root' : $b;
}

sub latest {
  my($k,$l)=@_;
  my $m=0;
  opendir(my $dh,$C{Backups}) or return 0;
  while(my $f=readdir($dh)){
    next unless $f =~ /^(.*?)\Q$SEP\E(.*?)\Q$SEP\E(\d+)\Q$SEP\Eb$/;
    $m=$3 if $1 eq $k && $2 eq $l && $3>$m;
  }
  closedir($dh);
  return $m;
}

sub meta {
  my($k,$b)=@_;
  my $d="$C{Dirs}/$k";
  make_path($d) unless -d $d;
  open(my $fh,'>',"$d/.branch") or die "cannot write branch meta\n";
  print $fh "$b\n";
  close($fh);
}

sub linki {
  my($kind,$k,$l,$r,$p)=@_;
  my $d="$C{Dirs}/$k";
  make_path($d) unless -d $d;
  my $ln="$d/$l$SEP$r$SEP$kind";
  unlink $ln if -e $ln || -l $ln;
  symlink($p,$ln);
}

sub diffu {
  my($l,$r,$ll,$rl)=@_;
  my $t=qx(diff -u -- "$l" "$r");
  my $s=$? >> 8;
  die "diff failed\n" if $s>1;
  $t =~ s{^\Q--- $l\E}{--- $ll}m;
  $t =~ s{^\Q\+\+\+ $r\E}{+++ $rl}m;
  return $t;
}

sub color {
  my($x)=@_;
  return $x unless $C{ColorDiff} && -t STDOUT;
  return "\e[32m$x\e[0m" if $x =~ /^\+/ && $x !~ /^\+\+\+/;
  return "\e[31m$x\e[0m" if $x =~ /^-/ && $x !~ /^---/;
  return "\e[36m$x\e[0m" if $x =~ /^@@/;
  return $x;
}

sub dtail {
  my($d)=@_;
  my @l=split /\n/,$d;
  my $n=$C{DiffTailLines};
  $n=20 unless defined $n && $n =~ /^\d+$/;
  @l=@l[-$n..-1] if @l>$n;
  print color($_),"\n" for @l;
}

sub excluded {
  my($path,$leaf)=@_;
  my @p=grep { $_ ne '' } split(/\s*,\s*/,($C{exclude}//''));
  for my $pat (@p){
    my $re=quotemeta($pat);
    $re =~ s/\\\*/.*/g;
    return 1 if $path =~ /^$re$/ || $leaf =~ /^$re$/;
  }
  return 0;
}

sub revision_backup_path { my ($k,$l,$r)=@_; return "$C{Backups}/$k$SEP$l$SEP$r$SEP".'b'; }
sub revision_diff_path   { my ($k,$l,$r)=@_; return "$C{Edits}/$k$SEP$l$SEP$r$SEP".'d'; }

sub write_rev {
  my($full,$b,$l,$editor,$src,$diff)=@_;
  my $k=key($b);
  meta($k,$b);
  my $r=latest($k,$l)+1;
  my $t=time();
  my $a="$C{Access}/$k$SEP$l$SEP$r$SEP".'a';
  open(my $af,'>',$a) or die "cannot write access record\n";
  print $af "$t\t".strftime('%Y-%m-%d %H:%M:%S %z',gmtime($t))."\t$full\t$editor\n";
  close($af);
  linki('a',$k,$l,$r,$a);

  my $bp=revision_backup_path($k,$l,$r);
  system('cp','--',$src,$bp)==0 or die "Backup failed to $bp\n";
  linki('b',$k,$l,$r,$bp);

  if(defined $diff && length($diff)){
    my $df=revision_diff_path($k,$l,$r);
    open(my $fh,'>',$df) or die "cannot write diff record\n";
    print $fh $diff;
    close($fh);
    linki('d',$k,$l,$r,$df);
  }
  return $r;
}

my @files=@ARGV;
die "$WRAPPER takes file targets only; use bedit for repo commands\n" unless @files;
for(@files){ die "$WRAPPER takes file targets only; use bedit for repo commands\n" if /^-/; }

my @tracked;
my @all;
my $editor=$ENV{BEDIT_EDITOR} || $ENV{EDITOR} || $EDITOR;

for my $arg (@files){
  my($f,$b,$l)=res($arg);
  push @all,$f;
  next if excluded($f,$l);
  if(!-e $f){
    open(my $fh,'>',$f) or die "cannot create $f\n";
    close($fh);
  }
  my $tmp="$ROOT/.before-$$-$l";
  system('cp','--',$f,$tmp)==0 or die "Cannot snapshot\n";
  push @tracked,[$f,$b,$l,$tmp];
}

system($editor,@all)==0 or die "Editor failed\n";

for my $t (@tracked){
  my($f,$b,$l,$tmp)=@$t;
  my $d=diffu($tmp,$f,$tmp,$f);
  if(length $d){
    dtail($d);
    my $r=write_rev($f,$b,$l,$editor,$tmp,$d);
    print "accessed and edited $l, revision $r\n";
  } else {
    if($C{keepBackupIfNoEdit}){
      my $r=write_rev($f,$b,$l,$editor,$tmp,'');
      print "accessed but didn't edit $l, revision $r\n";
    } else {
      print "accessed but didn't edit $l\n";
    }
  }
  unlink $tmp if -e $tmp;
}
BED

chmod +x bin/bedit bin/bed
echo "[patched] config loader + keepBackupIfNoEdit wired in"
