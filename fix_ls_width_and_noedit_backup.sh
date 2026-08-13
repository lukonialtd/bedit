#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.lsfix.$TS"
cp -p bin/bed   "bin/bed.noeditfix.$TS"

python3 - <<'PY'
from pathlib import Path
import re

# ---------- fix bin/bedit ----------
p = Path("bin/bedit")
s = p.read_text()

start = s.index("sub is_latest_rev {")
end = s.index("\nsub usage_text {", start)

new_block = r'''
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

  if (!is_latest_rev($path,$rev)) {
    return "\e[37m$text\e[0m";
  }

  return is_in_sync($path,$rev)
    ? "\e[32m$text\e[0m"
    : "\e[31m$text\e[0m";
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
        path   => $path,
        rev    => $rev,
        type   => ($kind eq 'a' ? 'access' : $kind eq 'b' ? 'backup' : 'diff'),
        epoch  => $row ? $row->{epoch} : 0,
        editor => substr(($row ? $row->{editor} : ''),0,4),
        user   => getpwuid($<) || '',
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

  my $hdr = "\e[38;5;33m";
  my $rst = "\e[0m";

  my $file_hdr = sprintf("%-*s", $max_file, "FILE");
  my $rev_hdr  = sprintf("%3s", "REV");
  my $type_hdr = sprintf("%-7s", "TYPE");
  my $when_hdr = sprintf("%-12s", "WHEN");
  my $edit_hdr = sprintf("%-4s", "EDIT");
  my $user_hdr = sprintf("%-*s", $max_user, "USER");

  print join("  ",
    $hdr.$file_hdr.$rst,
    $hdr.$rev_hdr.$rst,
    $hdr.$type_hdr.$rst,
    $hdr.$when_hdr.$rst,
    $hdr.$edit_hdr.$rst,
    $hdr.$user_hdr.$rst
  ), "\n";

  for my $i (@items) {
    my $file_text = paint_sync(sprintf("%-*s", $max_file, $i->{path}), $i->{path}, $i->{rev});
    my $rev_text  = paint_sync(sprintf("%3d", $i->{rev}), $i->{path}, $i->{rev});
    my $type_text = paint_sync(sprintf("%-7s", $i->{type}), $i->{path}, $i->{rev});
    my $when_text = sprintf("%-12s", short_stamp($i->{epoch}));
    my $edit_text = sprintf("%-4.4s", $i->{editor});
    my $user_text = sprintf("%-*s", $max_user, ($i->{user}//''));

    print join("  ",
      $file_text,
      $rev_text,
      $type_text,
      $when_text,
      $edit_text,
      $user_text
    ), "\n";
  }
}
'''
s = s[:start] + new_block + s[end:]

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
"""if ($args[0] eq '-ls') {
  if (defined $args[1] && $args[1] eq '--group') {
    cmd_ls(undef, 'group');
  } elsif (defined $args[2] && $args[2] eq '--group') {
    cmd_ls($args[1], 'group');
  } else {
    cmd_ls($args[1], 'flat');
  }
  exit;
}"""
)

p.write_text(s)

# ---------- fix bin/bed ----------
p = Path("bin/bed")
s = p.read_text()

if "sub expand_home_path" not in s:
    s = s.replace(
"""my %C=(
  Access=>"$ROOT/access",
  Backups=>"$ROOT/backups",
  Edits=>"$ROOT/edits",
  Dirs=>"$ROOT/dirs",
  keepBackupIfNoEdit=>1,
  ColorDiff=>1,
  DiffTailLines=>20,
  exclude=>'*.log,*::_::a,*::_::b,*::_::d'
);

for my $d ($C{Access},$C{Backups},$C{Edits},$C{Dirs}) {
  make_path($d) unless -d $d;
}""",
"""my %C=(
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

  open(my $fh,'<',$file) or die "cannot read $file\\n";
  while (my $line = <$fh>) {
    chomp($line);
    $line =~ s/\\r$//;
    $line =~ s/^\\s+//;
    $line =~ s/\\s+$//;
    next if $line eq '' || $line =~ /^\\#/;
    next unless $line =~ /^([A-Za-z][A-Za-z0-9_]*)=(.*)$/;

    my ($k,$v)=($1,$2);
    $v =~ s/^\\s+//;
    $v =~ s/\\s+$//;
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
}"""
    )

old = r"""for my $t (@tracked){
  my($f,$b,$l,$tmp)=@$t;
  my $d=diffu($tmp,$f,$tmp,$f);
  if(length $d){
    dtail($d);
    my $r=write_rev($f,$b,$l,$editor,$tmp,$d);
    print "accessed and edited $l, revision $r\n";
  } else {
    print "accessed but didn't edit $l\n";
  }
  unlink $tmp if -e $tmp;
}"""

new = r"""for my $t (@tracked){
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
}"""

if old in s:
    s = s.replace(old, new, 1)

p.write_text(s)
PY

chmod +x bin/bedit bin/bed
echo "[patched] ls width + no-edit backup"
