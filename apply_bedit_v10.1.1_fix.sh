#!/usr/bin/env bash
TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bedit install_all.sh man/man1/bedit.1 man/man1/bvi.1; do
  if [ -f "$f" ]; then
    cp "$f" "$f.bak.$TS"
    echo "[backup] $f -> $f.bak.$TS"
  fi
done

cat > bin/bedit <<'BEDITEOF'
#!/usr/bin/env perl
use strict; use warnings;
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname basename);
use POSIX qw(strftime);

my $SEP='::_::'; my $WRAPPER='bedit'; my $EDITOR='vi';
sub home { return '/root' if $>==0; return $ENV{HOME} if $ENV{HOME}; my @pw=getpwuid($<); return $pw[7] if @pw; die "no home\n"; }
my $H=home(); my $ROOT="$H/bedit"; my $RC="$H/.bedit";
my %C=(Access=>"$ROOT/access",Backups=>"$ROOT/backups",Edits=>"$ROOT/edits",Dirs=>"$ROOT/dirs",keepBackupIfNoEdit=>1,ColorDiff=>1,DiffTailLines=>20,exclude=>'*.log,*::_::a,*::_::b,*::_::d');
if(-f $RC){ open(my $fh,'<',$RC) or die; while(<$fh>){ chomp; next if /^\s*#/||/^\s*$/; next unless /^\s*([A-Za-z]\w*)\s*=\s*(.*?)\s*$/; my($k,$v)=($1,$2); $v =~ s{^~}{$H}; $C{$k}=$v; } close($fh); }
for my $d ($C{Access},$C{Backups},$C{Edits},$C{Dirs}){ make_path($d) unless -d $d; }
sub res { my($a)=@_; die "no file\n" unless defined $a && $a ne ''; my $f=($a=~m{^/})?$a:getcwd()."/$a"; my $b=dirname($f); my $l=basename($f); my $r=abs_path($b); $b=$r if defined $r; return("$b/$l",$b,$l); }
sub key { my $b=shift; $b =~ s{^/}{}; $b =~ s{/+}{_}g; $b =~ s{[^A-Za-z0-9._-]}{_}g; return $b eq '' ? 'root' : $b; }
sub parsea { my($f)=@_; open(my $fh,'<',$f) or return; my $line=<$fh>; close($fh); chomp($line) if defined $line; return split(/\t|\0+/,($line//''),4); }
sub latest { my($k,$l)=@_; my $m=0; opendir(my $dh,$C{Backups}) or return 0; while(my $f=readdir($dh)){ next unless $f =~ /^(.+?)\Q$SEP\E(.+?)\Q$SEP\E(\d+)\Q$SEP\Eb$/; $m=$3 if $1 eq $k && $2 eq $l && $3>$m; } closedir($dh); return $m; }
sub meta { my($k,$b)=@_; my $d="$C{Dirs}/$k"; make_path($d) unless -d $d; open(my $fh,'>',"$d/.branch") or die; print $fh "$b\n"; close($fh); }
sub linki { my($kind,$k,$l,$r,$p)=@_; my $d="$C{Dirs}/$k"; make_path($d) unless -d $d; my $ln="$d/$l$SEP$r$SEP$kind"; unlink $ln if -e $ln || -l $ln; symlink($p,$ln); }
sub diffu { my($l,$r,$ll,$rl)=@_; my $t=qx(diff -u -- "$l" "$r"); my $s=$? >> 8; die "diff failed\n" if $s>1; $t =~ s{^\Q--- $l\E}{--- $ll}m; $t =~ s{^\Q\+\+\+ $r\E}{+++ $rl}m; return $t; }
sub color { my($x)=@_; return $x unless $C{ColorDiff} && -t STDOUT; return "\e[32m$x\e[0m" if $x =~ /^\+/ && $x !~ /^\+\+\+/; return "\e[31m$x\e[0m" if $x =~ /^-/ && $x !~ /^---/; return "\e[36m$x\e[0m" if $x =~ /^@@/; return $x; }
sub dtail { my($d)=@_; my @l=split /\n/,$d; my $n=$C{DiffTailLines}; $n=20 unless $n=~/^\d+$/; @l=@l[-$n..-1] if @l>$n; print color($_),"\n" for @l; }
sub excluded { my($path,$leaf)=@_; my @p=grep { $_ ne '' } split(/\s*,\s*/,($C{exclude}//'')); for my $pat (@p){ my $re=quotemeta($pat); $re =~ s/\\\*/.*/g; return 1 if $path =~ /^$re$/ || $leaf =~ /^$re$/; } return 0; }
sub write_rev { my($full,$b,$l,$editor,$src,$diff)=@_; my $k=key($b); meta($k,$b); my $r=latest($k,$l)+1; my $t=time(); my $a="$C{Access}/$k$SEP$l$SEP$r$SEP".'a'; open(my $af,'>',$a) or die; print $af "$t\t".strftime('%Y-%m-%d %H:%M:%S %z',gmtime($t))."\t$full\t$editor\n"; close($af); linki('a',$k,$l,$r,$a); my $bp="$C{Backups}/$k$SEP$l$SEP$r$SEP".'b'; system('cp','--',$src,$bp)==0 or die "Backup failed to $bp\n"; linki('b',$k,$l,$r,$bp); if(length($diff||'')){ my $df="$C{Edits}/$k$SEP$l$SEP$r$SEP".'d'; open(my $fh,'>',$df) or die; print $fh $diff; close($fh); linki('d',$k,$l,$r,$df); } return $r; }
sub qpath { my($q)=@_; return res($q) if $q =~ m{^/}; opendir(my $dh,$C{Access}) or return res($q); my @rows; while(my $f=readdir($dh)){ next unless $f =~ /^(.+?)\Q$SEP\E(.+?)\Q$SEP\E(\d+)\Q$SEP\Ea$/; next unless $2 eq $q; my($e,$h,$p)=parsea("$C{Access}/$f"); push @rows,[$e,$p] if $p; } closedir($dh); @rows=sort{$b->[0]<=>$a->[0]}@rows; return @rows ? res($rows[0][1]) : res($q); }
sub latest_rev_for_query { my($q)=@_; my($f,$b,$l)=qpath($q); my $k=key($b); my $r=latest($k,$l); die "Revision not found\n" unless $r; return($f,$b,$l,$k,$r); }

sub cmd_history {
  my($q)=@_;
  opendir(my $dh,$C{Access}) or die;
  my @rows;
  my($want_full,$want_leaf);
  if(defined $q && $q ne ''){
    if($q =~ m{^/}){ ($want_full,undef,$want_leaf)=res($q); }
    else { $want_leaf=$q; }
  }
  while(my $f=readdir($dh)){
    next unless $f =~ /^(.+?)\Q$SEP\E(.+?)\Q$SEP\E(\d+)\Q$SEP\Ea$/;
    my $rev=$3;
    my($e,$h,$p)=parsea("$C{Access}/$f");
    next unless $p;
    next if defined $want_leaf && $2 ne $want_leaf;
    next if defined $want_full && $p ne $want_full;
    push @rows,[$e,$h,$p,$rev];
  }
  closedir($dh);
  @rows=sort{ $b->[0] <=> $a->[0] || $b->[3] <=> $a->[3] } @rows;
  print "REV  TIMESTAMP                  FILE\n---- -------------------------  ----\n";
  for my $r (@rows){ printf "%-4s %-25s %s\n",$r->[3],$r->[1],$r->[2]; }
}
sub cmd_get {
  my($q,$r)=@_;
  die "usage: bedit -g FILE [REV]\n" unless defined $q && $q ne '';
  my($f,$b,$l,$k,$latest_r)=latest_rev_for_query($q);
  $r = $latest_r unless defined $r && $r ne '';
  die "Revision not found\n" unless $r =~ /^\d+$/;
  open(my $fh,'<',"$C{Backups}/$k$SEP$l$SEP$r$SEP"."b") or die "Revision not found\n";
  print while <$fh>;
  close($fh);
}
sub cmd_search { my($file,$needle)=@_; die "usage: bedit -s TERM\n       bedit -s FILE TERM\n" unless defined $needle && $needle ne ''; my @t; if(defined $file && $file ne ''){ my($f)=qpath($file); push @t,$f if -f $f; } else { opendir(my $dh,$C{Access}) or die; my %seen; while(my $f=readdir($dh)){ next unless $f =~ /^(.+?)\Q$SEP\E(.+?)\Q$SEP\E(\d+)\Q$SEP\Ea$/; my($e,$h,$p)=parsea("$C{Access}/$f"); next unless $p && -f $p; next if $seen{$p}++; push @t,$p; } closedir($dh); } my $pr=0; for my $p (@t){ open(my $fh,'<',$p) or next; my $ln=0; while(my $line=<$fh>){ $ln++; if(index($line,$needle)>=0){ print "MATCHED_FILE\tLINE\tTEXT\n" unless $pr++; chomp $line; print "$p\t$ln\t$line\n"; } } close($fh); } }
sub cmd_where { my($q)=@_; die "usage: bedit -w FILE\n" unless defined $q && $q ne ''; my($wf,$wl); if($q =~ m{^/}){ my($f,undef,$l)=qpath($q); $wf=$f; $wl=$l; } else { $wl=$q; } opendir(my $dh,$C{Access}) or die; my(%seen,@rows); while(my $f=readdir($dh)){ next unless $f =~ /^(.+?)\Q$SEP\E(.+?)\Q$SEP\E(\d+)\Q$SEP\Ea$/; next unless $2 eq $wl; my($e,$h,$p)=parsea("$C{Access}/$f"); next unless $p; next if defined $wf && $p ne $wf; next if $seen{$p}++; push @rows,[$e,$p]; } closedir($dh); @rows=sort{$b->[0]<=>$a->[0]}@rows; print "$_->[1]\n" for @rows; }
sub cmd_diff { my($q,$r1,$r2)=@_; die "usage: bedit -d FILE REV1 REV2\n" unless defined $q && defined $r1 && defined $r2 && $r1=~/^\d+$/ && $r2=~/^\d+$/; my($f,$b,$l)=qpath($q); my $k=key($b); my $left="$C{Backups}/$k$SEP$l$SEP$r1$SEP".'b'; my $right="$C{Backups}/$k$SEP$l$SEP$r2$SEP".'b'; my $ll="$f\@$r1"; my $rl="$f\@$r2"; die "not found: $left\n" unless -f $left; die "not found: $right\n" unless -f $right; my $t=diffu($left,$right,$ll,$rl); print color($_),"\n" for split /\n/,$t; }
sub cmd_restore {
  my($q,$r)=@_;
  die "usage: bedit -r FILE [REV]\n" unless defined $q && $q ne '';
  my($f,$b,$l,$k,$latest_r)=latest_rev_for_query($q);
  $r = $latest_r unless defined $r && $r ne '';
  die "Revision not found\n" unless $r =~ /^\d+$/;
  my $src="$C{Backups}/$k$SEP$l$SEP$r$SEP".'b';
  die "Revision not found\n" unless -f $src;
  die "Target file not found\n" unless -e $f;
  my $tmp="$ROOT/.restore-before-$$";
  system('cp','--',$f,$tmp)==0 or die "Cannot snapshot\n";
  system('cp','--',$src,$f)==0 or die "Restore failed\n";
  my $d=diffu($tmp,$f,"$f\@before_restore","$f\@$r.restored");
  if(length $d){ my $nr=write_rev($f,$b,$l,'restore',$f,$d); unlink $tmp; print "restored $f to rev $r as new rev $nr\n"; }
  else { unlink $tmp; print "already at rev $r for $f\n"; }
}
sub usage {
  die "bedit -r FILE [REV]\n".
      "bedit -g FILE [REV]\n".
      "bedit -s TERM\n".
      "bedit -s FILE TERM\n".
      "bedit -w FILE\n".
      "bedit -d FILE REV1 REV2\n".
      "bedit -h [FILE]\n";
}

if($WRAPPER eq 'bedit'){
  my @args=@ARGV; @args=grep { $_ ne '--' } @args; usage() unless @args;
  if($args[0] eq '-r' || $args[0] eq '-restore'){ cmd_restore($args[1],$args[2]); exit; }
  if($args[0] eq '-g' || $args[0] eq '-get'){ cmd_get($args[1],$args[2]); exit; }
  if($args[0] eq '-s' || $args[0] eq '-search'){ if(@args==2){ cmd_search(undef,$args[1]); exit; } if(@args==3){ cmd_search($args[1],$args[2]); exit; } usage(); }
  if($args[0] eq '-w' || $args[0] eq '-where'){ cmd_where($args[1]); exit; }
  if($args[0] eq '-d' || $args[0] eq '-dif' || $args[0] eq '-diff'){ cmd_diff($args[1],$args[2],$args[3]); exit; }
  if($args[0] eq '-h' || $args[0] eq '-history'){ cmd_history($args[1]); exit; }
  if($args[0] eq '--help'){ usage(); }
  usage();
} else {
  my @files=@ARGV; die "$WRAPPER takes file targets only; use bedit for repo commands\n" unless @files; for(@files){ die "$WRAPPER takes file targets only; use bedit for repo commands\n" if /^-/; }
  my @tracked; my @all;
  for my $arg (@files){ my($f,$b,$l)=res($arg); push @all,$f; next if excluded($f,$l); if(!-e $f){ open(my $fh,'>',$f) or die; close($fh); } my $tmp="$ROOT/.before-$$-$l"; system('cp','--',$f,$tmp)==0 or die "Cannot snapshot\n"; push @tracked,[$f,$b,$l,$tmp]; }
  system($EDITOR,@all)==0 or die "Editor failed\n";
  for my $t (@tracked){ my($f,$b,$l,$tmp)=@$t; my $d=diffu($tmp,$f,$tmp,$f); if(length $d){ dtail($d); my $r=write_rev($f,$b,$l,$EDITOR,$f,$d); print "accessed and edited $l, revision $r\n"; } else { print "accessed but didn't edit $l\n"; } unlink $tmp if -e $tmp; }
}
BEDITEOF
chmod 755 bin/bedit

cat > install_all.sh <<'INSTALLALLOF'
#!/bin/sh
set -u
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
mkdir -p /usr/local/bin /usr/local/share/man/man1
cp -p "$SELF_DIR"/bin/* /usr/local/bin/
chmod 755 /usr/local/bin/*
cp -p "$SELF_DIR"/man/man1/* /usr/local/share/man/man1/
mandb >/dev/null 2>&1 || true
INSTALLALLOF
chmod 755 install_all.sh

cat > man/man1/bedit.1 <<'BEDITMANEOF'
.TH BEDIT 1 "2026-04-13" "bedit v10.1.1" "User Commands"
.SH NAME
bedit \- inspect and operate on tracked revisions in the bedit repository
.SH SYNOPSIS
.B bedit
.BI -r " FILE [REV]"
.br
.B bedit
.BI -g " FILE [REV]"
.br
.B bedit
.BI -s " TERM"
.br
.B bedit
.BI -s " FILE TERM"
.br
.B bedit
.BI -w " FILE"
.br
.B bedit
.BI -d " FILE REV1 REV2"
.br
.B bedit
.BI -h " [FILE]"
.SH DESCRIPTION
.B bedit
owns repository inspection and restore commands.
Editor wrappers such as
.BR bvi ,
.BR bed ,
.BR bnano ,
.BR bpico ,
and
.B bemacs
are for editing files; they do not accept the repository command arguments.
.SH COMMANDS
.TP
.BI -r " FILE [REV]"
Restore FILE from stored revision REV.
If REV is omitted, the latest stored revision for that file is used.
.TP
.BI -g " FILE [REV]"
Print the stored contents of FILE revision REV to stdout.
If REV is omitted, the latest stored revision for that file is printed.
.TP
.BI -s " TERM"
Search all tracked live files for TERM.
.TP
.BI -s " FILE TERM"
Search one tracked file for TERM.
.TP
.BI -w " FILE"
Show known tracked locations for FILE.
.TP
.BI -d " FILE REV1 REV2"
Diff two stored revisions of FILE.
.TP
.BI -h " [FILE]"
Show revision history.
With FILE, constrain history to that tracked file.
Without FILE, show all tracked history.
.SH FILES
.TP
.I ~/.bedit
Optional configuration file.
.TP
.I ~/bedit/access
Access metadata.
.TP
.I ~/bedit/backups
Stored revision contents.
.TP
.I ~/bedit/edits
Stored diffs.
.TP
.I ~/bedit/dirs
Directory index.
BEDITMANEOF

cat > man/man1/bvi.1 <<'BVIMANEOF'
.TH BVI 1 "2026-04-13" "bedit v10.1.1" "User Commands"
.SH NAME
bvi \- tracked vi wrapper for editing files into the bedit repository
.SH SYNOPSIS
.B bvi
.I FILE
.RI [ FILE ...]
.SH DESCRIPTION
.B bvi
opens files in
.B vi
and records access, stored backups, diffs, and revision history in the bedit repository.
Repository commands are owned by
.BR bedit (1),
not by
.B bvi.
.SH SEE ALSO
.BR bedit (1),
.BR bed (1),
.BR bnano (1),
.BR bpico (1),
.BR bemacs (1)
BVIMANEOF

echo
printf '==== quick verify: dispatch help ====\n'
perl -ne 'print if $. <= 220' bin/bedit | sed -n '1,220p' > bedit.v10.1.1.preview.txt
sed -n '1,60p' bedit.v10.1.1.preview.txt
printf '\n==== quick verify: man names ====\n'
sed -n '1,40p' man/man1/bedit.1
printf '\n'
sed -n '1,25p' man/man1/bvi.1
printf '\n==== done ====\n'
