#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.homefix.bak.$TS"

cat > home_func.new <<'HOMEFUNC'
sub home {
  # 🔥 STRICT: always prefer BEDIT_HOME
  if (defined $ENV{BEDIT_HOME} && $ENV{BEDIT_HOME} ne '') {
    return $ENV{BEDIT_HOME};
  }

  # fallback (only if not testing)
  return '/root/bedit' if $> == 0;

  return "$ENV{HOME}/bedit" if $ENV{HOME};

  my @pw = getpwuid($<);
  return "$pw[7]/bedit" if @pw;

  die "no home\n";
}
HOMEFUNC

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

echo "[patched] home resolution fixed"
