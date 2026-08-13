#!/usr/bin/env bash

TEST_ROOT=$(ls -dt /tmp/bedit-v10.1.6.* | head -n1)

echo "== ROOT =="
echo "$TEST_ROOT"

echo
echo "== ACCESS DIR EXISTS =="
ls -ld "$TEST_ROOT/repo/access" || echo "NO ACCESS DIR"

echo
echo "== ACCESS FILES =="
find "$TEST_ROOT/repo/access" -type f 2>/dev/null || echo "NONE"

echo
echo "== BACKUPS FILES =="
find "$TEST_ROOT/repo/backups" -type f 2>/dev/null || echo "NONE"

echo
echo "== EDITS FILES =="
find "$TEST_ROOT/repo/edits" -type f 2>/dev/null || echo "NONE"

echo
echo "== ENV CHECK (inside bedit) =="

cat > /tmp/env_check.pl <<'PL'
print "BEDIT_HOME=$ENV{BEDIT_HOME}\n";
print "HOME=$ENV{HOME}\n";
PL

perl /tmp/env_check.pl

echo
echo "== TEST: force write manually =="

BEDIT_HOME="$TEST_ROOT/repo" perl -e '
my $dir="$ENV{BEDIT_HOME}/access";
system("mkdir -p $dir");
open(F, ">$dir/testfile") or die $!;
print F "test\n";
close(F);
'

echo
echo "== ACCESS AFTER MANUAL WRITE =="
find "$TEST_ROOT/repo/access" -type f 2>/dev/null || echo "STILL EMPTY"
