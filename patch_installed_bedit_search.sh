#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
TARGET=/usr/local/bin/bedit
BACKUP=/usr/local/bin/bedit.bak.$TS

cp -p "$TARGET" "$BACKUP"
echo "[backup] $TARGET -> $BACKUP"

cat > "$TARGET" <<PATCHED_BEDIT
#!/usr/bin/env perl
use strict; use warnings;
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);

my \$SEP='::_::';
my \$ORIG='$BACKUP';

sub home {
  return \$ENV{BEDIT_HOME} if defined \$ENV{BEDIT_HOME} && \$ENV{BEDIT_HOME} ne '';
  return '/root/bedit' if \$> == 0;
  return "\$ENV{HOME}/bedit";
}

my \$ROOT = home();
my \$ACCESS  = "\$ROOT/access";
my \$BACKUPS = "\$ROOT/backups";
my \$EDITS   = "\$ROOT/edits";

sub res {
  my (\$a) = \@_;
  my \$f = (\$a =~ m{^/}) ? \$a : getcwd() . "/\$a";
  my \$b = dirname(\$f);
  my \$l = basename(\$f);
  my \$r = abs_path(\$b);
  \$b = \$r if defined \$r;
  return ("\$b/\$l", \$b, \$l);
}

sub parse_access_rows {
  opendir(my \$dh, \$ACCESS) or return ();
  my \@rows;

  while (my \$f = readdir(\$dh)) {
    next unless \$f =~ /^(.*?)\Q\$SEP\E(.*?)\Q\$SEP\E(\d+)\Q\$SEP\Ea\$/;

    my (\$key, \$leaf, \$rev) = (\$1, \$2, int(\$3));

    open(my \$fh, '<', "\$ACCESS/\$f") or next;
    my \$line = <\$fh>;
    close(\$fh);
    next unless defined \$line;
    chomp \$line;

    my (\$epoch, \$stamp, \$path, \$editor) = split(/\t/, \$line, 4);
    next unless defined \$path && \$path ne '';

    push \@rows, {
      key  => \$key,
      leaf => \$leaf,
      rev  => \$rev,
      path => \$path,
    };
  }

  closedir(\$dh);
  return \@rows;
}

sub match_rows {
  my (\$q) = \@_;
  my \@rows = parse_access_rows();

  return \@rows unless defined \$q && \$q ne '';

  if (\$q =~ m{^/}) {
    my (\$full) = res(\$q);
    \@rows = grep { \$_->{path} eq \$full } \@rows;
  } else {
    \@rows = grep { \$_->{leaf} eq \$q } \@rows;
  }

  return \@rows;
}

sub search_blob {
  my (\$text, \$needle) = \@_;
  my \@hits;
  my \$line_no = 0;

  for my \$line (split /\n/, \$text, -1) {
    \$line_no++;
    next if index(\$line, \$needle) < 0;
    push \@hits, [\$line_no, \$line];
  }

  return \@hits;
}

sub cmd_search {
  my (\$file, \$needle) = \@_;

  die "usage: bedit -s TERM\n       bedit -s FILE TERM\n"
    unless defined \$needle && \$needle ne '';

  my \@rows = match_rows(\$file);
  my %seen;
  my %out;

  for my \$row (sort { \$a->{path} cmp \$b->{path} || \$a->{rev} <=> \$b->{rev} } \@rows) {
    my \$id = join("\0", \$row->{path}, \$row->{rev});
    next if \$seen{\$id}++;

    my \$bp = "\$BACKUPS/\$row->{key}\$SEP\$row->{leaf}\$SEP\$row->{rev}\$SEP" . 'b';
    if (-f \$bp) {
      open(my \$fh, '<', \$bp) or die "cannot read \$bp\n";
      local \$/ = undef;
      my \$txt = <\$fh>;
      close(\$fh);
      my \@hits = search_blob(\$txt, \$needle);
      push \@{ \$out{\$row->{path}} }, {
        rev  => \$row->{rev},
        type => 'backup',
        hits => \@hits,
      } if \@hits;
    }

    my \$dp = "\$EDITS/\$row->{key}\$SEP\$row->{leaf}\$SEP\$row->{rev}\$SEP" . 'd';
    if (-f \$dp) {
      open(my \$fh, '<', \$dp) or die "cannot read \$dp\n";
      local \$/ = undef;
      my \$txt = <\$fh>;
      close(\$fh);
      my \@hits = search_blob(\$txt, \$needle);
      push \@{ \$out{\$row->{path}} }, {
        rev  => \$row->{rev},
        type => 'diff',
        hits => \@hits,
      } if \@hits;
    }
  }

  for my \$path (sort keys %out) {
    print "FILE: \$path\n";
    for my \$entry (sort { \$a->{rev} <=> \$b->{rev} || \$a->{type} cmp \$b->{type} } \@{ \$out{\$path} }) {
      print "  rev \$entry->{rev} \$entry->{type}:\n";
      for my \$hit (\@{ \$entry->{hits} }) {
        print "    \$hit->[0]: \$hit->[1]\n";
      }
    }
    print "\n";
  }
}

my \@args = \@ARGV;

if (\@args && (\$args[0] eq '-s' || \$args[0] eq '-search')) {
  if (\@args == 2) {
    cmd_search(undef, \$args[1]);
    exit 0;
  }
  if (\@args == 3) {
    cmd_search(\$args[1], \$args[2]);
    exit 0;
  }
  die "usage: bedit -s TERM\n       bedit -s FILE TERM\n";
}

exec {\$ORIG} \$ORIG, \@ARGV or die "exec \$ORIG failed: \$!\n";
PATCHED_BEDIT

chmod 755 "$TARGET"

echo "[verify] which bedit"
which bedit
echo

echo "[verify] head -40 /usr/local/bin/bedit"
sed -n '1,40p' /usr/local/bin/bedit
echo

echo "[verify] search one"
bedit -s one || true
