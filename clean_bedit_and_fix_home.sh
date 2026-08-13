#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

echo "[backup]"
cp -p bin/bedit "bin/bedit.clean.$TS"

echo "[strip broken BEGIN injections]"
# remove any injected BEGIN/env junk that broke perl
grep -v '^BEGIN ' bin/bedit > bin/bedit.tmp1
grep -v 'ENV{BEDIT_HOME}' bin/bedit.tmp1 > bin/bedit.tmp2
mv bin/bedit.tmp2 bin/bedit
rm -f bin/bedit.tmp1

echo "[fix home() properly]"

cat > home_func.new <<'HOME'
sub home {
  if (defined $ENV{BEDIT_HOME} && $ENV{BEDIT_HOME} ne '') {
    return $ENV{BEDIT_HOME};
  }
  if ($ENV{HOME} && $ENV{HOME} ne '') {
    return "$ENV{HOME}/bedit";
  }
  my @pw = getpwuid($<);
  return "$pw[7]/bedit" if @pw;
  die "no home\n";
}
HOME

awk '
BEGIN {skip=0}
NR==1 {print; next}
/^sub home/ {skip=1; next}
skip==1 && /^}/ {skip=0; next}
skip==0 {print}
' bin/bedit > bin/bedit.tmp

cat home_func.new >> bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f home_func.new

echo "[verify header]"
head -5 bin/bedit

echo "[run smoke]"
./smoke_test.sh
