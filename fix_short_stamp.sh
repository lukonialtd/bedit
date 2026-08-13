#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.shortstamp.$TS"

cat > short_stamp.new <<'STAMP'
sub short_stamp {
  my ($epoch)=@_;
  return '' unless defined $epoch && $epoch =~ /^\d+$/ && $epoch > 0;

  my @now  = localtime(time());
  my @then = localtime($epoch);

  if ($now[5] == $then[5]) {
    return strftime('%b %e %H:%M', localtime($epoch));
  } else {
    return strftime('%b %e  %Y', localtime($epoch));
  }
}
STAMP

# insert after POSIX import
awk '
/use POSIX/ {
  print;
  while ((getline line < "short_stamp.new") > 0) print line;
  close("short_stamp.new");
  next
}
{ print }
' bin/bedit > bin/bedit.tmp

mv bin/bedit.tmp bin/bedit
chmod +x bin/bedit
rm -f short_stamp.new

echo "[patched] short_stamp added"
