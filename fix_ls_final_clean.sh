#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.ls.clean.$TS"

cat > ls_block.new <<'LS'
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

sub cmd_ls {
  my ($q)=@_;

  my %wanted;
  if (defined $q && $q ne '') {
    my @rows = matching_rows_for_query($q);
    %wanted = map { $_->{path} => 1 } @rows;
  }

  my %group;

  opendir(my $rootdh, $C{Dirs}) or die;
  while (my $k = readdir($rootdh)) {
    next if $k =~ /^\.\.?$/;
    my $dir = "$C{Dirs}/$k";
    next unless -d $dir;

    my $branch = '';
    if (-f "$dir/.branch") {
      open(my $fh,'<',"$dir/.branch") or die;
      $branch = <$fh>; close($fh);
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

      push @{$group{$path}}, {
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

  my $hdr="\e[38;5;33m"; my $rst="\e[0m";

  for my $path (sort keys %group) {

    print "${hdr}FILE:${rst} $path\n";

    my @rows = sort {
      $b->{rev}<=>$a->{rev} || $a->{type} cmp $b->{type}
    } @{$group{$path}};

    for my $r (@rows) {

      my $type=$r->{type};

      if (-t STDOUT) {
        if (is_latest_rev($path,$r->{rev})) {
          $type = is_in_sync($path,$r->{rev})
            ? "\e[32m$type\e[0m"
            : "\e[31m$type\e[0m";
        } else {
          $type = "\e[37m$type\e[0m";
        }
      }

      printf "  %3d  %-7s  %-12s  %-6s  %s\n",
        $r->{rev},
        $type,
        short_stamp($r->{epoch}),
        $r->{editor},
        $r->{user};
    }

    print "\n";
  }
}
LS

# remove EVERYTHING after first cmd_ls definition
awk '
/^sub is_latest_rev/ {exit}
{print}
' bin/bedit > bin/bedit.tmp

cat ls_block.new >> bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f ls_block.new

echo "[fixed] ls clean + grouped + sync colouring"
