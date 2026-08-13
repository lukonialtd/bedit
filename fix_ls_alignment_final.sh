#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.ls.alignfinal.$TS"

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
        path   => $path,
        rev    => $rev,
        type   => $type,
        epoch  => $row ? $row->{epoch} : 0,
        editor => $row ? $row->{editor} : '',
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

  # ---- widths ----
  my $max_file = 4;
  my $max_edit = 4;
  my $max_user = 4;

  for my $item (@items) {
    $max_file = length($item->{path}) if length($item->{path}) > $max_file;
    $max_edit = length($item->{editor}) if length($item->{editor}) > $max_edit;
    $max_user = length($item->{user})   if length($item->{user})   > $max_user;
  }

  # TYPE fixed width = 7 (fits "access")
  my $fmt = "%-${max_file}s  %3d  %-7s  %-12s  %-${max_edit}s  %-${max_user}s\n";

  # ---- header ----
  my $hdr = "\e[38;5;33m";
  my $rst = "\e[0m";

  printf $fmt,
    $hdr."FILE".$rst,
    0,
    $hdr."TYPE".$rst,
    $hdr."WHEN".$rst,
    $hdr."EDIT".$rst,
    $hdr."USER".$rst;

  # fix header REV separately to avoid padding issues
  print "\e[1A"; # move cursor up one line
  printf "%-${max_file}s  %3s  %-7s  %-12s  %-${max_edit}s  %-${max_user}s\n",
    $hdr."FILE".$rst,
    $hdr."REV".$rst,
    $hdr."TYPE".$rst,
    $hdr."WHEN".$rst,
    $hdr."EDIT".$rst,
    $hdr."USER".$rst;

  # ---- rows ----
  for my $item (@items) {

    my $type_text = $item->{type};

    if (-t STDOUT) {
      if (is_latest_rev($item->{path}, $item->{rev})) {
        if (is_in_sync($item->{path}, $item->{rev})) {
          $type_text = "\e[32m$type_text\e[0m";
        } else {
          $type_text = "\e[31m$type_text\e[0m";
        }
      } else {
        $type_text = "\e[37m$type_text\e[0m";
      }
    }

    printf $fmt,
      $item->{path},
      $item->{rev},
      $type_text,
      short_stamp($item->{epoch}),
      $item->{editor},
      $item->{user};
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

echo "[patched] ls alignment final"
