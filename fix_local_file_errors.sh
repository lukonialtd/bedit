#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.localerrors.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("bin/bedit")
s = p.read_text()

# ------------------------------------------------------------
# helper: suggest similar files
# ------------------------------------------------------------
if "sub suggest_similar_files" not in s:
    insert_point = s.index("sub matching_rows_for_query {")
    helper = r'''
sub suggest_similar_files {
  my ($leaf)=@_;
  my @rows = all_access_rows();
  my %seen;
  my @matches;

  for my $row (@rows) {
    next unless $row->{leaf} =~ /\Q$leaf\E/;
    next if $seen{$row->{path}}++;
    push @matches, $row->{path};
  }

  return @matches;
}

sub die_local_missing {
  my ($q)=@_;
  print "bedit: There is no $q in this directory. Either use fully qualified file names or goto the dir and try again.\n";

  my @s = suggest_similar_files($q);
  if (@s) {
    print "\nSimilar files in repo:\n";
    print "  $_\n" for @s;
  }
  exit 1;
}

sub die_not_in_repo {
  my ($q)=@_;
  print "bedit: File $q does not exist in the bedit repo. To add it to the repo, open it in an editor.\n";
  exit 1;
}
'''
    s = s[:insert_point] + helper + s[insert_point:]

# ------------------------------------------------------------
# patch resolve_file_target logic
# ------------------------------------------------------------
old = r'''sub resolve_file_target {
  my ($q)=@_;
  die "no file\n" unless defined $q && $q ne '';

  return res($q) if $q =~ m{^/};

  my $cwd = abs_path(getcwd()) || getcwd();
  my $local = "$cwd/$q";

  my @rows = matching_rows_for_query($q);

  for my $row (@rows) {
    if ($row->{path} eq $local) {
      return res($local);
    }
  }

  @rows = sort { $b->{epoch} <=> $a->{epoch} } @rows;
  return @rows ? res($rows[0]{path}) : res($local);
}'''

new = r'''sub resolve_file_target {
  my ($q)=@_;
  die "no file\n" unless defined $q && $q ne '';

  return res($q) if $q =~ m{^/};

  my $cwd = abs_path(getcwd()) || getcwd();
  my $local = "$cwd/$q";

  my @rows = matching_rows_for_query($q);

  if (-e $local) {
    # file exists locally
    for my $row (@rows) {
      if ($row->{path} eq $local) {
        return res($local);
      }
    }
    die_not_in_repo($q);
  }

  # file does not exist locally
  die_local_missing($q);
}'''

if old not in s:
    raise SystemExit("resolve_file_target block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] local file error handling added"

# ------------------------------------------------------------
# append smoke test block
# ------------------------------------------------------------
cat >> smoke_test.sh <<'SMOKE'

echo '[smoke] local missing file error'
run_and_capture '[smoke] missing local file' "$TMP_DIR/missing_local.out" \
  "$SELF_DIR/bin/bedit" -g does_not_exist.txt || true
assert_contains "$TMP_DIR/missing_local.out" "There is no does_not_exist.txt"

echo '[smoke] local file not in repo'
printf 'hello\n' > "$TEST_ROOT/one/newfile.txt"
run_and_capture '[smoke] not in repo' "$TMP_DIR/not_in_repo.out" \
  "$SELF_DIR/bin/bedit" -g "$TEST_ROOT/one/newfile.txt" || true
assert_contains "$TMP_DIR/not_in_repo.out" "does not exist in the bedit repo"

SMOKE

echo "[patched] smoke test extended"

# ------------------------------------------------------------
# run smoke + trace
# ------------------------------------------------------------
./smoke_test.sh > trace.txt 2>&1
echo "[trace] written to trace.txt"
