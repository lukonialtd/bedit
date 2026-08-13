#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.userfix.$TS"

cat > ls_func.new <<'LS'
sub cmd_ls {
  my ($q)=@_;

  my %wanted;
  if (defined $q && $q ne '') {
    my @rows = matching_rows_for_query($q);
    %wanted = map { $_->{path} => 1 } @rows;
  }

  my @items;

  opendir(my $rootdh, $C{Dirs}) or die;
  while (my $k = readdir($rootdh)) {
    next if $k eq '.' || $k eq '..';
    my $dir = "$C{Dirs}/$k";
    next unless -d $dir;

    my $branch_file = "$dir/.branch";
    my $branch = '';
    if (-f $branch_file) {
      open(my $bfh, '<', $branch_file) or die;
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

      push @items, {
        path  => $path,
        rev   => $rev,
        type  => $type,
        epoch => $row ? $row->{epoch} : 0,
        user  => $row ? getpwuid($row->{uid} // 0) || '' : '',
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

  my $max_file = 4;
  for my $item (@items) {
    my $len = length($item->{path});
    $max_file = $len if $len > $max_file;
  }

  my $fmt = "%-${max_file}s  %3s  %-7s  %-12s  %s\n";

  printf $fmt, "FILE", "REV", "TYPE", "WHEN", "USER";

  for my $item (@items) {
    printf $fmt,
      $item->{path},
      $item->{rev},
      $item->{type},
      short_stamp($item->{epoch}),
      ($item->{user} // '');
  }
}
LS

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

echo "[patched] USER column now shows actual user"
