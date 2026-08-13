#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.histfix.bak.$TS"

perl -0777 -pe '
s/sub cmd_history\s*\{.*?\n\}/sub cmd_history {
  my ($q)=@_;
  my @rows = matching_rows_for_query($q);

  # STRICT: only rows from current BEDIT_HOME
  @rows = grep { index($_->{path}, $ENV{BEDIT_HOME}) == 0 } @rows;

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
/s
' bin/bedit > bin/bedit.new

mv bin/bedit.new bin/bedit
chmod +x bin/bedit

echo "[patched] history isolation fixed"
