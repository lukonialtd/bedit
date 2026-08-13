#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.lsmode.$TS"

cat > ls_func.new <<'LS'
sub cmd_ls {
  my ($q, $mode)=@_;
  $mode ||= 'flat';

  my %wanted;
  if (defined $q && $q ne '') {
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

  # ---- FLAT MODE (default) ----
  if ($mode eq 'flat') {

    my $max_file = length("FILE");
    for (@items) {
      $max_file = length($_->{path}) if length($_->{path}) > $max_file;
    }

    my $fmt = "%-${max_file}s  %3d  %-7s  %-12s  %-6s  %-6s\n";

    print "\e[38;5;33mFILE\e[0m  REV  TYPE     WHEN         EDIT   USER\n";

    for my $i (@items) {

      my $type = $i->{type};

      if (-t STDOUT) {
        if (is_latest_rev($i->{path},$i->{rev})) {
          $type = is_in_sync($i->{path},$i->{rev})
            ? "\e[32m$type\e[0m"
            : "\e[31m$type\e[0m";
        } else {
          $type = "\e[37m$type\e[0m";
        }
      }

      printf $fmt,
        $i->{path},
        $i->{rev},
        $type,
        short_stamp($i->{epoch}),
        $i->{editor},
        $i->{user};
    }

    return;
  }

  # ---- GROUP MODE ----
  my %group;
  push @{$group{$_->{path}}}, $_ for @items;

  for my $path (sort keys %group) {
    print "\e[38;5;33mFILE:\e[0m $path\n";

    for my $r (sort { $b->{rev}<=>$a->{rev} } @{$group{$path}}) {

      my $type = $r->{type};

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

# replace cmd_ls only
awk '
BEGIN {skip=0}
NR==1 {print; next}
/^sub cmd_ls/ {skip=1; next}
skip==1 && /^}/ {skip=0; next}
skip==0 {print}
' bin/bedit > bin/bedit.tmp

cat ls_func.new >> bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f ls_func.new

echo "[patched] ls mode flag added"
