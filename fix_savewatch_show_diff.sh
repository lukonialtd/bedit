#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs; do
  [ -f "$f" ] && cp -p "$f" "$f.showdiff.$TS"
done

python3 - <<'PY'
from pathlib import Path

files = ["bin/bed","bin/bvi","bin/bnano","bin/bpico","bin/bemacs"]

for fn in files:
    p = Path(fn)
    if not p.exists():
        continue

    s = p.read_text()

    if "sub append_blob {" not in s:
        s = s.replace(
"""sub append_log {
  my ($log, $line)=@_;
  open(my $fh,'>>',$log) or return;
  print $fh "bedit: $line\\n";
  close($fh);
}
""",
"""sub append_blob {
  my ($log, $blob)=@_;
  open(my $fh,'>>',$log) or return;
  print $fh $blob;
  close($fh);
}

sub append_log {
  my ($log, $line)=@_;
  append_blob($log, "bedit: $line\\n");
}
""")

    s = s.replace(
"""  if (length $d) {
    my $r = write_rev($t->{file}, $t->{branch}, $t->{leaf}, $editor_name, $t->{base}, $d);
    append_log($log, "accessed and edited $t->{leaf}, revision $r");
    system('cp','--',$t->{file},$t->{base}) == 0 or die "cannot refresh baseline\\n";
    $t->{seen_any} = 1;
    $t->{last_sig} = file_sig($t->{file});
    return;
  }
""",
"""  if (length $d) {
    my @l = split /\\n/, $d;
    my $n = $C{DiffTailLines};
    $n = 20 unless defined $n && $n =~ /^\\d+$/;
    @l = @l[-$n..-1] if @l > $n;

    my $blob = '';
    for my $line (@l) {
      $blob .= color($line) . "\\n";
    }
    append_blob($log, $blob) if length $blob;

    my $r = write_rev($t->{file}, $t->{branch}, $t->{leaf}, $editor_name, $t->{base}, $d);
    append_log($log, "accessed and edited $t->{leaf}, revision $r");
    system('cp','--',$t->{file},$t->{base}) == 0 or die "cannot refresh baseline\\n";
    $t->{seen_any} = 1;
    $t->{last_sig} = file_sig($t->{file});
    return;
  }
""")

    p.write_text(s)
PY

chmod +x bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs
echo "[patched] save watcher now replays diff tail"
