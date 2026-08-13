#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.histfix2.bak.$TS"

cat > history_func.tmp <<'HIST'
sub cmd_history {
  my ($q)=@_;

  my @rows;

  opendir(my $dh,$C{Access}) or die "cannot open access\n";

  while (my $f = readdir($dh)) {
    next unless $f =~ /^(.*?)\Q$SEP\E(.*?)\Q$SEP\E(\d+)\Q$SEP\Ea$/;

    my ($key,$leaf,$rev)=($1,$2,$3);

    my ($epoch,$stamp,$path,$editor) =
      parse_access_file("$C{Access}/$f");

    next unless defined $path && $path ne '';

    push @rows,{
      key=>$key,
      leaf=>$leaf,
      rev=>int($rev),
      epoch=>int($epoch||0),
      path=>$path,
    };
  }

  closedir($dh);

  # filter by query
  if (defined $q && $q ne '') {
    if ($q =~ m{^/}) {
      @rows = grep { $_->{path} eq $q } @rows;
    } else {
      @rows = grep { $_->{leaf} eq $q } @rows;
    }
  }

  # sort
  @rows = sort {
    $a->{path} cmp $b->{path} ||
    $b->{rev} <=> $a->{rev} ||
    $b->{epoch} <=> $a->{epoch}
  } @rows;

  print "REV  WHEN         FILE\n";
  print "---- ------------ ------------------------------\n";

  for my $r (@rows) {
    printf "%-4s %-12s %s\n",
      $r->{rev},
      short_stamp($r->{epoch}),
      $r->{path};
  }
}
HIST

perl -0777 -pe '
  s/sub cmd_history\s*\{.*?\n\}/do {
    open my $fh, "<", "history_func.tmp";
    local $/;
    <$fh>;
  }/se
' bin/bedit > bin/bedit.new

mv bin/bedit.new bin/bedit
chmod +x bin/bedit
rm -f history_func.tmp

echo "[patched] history fixed properly"
