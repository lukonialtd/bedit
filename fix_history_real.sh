#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.histfix4.bak.$TS"

cat > history_func.new <<'HIST'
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

  # 🔥 CRITICAL FIX: resolve relative names to actual tracked paths
  if (defined $q && $q ne '') {
    if ($q =~ m{^/}) {
      @rows = grep { $_->{path} eq $q } @rows;
    } else {
      @rows = grep { $_->{leaf} eq $q } @rows;
    }
  }

  # 🔥 CRITICAL FIX: DO NOT filter by HOME or BEDIT_HOME
  # The paths are absolute, so just return them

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

# Preserve file header + everything except old cmd_history
awk '
BEGIN {skip=0}
NR==1 {print; next}   # keep shebang
/^sub cmd_history/ {skip=1; next}
skip==1 && /^}/ {skip=0; next}
skip==0 {print}
' bin/bedit > bin/bedit.tmp

cat history_func.new >> bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f history_func.new

echo "[patched] history fixed correctly"
