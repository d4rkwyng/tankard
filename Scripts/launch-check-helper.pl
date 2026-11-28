#!/usr/bin/perl
# launch-check.sh's helper (0.9.4). These commands:
#
#   running BIN_ABS BIN_PHYS
#       Prints "pid path" for every running Tankard that shares this user's
#       cache folder: this app (either spelling of its path), and any other
#       build of it (any …/Contents/MacOS/Tankard, or a `swift run` one,
#       …/TankardApp), since every build reads
#       and writes the same ~/Library/Caches/net.mindtricks.tankard. A
#       process of another (non-root) user has its own cache and is left
#       out; so is one of this user whose HOME is visibly another one while
#       ours is not the account's own (a test's throwaway HOME, say). When
#       its HOME can't be read it counts. A path that only starts like
#       Tankard's (Build1app/…/Tankard-helper) is not Tankard.
#
#   mkcache DIR
#       Makes DIR, which must not exist, as one step that nothing can slip
#       into: a private (0700) folder next to it is made and opened
#       (O_NOFOLLOW), its device:inode taken from the open handle, then it
#       is renamed to DIR with renameatx_np(RENAME_EXCL), which fails if
#       anything (a folder, a link, a file) is at DIR by then. DIR must then
#       be that same folder, still empty; it gets the usual mode (0777 less
#       the umask, as the app's own mkdir) through the handle. Prints
#       device:inode. Exit 1, with the reason on stderr, otherwise (and
#       then DIR, if something else is there, is left alone).
#
#   manifest DIR
#       Prints what is in DIR, all the way down, without following links:
#       for each entry its path, type and mode, inode, size, link count and
#       change and modification times (in ns), and for DIR itself its
#       device:inode, mode and modification time (not its change time,
#       which a rename of DIR changes). Two manifests of the same folder
#       differ once anything in it was written, made, removed or renamed.
#       Exit 1 when any of it can't be read.
#
#   detach DIR ID
#       Moves the folder DIR, which must be the folder ID (device:inode,
#       not a link), aside: renameatx_np(RENAME_EXCL) to a new hidden name
#       next to it (.tankard-launch-check.held.*), which is printed. No
#       Tankard writes there (they write to DIR), and anything that makes
#       DIR again makes another folder. Exit 3 when DIR is not that folder
#       (nothing moved, or moved straight back), 1 on any other failure.
#
#   holders DIR
#       Prints "pid fd path" for every handle any process (that lsof can
#       see: all of this user's) has on DIR or anything in it, all the way
#       down, by device:inode, so a folder renamed since the handle was
#       opened is still matched: an open file (for reading too), a folder
#       (an openat() base), a working directory, a mapped file. Exit 0
#       when there is none, 2 when there are, 1 when DIR is not a folder,
#       can't be read all the way down, lsof could not be run, or its
#       listing is not known to be complete.
#       The device:inode of DIR and of everything in it (not following
#       links) is read first; then lsof lists every open file it can see
#       (no file names given), and those records are matched against that
#       set. With names to search for (+D), lsof exits 1 for each one
#       nothing has open, so on a folder with any file not open its status
#       could not tell a complete listing from a failed one. Without them,
#       a complete listing exits 0. So a listing counts as complete only
#       when lsof exits 0 and it shows a handle this process holds on DIR
#       itself (a canary, open while lsof runs). Any non-zero status is an
#       error (exit 1), never "no holders", even when the canary was listed
#       and no other holder was; so is a listing without the canary.
#
#   putback HELD DIR ID
#       Renames the set-aside folder HELD (next to DIR), which must be the
#       folder ID, back to DIR, untouched, anchored as restore is: the
#       folder they are in is opened once and entered (fchdir), HELD is
#       opened from there (O_NOFOLLOW) and must be ID, that folder must
#       still be the one at DIR's parent path and the name HELD in it must
#       still be ID; then it is renamed to DIR with renameatx_np
#       (RENAME_EXCL), and DIR must then be ID (if not, it goes straight
#       back). Exit 0 when done; 4, leaving both as they are, when anything
#       is at DIR by then; 7 when HELD or its parent is not that folder any
#       more (nothing at those names, or at DIR, is touched); 1 on any
#       other failure.
#
#   restore HELD DIR ID [COPY]
#       Empties the set-aside folder HELD (next to DIR), which must be the
#       folder ID, and then, with COPY, fills it with COPY's contents
#       (ditto) and renames it back to DIR with RENAME_EXCL; without COPY,
#       removes it (rmdir). Everything is anchored to the folders
#       themselves, not their names: the folder they are in is opened once
#       and entered (fchdir), HELD is opened from there (O_NOFOLLOW) and
#       must be ID, and the emptying and the copy run inside it (entered
#       through that handle). Before the rename or rmdir, the name HELD (in
#       that same folder) must still be ID, and that folder must still be
#       the one at DIR's parent path; after the rename, DIR must be ID (if
#       not, it goes straight back). So a name or a parent folder replaced
#       meanwhile is never written into, emptied or removed. Exit 0 when
#       done; 4 when something is at DIR by then (HELD is left, refilled);
#       7 when HELD or its parent is not that folder any more (from then
#       on nothing is done, and nothing at those names is touched); 1 on
#       any other failure.
#
#   recreate COPY DIR
#       Makes DIR again, with COPY's contents, for a folder that was copied
#       and then went away: a private folder next to it is made, entered
#       through its handle and filled (ditto), then renamed to DIR with
#       RENAME_EXCL, so nothing that appears at DIR meanwhile is written
#       into. Exit 0 when done, 4 when something is at DIR by then (the
#       private folder is removed again), 7 when DIR's parent was replaced
#       meanwhile, 1 otherwise.
#
#   supervise RESULT STOPFILE SECONDS LOG -- COMMAND...
#       Launches COMMAND (stdout and stderr to LOG) as this process's child,
#       and is the only one that ever signals it. The child is reaped
#       (waitpid) only once nothing more will be sent to it: until then its
#       pid stays reserved, even if it has exited (a zombie), so neither the
#       Quit nor SIGTERM/SIGKILL can reach a reused pid. Once a WNOHANG
#       waitpid reports it gone, nothing is sent to it again.
#       It must stay up SECONDS; then it gets the Quit (osascript, bounded:
#       an alarm at 10s and SIGKILL at 12s, so a stalled osascript can't
#       hold the check), 5s to exit, SIGTERM, 5s more, SIGKILL.
#       RESULT gets "pid N" at launch, then one of
#         exited RC            it exited by itself within SECONDS
#         stopped HOW RC       quit, TERM or KILL ended it
#         aborted              STOPFILE appeared, this process got
#                              SIGTERM/SIGHUP, or its parent died: the
#                              child was SIGKILLed and reaped
#       RC is the exit status, or 128 + the signal, as in bash.
#
# For tests only: LAUNCH_CHECK_TEST_PS is run in place of /bin/ps (so a
# test can list a process as a Tankard whose environment can't be read,
# whatever this Mac's ps shows), LAUNCH_CHECK_TEST_LSOF in place of
# /usr/sbin/lsof (so a test can have the listing fail), and
# LAUNCH_CHECK_TEST_CLEANUP_HOOK is run by restore with `after-empty` right
# after HELD is emptied (inside it), and by recreate with `after-fill`
# right before its rename, but only when
# LAUNCH_CHECK_TEST_HOOKS_ALLOWED is 1, which launch-check.sh sets for its
# helper calls only when run with --test-hooks (release.sh never passes
# it; without it launch-check drops all of them first). Otherwise they are
# ignored and /bin/ps and /usr/sbin/lsof are used.
use strict;
use warnings;
use Fcntl qw(O_RDONLY O_DIRECTORY O_NOFOLLOW);
use POSIX qw(WNOHANG WIFEXITED WEXITSTATUS WIFSIGNALED WTERMSIG _exit);
use Time::HiRes qw(sleep time);
use File::Basename qw(dirname basename);
use Cwd qw(abs_path);

# Set before any command runs.
my $HOOKS = ($ENV{LAUNCH_CHECK_TEST_HOOKS_ALLOWED} // '') eq '1';
sub test_value { my $v = $HOOKS ? $ENV{$_[0]} : undef; return defined $v && $v ne '' ? $v : undef }
my $PS = test_value('LAUNCH_CHECK_TEST_PS') // '/bin/ps';
my $LSOF = test_value('LAUNCH_CHECK_TEST_LSOF') // '/usr/sbin/lsof';
my $CLEANUP_HOOK = test_value('LAUNCH_CHECK_TEST_CLEANUP_HOOK');
delete @ENV{grep { /^LAUNCH_CHECK_TEST_/ } keys %ENV};

my $cmd = shift @ARGV // '';
if ($cmd eq 'running') { running(@ARGV) }
elsif ($cmd eq 'mkcache') { exit mkcache(@ARGV) }
elsif ($cmd eq 'manifest') { exit manifest(@ARGV) }
elsif ($cmd eq 'detach') { exit detach(@ARGV) }
elsif ($cmd eq 'holders') { exit holders(@ARGV) }
elsif ($cmd eq 'putback') { exit putback(@ARGV) }
elsif ($cmd eq 'restore') { exit restore(@ARGV) }
elsif ($cmd eq 'recreate') { exit recreate(@ARGV) }
elsif ($cmd eq 'supervise') { exit supervise(@ARGV) }
else { die "launch-check-helper.pl: unknown command '$cmd'\n" }

# renameatx_np(AT_FDCWD, from, AT_FDCWD, to, RENAME_EXCL): macOS syscall
# 488; AT_FDCWD is -2, RENAME_EXCL 4. True when renamed; $! otherwise.
sub rename_excl { return syscall(488, -2, $_[0], -2, $_[1], 4) == 0 }

sub same_path {
    my ($x, $y) = @_;
    return 0 unless defined $x && defined $y;
    return 1 if $x eq $y;
    my ($ra, $rb) = (abs_path($x), abs_path($y));
    return defined $ra && defined $rb && $ra eq $rb;
}

sub running {
    my ($abs, $phys) = @_;
    my $home = $ENV{HOME} // '';
    my $own_home = (getpwuid($<))[7];
    my $is_own_home = same_path($home, $own_home);
    open(my $ps, '-|', $PS, '-axww', '-o', 'pid=', '-o', 'uid=', '-o', 'comm=') or die "ps: $!\n";
    my @found;
    while (my $line = <$ps>) {
        chomp $line;
        next unless $line =~ /^\s*(\d+)\s+(\d+)\s(.*)$/;
        my ($pid, $uid, $path) = ($1, $2, $3);
        next if $pid == $$;
        if ($path eq $abs || $path eq $phys) { push @found, "$pid $path"; next }
        next unless $path =~ m{(?:^|/)Contents/MacOS/Tankard\z|(?:^|/)TankardApp\z};
        next if $uid != $< && $uid != 0;
        if (!$is_own_home) {
            my $env = env_of($pid);
            # HOME runs to the next " KEY=" or the end, so a path with
            # spaces is not cut short and wrongly dropped.
            if (defined $env && $env =~ /(?:^| )HOME=(.*?)(?= [A-Za-z_][A-Za-z0-9_]*=|\z)/s) {
                next unless same_path($1, $home);
            }
        }
        push @found, "$pid $path";
    }
    close $ps or do {
        print STDERR "launch-check-helper.pl: ps failed\n";
        exit 1;
    };
    print "$_\n" for @found;
}

# The process's command line and environment (`ps -E`), or undef when it
# can't be read.
sub env_of {
    my ($pid) = @_;
    open(my $ps, '-|', $PS, '-E', '-ww', '-p', $pid, '-o', 'command=') or return undef;
    local $/;
    my $text = <$ps>;
    close $ps;
    return defined $text && $text =~ / HOME=/ ? $text : undef;
}

sub mkcache {
    my ($dir) = @_;
    my $fail = sub { print STDERR "$_[0]\n"; return 1 };
    (my $parent = $dir) =~ s{/[^/]+/?\z}{};
    $parent = '/' if $parent eq '';
    my $tmp;
    for (1 .. 20) {
        my $try = sprintf('%s/.tankard-launch-check.%d.%06d', $parent, $$, int(rand(1_000_000)));
        if (mkdir($try, 0700)) { $tmp = $try; last }
        return $fail->("could not make a folder in $parent: $!") unless $!{EEXIST};
    }
    return $fail->("could not make a folder in $parent") unless defined $tmp;
    my $dh;
    unless (sysopen($dh, $tmp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)) {
        my $e = "$!";
        rmdir $tmp;
        return $fail->("could not open the folder made in $parent: $e");
    }
    my @st = stat($dh);
    unless (@st && -d _ && $st[4] == $<) {
        rmdir $tmp;
        return $fail->("the folder made in $parent is not this user's folder");
    }
    my $id = "$st[0]:$st[1]";
    unless (rename_excl($tmp, $dir)) {
        my $e = $!{EEXIST} ? 'it appeared meanwhile' : "$!";
        rmdir $tmp;
        return $fail->("could not make $dir ($e)");
    }
    my @at = lstat($dir);
    return $fail->("$dir is not the folder just made") unless @at && -d _ && "$at[0]:$at[1]" eq $id;
    # Empty, read through the handle (the folder itself, wherever it is).
    chdir($dh) or return $fail->("could not enter the folder made: $!");
    opendir(my $list, '.') or return $fail->("could not list the folder made: $!");
    my @in = grep { $_ ne '.' && $_ ne '..' } readdir $list;
    closedir $list;
    return $fail->("$dir was written to while it was made") if @in;
    chmod(0777 & ~umask, $dh) or return $fail->("could not set the mode of $dir: $!");
    print "$id\n";
    return 0;
}

sub manifest {
    my ($dir) = @_;
    my @root = Time::HiRes::lstat($dir);
    # Through a link to the folder, as launch-check uses it.
    @root = Time::HiRes::stat($dir) if @root && -l _;
    unless (@root && -d _) { print STDERR "launch-check-helper.pl: $dir is not a folder\n"; return 1 }
    my @out = (sprintf("%d:%d %o %.9f", $root[0], $root[1], $root[2], $root[9]));
    my $ok = 1;
    my $walk;
    $walk = sub {
        my ($rel) = @_;
        my $path = $rel eq '' ? $dir : "$dir/$rel";
        my $dh;
        unless (opendir($dh, $path)) { $ok = 0; print STDERR "launch-check-helper.pl: could not list $path: $!\n"; return }
        my @names = sort grep { $_ ne '.' && $_ ne '..' } readdir $dh;
        closedir $dh;
        for my $name (@names) {
            my $r = $rel eq '' ? $name : "$rel/$name";
            my @st = Time::HiRes::lstat("$dir/$r");
            unless (@st) { $ok = 0; print STDERR "launch-check-helper.pl: could not read $dir/$r: $!\n"; next }
            (my $shown = $r) =~ s/([\\\n\t])/sprintf('\\%02x', ord $1)/ge;
            push @out, sprintf("%s\t%o %d %d %d %.9f %.9f", $shown, $st[2], $st[1], $st[7], $st[3], $st[10], $st[9]);
            $walk->($r) if -d _;
        }
    };
    $walk->('');
    return 1 unless $ok;
    print "$_\n" for @out;
    return 0;
}

sub detach {
    my ($dir, $id) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[1]\n"; return $_[0] };
    my @st = lstat($dir);
    return $fail->(3, "$dir is not the folder $id") unless @st && -d _ && "$st[0]:$st[1]" eq $id;
    my $parent = dirname($dir);
    my $held;
    for (1 .. 20) {
        my $try = sprintf('%s/.tankard-launch-check.held.%d.%06d', $parent, $$, int(rand(1_000_000)));
        if (rename_excl($dir, $try)) { $held = $try; last }
        next if $!{EEXIST};
        return $fail->(3, "$dir went away") if $!{ENOENT};
        return $fail->(1, "could not move $dir aside: $!");
    }
    return $fail->(1, "could not move $dir aside") unless defined $held;
    my @at = lstat($held);
    unless (@at && -d _ && "$at[0]:$at[1]" eq $id) {
        # Something took the folder's place between the check and the
        # rename: it goes straight back, untouched.
        return $fail->(3, "$dir changed as it was moved aside; it was put back") if rename_excl($held, $dir);
        return $fail->(3, "$dir changed as it was moved aside, and could not be put back: it is at $held");
    }
    print "$held\n";
    return 0;
}

sub holders {
    my ($dir) = @_;
    my @st = stat($dir);
    unless (@st && -d _) { print STDERR "launch-check-helper.pl: $dir is not a folder\n"; return 1 }
    # The canary: a handle of our own on DIR, which a complete listing shows.
    my $canary;
    unless (sysopen($canary, $dir, O_RDONLY | O_DIRECTORY)) { print STDERR "launch-check-helper.pl: could not open $dir: $!\n"; return 1 }
    my @cst = stat($canary);
    my $dir_id = "$st[0]:$st[1]";
    unless (@cst && "$cst[0]:$cst[1]" eq $dir_id) { print STDERR "launch-check-helper.pl: $dir changed as it was opened\n"; return 1 }
    my $canary_fd = fileno($canary);
    # DIR and everything in it, by device:inode (lstat: a link is itself).
    my %in = ($dir_id => 1);
    my $ok = 1;
    my $walk;
    $walk = sub {
        my ($path) = @_;
        my $dh;
        unless (opendir($dh, $path)) { $ok = 0; print STDERR "launch-check-helper.pl: could not list $path: $!\n"; return }
        my @names = grep { $_ ne '.' && $_ ne '..' } readdir $dh;
        closedir $dh;
        for my $name (@names) {
            my @e = lstat("$path/$name");
            unless (@e) { $ok = 0; print STDERR "launch-check-helper.pl: could not read $path/$name: $!\n"; next }
            $in{"$e[0]:$e[1]"} = 1;
            $walk->("$path/$name") if -d _;
        }
    };
    $walk->($dir);
    unless ($ok) { print STDERR "launch-check-helper.pl: $dir could not be read all the way down, so its holders are not known\n"; return 1 }
    my $lsof = open(my $out, '-|', $LSOF, '-nP', '-w', '-F', 'pfDin');
    unless ($lsof) { print STDERR "launch-check-helper.pl: lsof: $!\n"; return 1 }
    my ($pid, %file, @found);
    my $seen = 0;
    # One file's record (f, then D, i, n) is complete at the next f or p.
    my $flush = sub {
        return unless defined $pid && defined $file{f};
        my %r = %file;
        %file = ();
        return if $pid == $lsof;
        return unless defined $r{D} && defined $r{i} && $r{D} =~ /^0x[0-9a-f]+\z/i && $r{i} =~ /^\d+\z/;
        my $id = hex($r{D}) . ":$r{i}";
        return unless $in{$id};
        if ($pid == $$ && $r{f} eq $canary_fd && $id eq $dir_id) { $seen = 1; return }
        push @found, "$pid $r{f} " . ($r{n} // '?');
    };
    while (my $line = <$out>) {
        chomp $line;
        my ($tag, $value) = (substr($line, 0, 1), substr($line, 1));
        if ($tag eq 'p') { $flush->(); $pid = $value; %file = () }
        elsif ($tag eq 'f') { $flush->(); $file{f} = $value }
        elsif ($tag eq 'D' || $tag eq 'i' || $tag eq 'n') { $file{$tag} = $value if defined $file{f} }
    }
    $flush->();
    close $out;
    close $canary;
    # Only 0 is a complete listing (see above); anything else (1, not run,
    # killed) tells nothing. Holders it did list are holders either way.
    my $rc = $? & 127 ? 255 : $? >> 8;
    print "$_\n" for @found;
    return 2 if @found;
    if ($rc != 0) { print STDERR "launch-check-helper.pl: lsof failed ($rc), so its listing of $dir is not complete\n"; return 1 }
    unless ($seen) { print STDERR "launch-check-helper.pl: lsof did not list this process's own handle on $dir, so its listing is not complete\n"; return 1 }
    return 0;
}

sub putback {
    my ($held, $dir, $id) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[1]\n"; return $_[0] };
    return $fail->(1, 'putback: bad arguments') unless defined $id;
    my $parent = dirname($dir);
    return $fail->(1, "$held is not next to $dir") unless dirname($held) eq $parent;
    my ($held_name, $dir_name) = (basename($held), basename($dir));
    my $p;
    sysopen($p, $parent, O_RDONLY | O_DIRECTORY) or return $fail->(7, "could not open $parent: $!");
    my @pst = stat($p);
    my $parent_id = "$pst[0]:$pst[1]";
    chdir($p) or return $fail->(7, "could not enter $parent: $!");
    my $h;
    sysopen($h, $held_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) or return $fail->(7, "$held is not a folder any more: $!");
    my @hst = stat($h);
    return $fail->(7, "$held is not the folder $id any more") unless @hst && "$hst[0]:$hst[1]" eq $id;
    my @now = stat($parent);
    return $fail->(7, "$parent is not the folder it was any more") unless @now && "$now[0]:$now[1]" eq $parent_id;
    return $fail->(7, "$held is not the folder $id any more") unless id_at($held_name) eq $id;
    unless (rename_excl($held_name, $dir_name)) {
        return 4 if $!{EEXIST};
        return $fail->(1, "could not rename $held to $dir: $!");
    }
    return 0 if id_at($dir_name) eq $id;
    # Not the folder set aside: it goes straight back, untouched.
    return $fail->(7, "$held changed as it was put back; it was moved back") if rename_excl($dir_name, $held_name);
    return $fail->(7, "$held changed as it was put back, and is now at $dir");
}

# The device:inode of what NAME (relative to the working folder) is,
# without following a link; '' when there is nothing.
sub id_at { my @st = lstat($_[0]); return @st ? "$st[0]:$st[1]" : '' }

# Empties the working folder (already entered through its handle).
sub empty_here {
    opendir(my $list, '.') or return 0;
    my @in = grep { $_ ne '.' && $_ ne '..' } readdir $list;
    closedir $list;
    for my $name (@in) { system('/bin/rm', '-rf', '--', "./$name") == 0 or return 0 }
    opendir($list, '.') or return 0;
    @in = grep { $_ ne '.' && $_ ne '..' } readdir $list;
    closedir $list;
    return !@in;
}

sub restore {
    my ($held, $dir, $id, $copy) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[1]\n"; return $_[0] };
    return $fail->(1, 'restore: bad arguments') unless defined $id;
    my $parent = dirname($dir);
    return $fail->(1, "$held is not next to $dir") unless dirname($held) eq $parent;
    my ($held_name, $dir_name) = (basename($held), basename($dir));
    my $p;
    sysopen($p, $parent, O_RDONLY | O_DIRECTORY) or return $fail->(7, "could not open $parent: $!");
    my @pst = stat($p);
    my $parent_id = "$pst[0]:$pst[1]";
    chdir($p) or return $fail->(7, "could not enter $parent: $!");
    my $h;
    sysopen($h, $held_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) or return $fail->(7, "$held is not a folder any more: $!");
    my @hst = stat($h);
    return $fail->(7, "$held is not the folder $id any more") unless @hst && "$hst[0]:$hst[1]" eq $id;
    chdir($h) or return $fail->(1, "could not enter $held: $!");
    my @here = stat('.');
    return $fail->(7, "$held is not the folder $id any more") unless @here && "$here[0]:$here[1]" eq $id;
    empty_here() or return $fail->(1, "could not empty $held");
    system($CLEANUP_HOOK, 'after-empty') if defined $CLEANUP_HOOK;
    if (defined $copy) {
        system('/usr/bin/ditto', "$copy/", './') == 0 or return $fail->(1, "could not copy $copy back into $held");
    }
    # Back in the folder they are in; it must still be DIR's parent, and
    # HELD in it must still be the folder emptied.
    chdir($p) or return $fail->(1, "could not enter $parent: $!");
    my @now = stat($parent);
    return $fail->(7, "$parent is not the folder it was any more") unless @now && "$now[0]:$now[1]" eq $parent_id;
    return $fail->(7, "$held is not the folder $id any more") unless id_at($held_name) eq $id;
    unless (defined $copy) {
        rmdir($held_name) or return $fail->(1, "could not remove $held: $!");
        return 0;
    }
    unless (rename_excl($held_name, $dir_name)) {
        return 4 if $!{EEXIST};
        return $fail->(1, "could not rename $held to $dir: $!");
    }
    return 0 if id_at($dir_name) eq $id;
    # Not the folder emptied: it goes straight back, untouched.
    return $fail->(7, "$held changed as it was put back; it was moved back") if rename_excl($dir_name, $held_name);
    return $fail->(7, "$held changed as it was put back, and is now at $dir");
}

sub recreate {
    my ($copy, $dir) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[1]\n"; return $_[0] };
    return $fail->(1, 'recreate: bad arguments') unless defined $dir;
    my $parent = dirname($dir);
    my $dir_name = basename($dir);
    my @cst = stat($copy);
    return $fail->(1, "$copy is not a folder") unless @cst && -d _;
    my $p;
    sysopen($p, $parent, O_RDONLY | O_DIRECTORY) or return $fail->(7, "could not open $parent: $!");
    my @pst = stat($p);
    my $parent_id = "$pst[0]:$pst[1]";
    chdir($p) or return $fail->(7, "could not enter $parent: $!");
    my $tmp;
    for (1 .. 20) {
        my $try = sprintf('.tankard-launch-check.new.%d.%06d', $$, int(rand(1_000_000)));
        if (mkdir($try, 0700)) { $tmp = $try; last }
        return $fail->(1, "could not make a folder in $parent: $!") unless $!{EEXIST};
    }
    return $fail->(1, "could not make a folder in $parent") unless defined $tmp;
    my $t;
    sysopen($t, $tmp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) or return $fail->(1, "could not open $parent/$tmp: $!");
    my @tst = stat($t);
    return $fail->(1, "$parent/$tmp is not this user's folder") unless @tst && -d _ && $tst[4] == $<;
    my $id = "$tst[0]:$tst[1]";
    # Removes the private folder again (only it: by its handle, then by
    # its name only while that is still it).
    my $drop = sub {
        chdir($t) && empty_here() && chdir($p) && id_at($tmp) eq $id && rmdir($tmp);
        return $_[0];
    };
    chdir($t) or return $drop->($fail->(1, "could not enter $parent/$tmp: $!"));
    system('/usr/bin/ditto', "$copy/", './') == 0 or return $drop->($fail->(1, "could not copy $copy into $parent/$tmp"));
    chmod($cst[2] & 07777, $t) or return $drop->($fail->(1, "could not set the mode of $parent/$tmp: $!"));
    chdir($p) or return $fail->(1, "could not enter $parent: $!");
    system($CLEANUP_HOOK, 'after-fill') if defined $CLEANUP_HOOK;
    my @now = stat($parent);
    return $drop->($fail->(7, "$parent is not the folder it was any more")) unless @now && "$now[0]:$now[1]" eq $parent_id;
    return $fail->(1, "$parent/$tmp is not the folder made any more") unless id_at($tmp) eq $id;
    unless (rename_excl($tmp, $dir_name)) {
        return $drop->(4) if $!{EEXIST};
        return $drop->($fail->(1, "could not rename $parent/$tmp to $dir: $!"));
    }
    return 0 if id_at($dir_name) eq $id;
    return $fail->(1, "$dir changed as it was made; it was moved back to $parent/$tmp") if rename_excl($dir_name, $tmp);
    return $fail->(1, "$dir changed as it was made");
}

sub rc_of {
    my ($st) = @_;
    return WEXITSTATUS($st) if WIFEXITED($st);
    return 128 + WTERMSIG($st) if WIFSIGNALED($st);
    return 255;
}

sub supervise {
    my ($result, $stopfile, $seconds, $log, $dashes, @command) = @_;
    die "launch-check-helper.pl supervise: bad arguments\n" unless defined $dashes && $dashes eq '--' && @command;
    my $parent = getppid();
    my $asked = 0;
    $SIG{TERM} = $SIG{HUP} = sub { $asked = 1 };
    open(my $out, '>', $result) or die "launch-check-helper.pl: $result: $!\n";
    $out->autoflush(1);
    my $aborted = sub { $asked || -e $stopfile || getppid() != $parent };
    return 3 if $aborted->();

    my $pid = fork();
    die "launch-check-helper.pl: fork: $!\n" unless defined $pid;
    if ($pid == 0) {
        $SIG{TERM} = $SIG{HUP} = 'DEFAULT';
        open(STDIN, '<', '/dev/null');
        open(STDOUT, '>', $log) or _exit(127);
        open(STDERR, '>&', \*STDOUT) or _exit(127);
        exec(@command) or _exit(127);
    }
    print $out "pid $pid\n";

    # The child's status once reaped; undef while its pid is still ours.
    my $status;
    my $gone = sub {
        return 1 if defined $status;
        if (waitpid($pid, WNOHANG) == $pid) { $status = $?; return 1 }
        return 0;
    };
    # Sends signal $_[0] to the child, unless it has been reaped. Returns
    # whether it was sent.
    my $signal = sub { return 0 if $gone->(); kill $_[0], $pid; return 1 };
    my $abort = sub {
        my @also = @_;
        for my $other (@also) { kill 'KILL', $other; waitpid($other, 0) }
        $signal->('KILL');
        unless (defined $status) { waitpid($pid, 0); $status = $? }
        print $out "aborted\n";
        return 3;
    };
    # Polls for up to $_[0] seconds; true once the child is reaped.
    my $wait_gone = sub {
        my $until = time + $_[0];
        while (time < $until) {
            return 1 if $gone->();
            return undef if $aborted->();
            sleep 0.1;
        }
        return $gone->();
    };

    my $up = $wait_gone->($seconds);
    return $abort->() if !defined $up;
    if ($up) {
        print $out 'exited ' . rc_of($status) . "\n";
        return 0;
    }

    # The Quit: a Quit Apple event to this pid only (not reaped, so it is
    # still this child, even if it has just exited).
    my $how = 'quit';
    unless ($gone->()) {
        my $js = "ObjC.import('AppKit'); var a = \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid); if (a) a.terminate; ''";
        my $osa = fork();
        die "launch-check-helper.pl: fork: $!\n" unless defined $osa;
        if ($osa == 0) {
            $SIG{TERM} = $SIG{HUP} = 'DEFAULT';
            open(STDIN, '<', '/dev/null');
            open(STDOUT, '>', '/dev/null');
            open(STDERR, '>', '/dev/null');
            alarm 10;
            exec 'osascript', '-l', 'JavaScript', '-e', $js or _exit(127);
        }
        my $until = time + 12;
        my $done = 0;
        while (time < $until) {
            if (waitpid($osa, WNOHANG) == $osa) { $done = 1; last }
            return $abort->($osa) if $aborted->();
            sleep 0.1;
        }
        unless ($done) {
            # Not reaped, so this is still the osascript started above.
            kill 'KILL', $osa;
            waitpid($osa, 0);
            print STDERR "launch-check: the Quit's osascript did not finish within 10s; it was stopped\n";
        }
    }
    my $stopped = $wait_gone->(5);
    return $abort->() if !defined $stopped;
    if (!$stopped && $signal->('TERM')) {
        $how = 'TERM';
        print STDERR "launch-check: pid $pid was still up 5s after the Quit; sent it SIGTERM\n";
        $stopped = $wait_gone->(5);
        return $abort->() if !defined $stopped;
        if (!$stopped && $signal->('KILL')) {
            $how = 'KILL';
            print STDERR "launch-check: pid $pid was still up 5s after SIGTERM; sent it SIGKILL\n";
        }
    }
    # Nothing more is sent to it: now it may be reaped.
    unless (defined $status) { waitpid($pid, 0); $status = $? }
    print $out "stopped $how " . rc_of($status) . "\n";
    return 0;
}
