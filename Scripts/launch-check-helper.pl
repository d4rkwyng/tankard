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
#       DIR again makes another folder. Exit 3 when a lookup found that DIR
#       is not that folder (nothing moved, or moved straight back), 1 on
#       any other failure (DIR could not be looked up, say).
#
#   holders DIR ID
#       Prints "pid fd path" for every handle any process (that lsof can
#       see: all of this user's) has on DIR or anything in it, all the way
#       down, by device:inode, so a folder renamed since the handle was
#       opened is still matched: an open file (for reading too), a folder
#       (an openat() base), a working directory, a mapped file. Exit 0
#       when there is none, 2 when there are (and the listing is
#       complete), 1 when DIR is not a folder, is not the folder ID
#       (device:inode; no ID given is 1 too), can't be read all the way
#       down, changed while it was read, lsof could not be run, or its
#       listing is not known to be complete (the holders it did list are
#       printed then too). A relative DIR is taken from the working folder
#       at the start.
#       DIR is opened first (the canary, below), and the open folder must
#       be ID before anything is walked or listed, so a folder put at the
#       name before the canary is opened is never inventoried in ID's
#       place. The device:inode of that
#       folder and of everything in it (not following links) is read from
#       that handle down: each folder is entered through its handle, and a
#       folder in it is opened (O_NOFOLLOW) relative to it and must be what
#       was read there, so a name replaced meanwhile is never walked. A
#       listing that fails part-way (readdir's error, not its end) is not
#       read all the way down. After the walk the name DIR must still be
#       that folder. Then lsof lists every open file it can see (no file
#       names given), and those records are matched against that set.
#       With names to search for (+D), lsof exits 1 for each one nothing
#       has open, so on a folder with any file not open its status could
#       not tell a complete listing from a failed one. Without them, a
#       complete listing exits 0. So a listing counts as complete only
#       when lsof exits 0 and it shows a handle this process holds on DIR
#       itself (a canary, open while lsof runs). Any non-zero status is an
#       error (exit 1), never "no holders" or "holders" (2), even when the
#       canary or a holder was listed; so is a listing without the canary
#       (even one that lists holders).
#       Devices are compared as their unsigned 32 bits: Perl's st_dev is
#       signed (a device with the high bit set, devfs say, is negative),
#       lsof's D (and stat(1)'s %d) unsigned. Every device:inode the helper
#       prints or compares (an ID argument too) is spelled that way.
#
#   putback HELD DIR ID
#       Renames the set-aside folder HELD (next to DIR), which must be the
#       folder ID, back to DIR, untouched, anchored as restore is: the
#       folder they are in is opened once and entered (fchdir), HELD is
#       opened from there (O_NOFOLLOW) and must be ID, that folder must
#       still be the one at DIR's parent path and the name HELD in it must
#       still be ID; then it is put back as `Putting back` below says.
#       Exit 0 when done (a lookup of DIR finds ID); 4, leaving both as
#       they are, when the exclusive rename finds something at DIR's name;
#       7 when a lookup found that HELD, or the folder they are in, is not
#       that folder any more (before the rename: nothing was moved), or,
#       right after the rename, that DIR's name holds something else, or
#       nothing, and that was moved off again (or was gone by then); 8
#       when, right after the rename, a lookup found something that is not
#       that folder under DIR's name and it could not be moved off it; 1
#       on any other failure, a lookup that failed (so nothing is known)
#       among them: opening the folder they are in fails with ELOOP (a
#       link loop on the way, as look() says unknown) is 1, not 7. Nothing is ever deleted. With 7, 8 and 1 (once the
#       arguments are read), one line on stdout says where things are, as
#       `What a message may say` below.
#
#   Putting back (putback, restore): rename then verify. A rename goes by
#       name, so whatever took HELD's name after the last check is what
#       moves. So it is renamed with renameatx_np(RENAME_EXCL), both names
#       relative to the handle of the folder they are in, and what is at
#       DIR is then checked: ID is done. Anything else is moved straight
#       off DIR's name again (it may have taken HELD's name between the
#       check and the rename, or DIR's name after it: which, the lookups
#       made after the rename can't tell, so no message says), exclusively and relative to that same handle: back to
#       HELD's name, or, when something has taken that by then, to a new
#       hidden name next to it (.tankard-launch-check.decoy.*). It is at
#       DIR for that moment only, and the checked folder (wherever it was
#       moved: its handle tells, F_GETPATH) is never touched. Only when no
#       rename is possible any more does it stay under DIR's name (exit 8,
#       said so); if it is gone from there by then (moved by something
#       else), that is 7, and where it is is not known. Every clause about
#       it starts from what was found ("right after the rename of HELD to
#       DIR in the folder that was PARENT, a lookup of that name found
#       …"); "what took its place" is what was found in the checked
#       folder's place there, whenever it came there.
#
#   What a message may say (putback, restore; launch-check.sh's cleanup
#       messages follow the same rule through `look`). Every lookup has
#       one of three results: found (its device:inode), absent (the
#       lookup said ENOENT or ENOTDIR), or unknown (it failed any other
#       way: EACCES, say; the error is kept). Only `absent` is ever said
#       as "nothing is at PATH"; `unknown` is said as "could not be told",
#       with the error. A path is named as where something is ("X is at
#       PATH") only when a lookup of that very path, made for that line,
#       found X's device:inode. What was seen only through the handle of
#       the folder they were in (the renames, the names in it) is said as
#       "NAME in the folder that was PARENT" (PARENT being its path when
#       the command started), never as a path; where that folder is now is
#       given by its handle (F_GETPATH) and named only when a lookup there
#       finds what is claimed. The line ends with `[facts: …]`: the
#       checked folder's device:inode and every lookup made for the line
#       with its result (`lstat PATH = device:inode`, `= absent`, or
#       `= unknown (EACCES, Permission denied)`), the handles' paths, and
#       what was seen through the handle; a lookup made earlier in the
#       command says when (`right after the rename, lstat …`), and backs
#       no "is at". When a lookup was unknown, the
#       checked folder was not found, or what was seen through the handle
#       is not found by path, the line says to look at each of them before
#       deleting anything.
#
#   look ID PATH
#       For launch-check.sh's messages: what is at PATH now against the
#       folder ID, as one line of three tab-separated fields: `checked`
#       (it is ID), `folder` (another folder), `other` (not a folder),
#       `absent` (ENOENT or ENOTDIR) or `unknown` (any other error); the
#       device:inode found (or the error, or -); and the lookups made, as
#       facts. A link is looked through once (stat). Always exit 0.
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
#       the one at DIR's parent path; after the rename, a lookup of DIR
#       must find ID (if not, what was moved goes straight back). So a
#       name or a parent folder replaced meanwhile is never written into,
#       emptied or removed. The rename back is as `Putting back` above.
#       Exit 0 when done; 4 when something is at DIR's name by then (HELD
#       is left, refilled); 7 when a lookup found that HELD or its parent
#       is not that folder any more (from then on nothing is done, and
#       nothing at those names is written into); 8 as putback's; 1 on any
#       other failure (a failed lookup among them). With 7, 8 and 1, one
#       line on stdout says, as putback's, where things are, and first
#       what restore did to the checked folder by then (nothing yet,
#       emptied, or emptied and refilled from COPY; or that the emptying
#       or the refilling did not finish).
#
#   recreate COPY DIR
#       Makes DIR again, with COPY's contents, for a folder that was copied
#       and then went away: a private folder next to it is made, entered
#       through its handle and filled (ditto), then renamed to DIR with
#       RENAME_EXCL, so nothing that appears at DIR meanwhile is written
#       into. Exit 0 when done (a lookup of DIR finds the folder made), 4
#       when something is at DIR by then (the private folder is removed
#       again), 7 when DIR's parent is not there or was replaced
#       meanwhile, 1 otherwise; the message says whether the private
#       folder was removed again.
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
# right before its rename. LAUNCH_CHECK_TEST_HELPER_HOOK is run with a
# phase and paths at the windows the tests hit: `holders-before-canary
# DIR` (before DIR is first read), `holders-after-canary DIR`
# (the canary open and checked, before the walk), `holders-before-descend
# PATH` (a folder in DIR read, before it is opened), `holders-after-walk
# DIR`, and `putback-before-rename HELD DIR`, `putback-after-rename HELD
# DIR` (restore's the same, `restore-…`), right before and after the
# rename into DIR's place. LAUNCH_CHECK_TEST_READDIR_FAIL names an entry
# after which reading a folder's listing fails (EIO). The command
# `listing-match CANARY_PID CANARY_FD ID... < LISTING` matches an lsof -F
# pfDin listing against the ids (@PATH: PATH's, by lstat) as holders does,
# prints the holders, then `canary seen` when the first id held by
# CANARY_PID at CANARY_FD was listed. All of them only when
# LAUNCH_CHECK_TEST_HOOKS_ALLOWED is 1, which launch-check.sh sets for its
# helper calls only when run with --test-hooks (release.sh never passes
# it; without it launch-check drops all of them first). Otherwise they are
# ignored (listing-match is an unknown command) and /bin/ps and
# /usr/sbin/lsof are used.
use strict;
use warnings;
use Fcntl qw(O_RDONLY O_DIRECTORY O_NOFOLLOW);
use POSIX qw(WNOHANG WIFEXITED WEXITSTATUS WIFSIGNALED WTERMSIG _exit EIO ENOENT ENOTDIR EEXIST ELOOP);
use Time::HiRes qw(sleep time);
use File::Basename qw(dirname basename);
use Cwd qw(abs_path getcwd);

# Set before any command runs.
my $HOOKS = ($ENV{LAUNCH_CHECK_TEST_HOOKS_ALLOWED} // '') eq '1';
sub test_value { my $v = $HOOKS ? $ENV{$_[0]} : undef; return defined $v && $v ne '' ? $v : undef }
my $PS = test_value('LAUNCH_CHECK_TEST_PS') // '/bin/ps';
my $LSOF = test_value('LAUNCH_CHECK_TEST_LSOF') // '/usr/sbin/lsof';
my $CLEANUP_HOOK = test_value('LAUNCH_CHECK_TEST_CLEANUP_HOOK');
my $HELPER_HOOK = test_value('LAUNCH_CHECK_TEST_HELPER_HOOK');
my $READDIR_FAIL = test_value('LAUNCH_CHECK_TEST_READDIR_FAIL');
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
elsif ($cmd eq 'look') { exit look_cmd(@ARGV) }
elsif ($cmd eq 'supervise') { exit supervise(@ARGV) }
elsif ($cmd eq 'listing-match' && $HOOKS) { exit listing_match(@ARGV) }
else { die "launch-check-helper.pl: unknown command '$cmd'\n" }

# renameatx_np(AT_FDCWD, from, AT_FDCWD, to, RENAME_EXCL): macOS syscall
# 488; AT_FDCWD is -2, RENAME_EXCL 4. True when renamed; $! otherwise.
sub rename_excl { return syscall(488, -2, $_[0], -2, $_[1], 4) == 0 }

# The same with both names relative to the folder open as fd $_[0].
sub rename_excl_in { my ($fd, $from, $to) = @_; return syscall(488, $fd, $from, $fd, $to, 4) == 0 }

# F_GETPATH (50): where the file open as $_[0] is now; undef when that
# can't be told.
sub path_of {
    my $buf = "\0" x 1024;
    return undef unless fcntl($_[0], 50, $buf);
    $buf =~ s/\0.*\z//s;
    return $buf eq '' ? undef : $buf;
}

# PATH as an absolute path (a relative one from the working folder now),
# so a later chdir does not change what it names; undef when the working
# folder can't be told.
sub absolute {
    my ($path) = @_;
    return $path if $path =~ m{\A/};
    my $cwd = getcwd();
    return defined $cwd ? "$cwd/$path" : undef;
}

# The last error ($!) as "EACCES, Permission denied". Call it right after
# the failure.
sub errtext {
    my ($n, $text) = ($! + 0, "$!");
    local $! = $n;
    my ($name) = grep { $!{$_} } keys %!;
    return ($name // "errno $n") . ", $text";
}

# What is at PATH now (lstat; with $follow, stat), as one of three results,
# never fewer (see `What a message may say` in the header):
#   { id => 'device:inode', folder => 0|1, link => 0|1 }   it was found
#   { absent => 1 }               the lookup said ENOENT or ENOTDIR
#   { unknown => 'EACCES, Permission denied' }   it could not be looked up
# each with `path` and `how` (lstat or stat) for the facts a message prints.
sub look {
    my ($path, $follow) = @_;
    my %o = (path => $path, how => $follow ? 'stat' : 'lstat');
    my @st = $follow ? stat($path) : lstat($path);
    if (@st) {
        @o{qw(id folder link)} = (devino(@st[0, 1]), (-d _ ? 1 : 0), (!$follow && -l _ ? 1 : 0));
    } elsif ($! == ENOENT || $! == ENOTDIR) {
        $o{absent} = 1;
    } else {
        $o{unknown} = errtext();
    }
    return \%o;
}

# The same for NAME in the folder open as $p (entered through its handle),
# which was at the path $was when the command started: what is seen this
# way says nothing about any path, and is printed as such.
sub look_in {
    my ($p, $name, $was) = @_;
    unless (chdir($p)) {
        return { path => "$name (in the folder that was $was)", how => 'lstat', unknown => errtext() };
    }
    my $o = look($name);
    $o->{path} = "$name (in the folder that was $was)";
    return $o;
}

sub is_id { my ($o, $id) = @_; return defined $o->{id} && $o->{id} eq $id }

# A lookup's result, and the lookup with its result, as a message's facts
# print them: `lstat PATH = device:inode`, `= absent` or `= unknown (…)`.
sub result { my ($o) = @_; return defined $o->{id} ? $o->{id} : $o->{absent} ? 'absent' : "unknown ($o->{unknown})" }
# A lookup made earlier in the command than the line it is printed in
# carries when (`when`), and is printed after it: true then, not now.
sub fact { my ($o) = @_; return (defined $o->{when} ? "$o->{when}, " : '') . "$o->{how} $o->{path} = " . result($o) }

# The one line putback and restore print about where things are (see `What
# a message may say`). $c: h (the checked folder's handle, if open), id
# (the checked folder), held, dir, p and parent_id (the handle and
# device:inode of the folder they were in, if open), done (what was done
# before, said first), looks (lookups the caller made for its own clauses),
# pinned (what the caller saw through p), unsure (the caller's clauses
# don't add up to a place). @clauses: what happened, from the caller.
# Every path it names as a place was looked up here, by that path.
sub where_line {
    my ($c, @clauses) = @_;
    my ($id, $dir, $held) = @$c{qw(id dir held)};
    my @looks;
    my $see = sub { my $o = look(@_); push @looks, $o; return $o };
    my ($at_dir, $at_held) = ($see->($dir), $see->($held));
    my ($at, $hp);
    if (is_id($at_dir, $id)) { $at = $dir }
    elsif (is_id($at_held, $id)) { $at = $held }
    elsif (defined $c->{h}) {
        $hp = path_of($c->{h});
        $at = $hp if defined $hp && is_id($see->($hp), $id);
    }
    my @line = grep { defined } $c->{done};
    push @line, defined $at ? "the checked folder is at $at" : 'where the checked folder is now could not be told';
    unless (defined $at && $at eq $dir) {
        push @line, $at_dir->{absent} ? "nothing is at $dir"
            : defined $at_dir->{id} ? "what is at $dir ($at_dir->{id}) is not the checked folder"
            : "what is at $dir, if anything, could not be told (the lookup failed: $at_dir->{unknown})";
    }
    push @line, @clauses;
    my @facts = ("the checked folder = $id");
    push @facts, map { fact($_) } @looks;
    push @facts, "the checked folder's handle says " . ($hp // 'no path') if defined $c->{h} && !(defined $at && !defined $hp);
    if (defined $c->{p}) {
        my $parent = dirname($dir);
        my $pp = path_of($c->{p});
        my $now = $see->($parent, 1);
        push @facts, "the folder they were in = $c->{parent_id}", fact($now), "that folder's handle says " . ($pp // 'no path');
    }
    my @more = (@{ $c->{looks} // [] }, @{ $c->{pinned} // [] });
    push @facts, map { fact($_) } @more;
    my $unsure = $c->{unsure} || !defined $at || grep { defined $_->{unknown} } @looks, @more;
    push @line, 'look at each of these before deleting anything' if $unsure;
    # An explicit status line first, so the caller never reads an outcome
    # out of the words of the line (a path can contain any words).
    return ($c->{partial} ? "[unfinished]\n" : '') . join('; ', @line) . ' [facts: ' . join('; ', @facts) . ']';
}

# look ID PATH (launch-check.sh's own lookups): one line, three fields
# with tabs between: what is at PATH now against the checked folder ID
# (checked, folder: another folder, other: not a folder, absent, unknown),
# its device:inode (or the error, or -), and the lookups as facts. A link
# is looked through once more (stat), and what it leads to is what counts.
sub look_cmd {
    my ($id, $path) = @_;
    die "launch-check-helper.pl look: bad arguments\n" unless defined $path;
    $id = norm_id($id);
    my $o = look($path);
    my @facts = (fact($o));
    my $link = $o->{link};
    if ($link) {
        my $to = look($path, 1);
        push @facts, fact($to);
        $o = $to unless $to->{absent};
    }
    my ($state, $detail) =
        defined $o->{unknown} ? ('unknown', $o->{unknown})
        : $o->{absent} ? ('absent', '-')
        : is_id($o, $id) ? ('checked', $o->{id})
        : $o->{folder} ? ('folder', $o->{id} . ($link ? ', through a link' : ''))
        : ('other', $o->{id} . ($o->{link} ? ', a link to nothing' : ', not a folder'));
    print join("\t", $state, $detail, join('; ', @facts)), "\n";
    return 0;
}

# device:inode, the device as its unsigned 32 bits (see holders): Perl's
# st_dev is signed, lsof's D and stat(1)'s %d are not.
sub devino { return (($_[0] + 0) & 0xFFFFFFFF) . ':' . $_[1] }

# An ID argument (device:inode, either spelling of the device) as devino.
sub norm_id {
    my ($d, $i) = split /:/, ($_[0] // ''), 2;
    return defined $i && $d =~ /\A-?\d+\z/ ? devino($d, $i) : ($_[0] // '');
}

# The test hook (see the header): nothing unless allowed and set.
sub hook { system($HELPER_HOOK, @_) if defined $HELPER_HOOK }

# The names in the folder open as $dh (opendir), but '.' and '..', and
# closes it: all of them, or undef (with $! set) when reading fails before
# the end (readdir's undef is the end only while errno is still 0) or
# closedir fails. (LAUNCH_CHECK_TEST_READDIR_FAIL: see the header.)
sub read_names {
    my ($dh) = @_;
    my @names;
    while (1) {
        $! = 0;
        my $name = readdir $dh;
        unless (defined $name) {
            last if $! == 0;
            my $e = $! + 0;
            closedir $dh;
            $! = $e;
            return undef;
        }
        next if $name eq '.' || $name eq '..';
        push @names, $name;
        if (defined $READDIR_FAIL && $name eq $READDIR_FAIL) { closedir $dh; $! = EIO; return undef }
    }
    closedir($dh) or return undef;
    return \@names;
}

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
    my $id = devino(@st[0, 1]);
    unless (rename_excl($tmp, $dir)) {
        my $e = $!{EEXIST} ? 'the exclusive rename found something there: it appeared meanwhile, or was there already' : errtext();
        rmdir $tmp;
        return $fail->("could not make $dir ($e)");
    }
    my $at = look($dir);
    return $fail->("the folder just made ($id) was renamed to $dir, but a lookup there does not find it: " . fact($at))
        unless is_id($at, $id);
    # Empty, read through the handle (the folder itself, wherever it is).
    chdir($dh) or return $fail->("could not enter the folder made: $!");
    opendir(my $list, '.') or return $fail->("could not list the folder made: $!");
    my $in = read_names($list) or return $fail->("could not list the folder made: $!");
    return $fail->("the folder made for $dir ($id) already has something in it (@$in)") if @$in;
    chmod(0777 & ~umask, $dh) or return $fail->("could not set the mode of the folder made for $dir: $!");
    print "$id\n";
    return 0;
}

sub manifest {
    my ($dir) = @_;
    my @root = Time::HiRes::lstat($dir);
    # Through a link to the folder, as launch-check uses it.
    @root = Time::HiRes::stat($dir) if @root && -l _;
    unless (@root) { print STDERR "launch-check-helper.pl: $dir could not be looked up (" . errtext() . ")\n"; return 1 }
    unless (-d _) { print STDERR "launch-check-helper.pl: $dir is not a folder\n"; return 1 }
    my @out = (sprintf("%s %o %.9f", devino(@root[0, 1]), $root[2], $root[9]));
    my $ok = 1;
    my $walk;
    $walk = sub {
        my ($rel) = @_;
        my $path = $rel eq '' ? $dir : "$dir/$rel";
        my $dh;
        unless (opendir($dh, $path)) { $ok = 0; print STDERR "launch-check-helper.pl: could not list $path: $!\n"; return }
        my $names = read_names($dh);
        unless ($names) { $ok = 0; print STDERR "launch-check-helper.pl: could not list $path: $!\n"; return }
        for my $name (sort @$names) {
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
    $id = norm_id($id);
    my $was = look($dir);
    return $fail->(1, "$dir could not be looked up ($was->{unknown}), so it was not moved aside") if defined $was->{unknown};
    return $fail->(3, "$dir is not the folder $id (" . fact($was) . ')') unless is_id($was, $id) && $was->{folder};
    my $parent = dirname($dir);
    my $held;
    for (1 .. 20) {
        my $try = sprintf('%s/.tankard-launch-check.held.%d.%06d', $parent, $$, int(rand(1_000_000)));
        if (rename_excl($dir, $try)) { $held = $try; last }
        next if $!{EEXIST};
        return $fail->(3, "nothing was at $dir to move aside any more (the rename failed: " . errtext() . ')') if $!{ENOENT};
        return $fail->(1, "could not move $dir aside: " . errtext());
    }
    return $fail->(1, "could not move $dir aside (20 hidden names next to it were all taken)") unless defined $held;
    my $at = look($held);
    unless (is_id($at, $id) && $at->{folder}) {
        # Not the folder (something took its place between the check and
        # the rename), or it can't be told: what was moved goes straight
        # back, untouched. Only what a lookup finds is said to be at a path.
        my $code = defined $at->{unknown} ? 1 : 3;
        my $what = "what the rename moved from $dir to $held is not known to be the folder $id (" . fact($at) . ')';
        return $fail->($code, "$what; what was under $held was renamed back to $dir") if rename_excl($held, $dir);
        my $e = errtext();
        return $fail->($code, "$what, and renaming what is under $held back to $dir failed ($e); now: " . fact(look($held)) . '; ' . fact(look($dir)));
    }
    print "$held\n";
    return 0;
}

sub holders {
    my ($dir, $want) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[0]\n"; return 1 };
    return $fail->('holders: no device:inode given for the folder, so what is listed could not be checked')
        unless defined $dir && defined $want && $want ne '';
    my $dir_id = norm_id($want);
    # Absolute: the walk and the final check run after chdir.
    my $given = $dir;
    $dir = absolute($dir) // return $fail->("could not tell where $given is (the working folder can't be read)");
    hook('holders-before-canary', $dir);
    my @st = stat($dir);
    return $fail->("$dir could not be looked up (" . errtext() . '), so its holders are not known') unless @st;
    return $fail->("$dir is not a folder") unless -d _;
    # The canary: a handle of our own on DIR, which a complete listing
    # shows. The walk starts from it. It must be the folder ID itself: a
    # folder put at the name before it was opened is not inventoried.
    my $canary;
    sysopen($canary, $dir, O_RDONLY | O_DIRECTORY) or return $fail->("could not open $dir: " . errtext());
    my @cst = stat($canary);
    return $fail->("the folder opened at $dir is not the folder $dir_id (it is " . (@cst ? devino(@cst[0, 1]) : 'not readable: ' . errtext()) . '), so its holders are not known')
        unless @cst && devino(@cst[0, 1]) eq $dir_id;
    my $canary_fd = fileno($canary);
    hook('holders-after-canary', $dir);
    # The folder open as the canary and everything in it, by device:inode
    # (lstat: a link is itself). Each folder is entered through its handle;
    # one in it is opened relative to it (O_NOFOLLOW) and must be what was
    # read there. Returns undef, or what went wrong.
    my %in = ($dir_id => 1);
    my $walk;
    $walk = sub {
        my ($fh, $id, $shown) = @_;
        chdir($fh) or return "could not enter $shown: $!";
        my @here = stat('.');
        return "$shown changed while it was read" unless @here && devino(@here[0, 1]) eq $id;
        opendir(my $dh, '.') or return "could not list $shown: $!";
        my $names = read_names($dh) or return "could not list $shown: $!";
        for my $name (@$names) {
            chdir($fh) or return "could not enter $shown: $!";
            my @e = lstat($name);
            return "could not read $shown/$name: $!" unless @e;
            my $eid = devino(@e[0, 1]);
            $in{$eid} = 1;
            next unless -d _;
            hook('holders-before-descend', "$shown/$name");
            my $sub;
            sysopen($sub, $name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                or return "could not open $shown/$name ($!): it changed while it was read, or can't be read";
            my @s = stat($sub);
            return "$shown/$name changed while it was read" unless @s && devino(@s[0, 1]) eq $eid;
            my $err = $walk->($sub, $eid, "$shown/$name");
            return $err if defined $err;
        }
        return undef;
    };
    my $err = $walk->($canary, $dir_id, $dir);
    undef $walk;
    # Out of DIR: nothing run from here on (lsof, the hook) has its
    # working directory in it.
    chdir('/') or return $fail->("could not leave $dir: $!");
    if (defined $err) {
        print STDERR "launch-check-helper.pl: $err\n";
        return $fail->("$dir could not be read all the way down, so its holders are not known");
    }
    hook('holders-after-walk', $dir);
    # What was walked is the folder open as the canary; the name DIR must
    # still be it, or the listing is of a folder no longer there.
    my $now = look($dir);
    return $fail->("$dir could not be looked up after it was read ($now->{unknown}), so its holders are not known") if defined $now->{unknown};
    return $fail->("$dir changed while it was read (" . fact($now) . ", not $dir_id), so its holders are not known")
        unless is_id($now, $dir_id) && $now->{folder};
    my $lsof = open(my $out, '-|', $LSOF, '-nP', '-w', '-F', 'pfDin');
    return $fail->("lsof: $!") unless $lsof;
    my ($found, $seen) = scan_listing($out, \%in, $lsof, $$, $canary_fd, $dir_id);
    close $out;
    # Only 0 is a complete listing (see above); anything else (1, not run,
    # killed) tells nothing: 1, even with holders (which are printed).
    my $rc = $? & 127 ? 255 : $? >> 8;
    close $canary;
    print "$_\n" for @$found;
    return $fail->("lsof failed ($rc), so its listing of $dir is not complete") if $rc != 0;
    return $fail->("lsof did not list this process's own handle on the folder $dir_id (opened at $dir), so its listing is not complete") unless $seen;
    return 2 if @$found;
    return 0;
}

# Reads an lsof -F pfDin listing from $out: one file's record (f, then D,
# i, n) is complete at the next f or p. Returns ("pid fd name" for each
# record of a process other than $skip on a device:inode in %$in, and
# whether the canary, $cpid's $cfd on $cid, was listed).
sub scan_listing {
    my ($out, $in, $skip, $cpid, $cfd, $cid) = @_;
    my ($pid, %file, @found);
    my $seen = 0;
    my $flush = sub {
        return unless defined $pid && defined $file{f};
        my %r = %file;
        %file = ();
        return if defined $skip && $pid eq $skip;
        return unless defined $r{D} && defined $r{i} && $r{D} =~ /^0x[0-9a-f]{1,8}\z/i && $r{i} =~ /^\d+\z/;
        my $id = devino(hex($r{D}), $r{i});
        return unless $in->{$id};
        if ($pid eq $cpid && $r{f} eq $cfd && $id eq $cid) { $seen = 1; return }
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
    return (\@found, $seen);
}

# For tests only (see the header).
sub listing_match {
    my ($cpid, $cfd, @ids) = @_;
    my @keys;
    for my $id (@ids) {
        if ($id =~ /\A@(.*)\z/s) {
            my @s = lstat($1);
            die "launch-check-helper.pl: $1: $!\n" unless @s;
            push @keys, devino(@s[0, 1]);
        } else {
            push @keys, norm_id($id);
        }
    }
    die "launch-check-helper.pl listing-match: bad arguments\n" unless defined $cfd && @keys;
    my %in = map { $_ => 1 } @keys;
    my ($found, $seen) = scan_listing(\*STDIN, \%in, undef, $cpid, $cfd, $keys[0]);
    print "$_\n" for @$found;
    print "canary seen\n" if $seen;
    return 0;
}

# Opens the folder they are in ($parent) and, from inside it, HELD's name,
# and checks what putback and restore need before anything is touched:
# the folder open at HELD's name is ID, the folder entered is still the
# one at $parent, and HELD's name in it is still ID. Returns ($p,
# $parent_id, $h) or, when it stops, (undef, undef, undef, CODE, WHY, $p,
# $parent_id, $h as far as they got): 7 when a lookup found something
# else (or nothing) there, 1 when a lookup or an open failed for another
# reason, so nothing is known.
sub open_checked {
    my ($held, $dir, $id) = @_;
    my $parent = dirname($dir);
    my $held_name = basename($held);
    my ($p, $parent_id, $h);
    my $stop = sub { return (undef, undef, undef, @_, $p, $parent_id, $h) };
    # The parent path: nothing there (ENOENT, ENOTDIR) is seen, as look()
    # says absent; anything else, a link loop on the way (ELOOP) among
    # them, tells nothing (look() says unknown), so it is 1, never 7.
    unless (sysopen($p, $parent, O_RDONLY | O_DIRECTORY)) {
        my $code = $! == ENOENT || $! == ENOTDIR ? 7 : 1;
        undef $p;
        return $stop->($code, "could not open $parent: " . errtext());
    }
    my @pst = stat($p);
    return $stop->(1, "could not read the folder opened at $parent: " . errtext()) unless @pst;
    $parent_id = devino(@pst[0, 1]);
    chdir($p) or return $stop->(1, "could not enter $parent: " . errtext());
    # HELD's name (one name in the folder entered): nothing there, not a
    # folder, or a link (O_NOFOLLOW's ELOOP: the name itself is a link) is
    # seen; anything else is not.
    unless (sysopen($h, $held_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)) {
        my $code = $! == ENOENT || $! == ENOTDIR || $! == ELOOP ? 7 : 1;
        my $e = errtext();
        undef $h;
        return $stop->($code, $code == 7 ? "no folder is under $held_name in the folder opened at $parent ($e)" : "could not open $held_name in the folder opened at $parent ($e)");
    }
    my @hst = stat($h);
    unless (@hst && devino(@hst[0, 1]) eq $id) {
        my $is = @hst ? devino(@hst[0, 1]) : 'not readable';
        undef $h;
        return $stop->(@hst ? 7 : 1, "the folder opened under $held_name in the folder opened at $parent is not the folder $id (it is $is)");
    }
    my $now = look($parent, 1);
    return $stop->(1, "$parent could not be looked up ($now->{unknown})") if defined $now->{unknown};
    return $stop->(7, "$parent is not the folder that was opened there, $parent_id (" . fact($now) . ')') unless is_id($now, $parent_id);
    my $name = look_in($p, $held_name, $parent);
    return $stop->(1, "$held_name could not be looked up in the folder that was $parent ($name->{unknown})") if defined $name->{unknown};
    return $stop->(7, 'what is under the set-aside name is not the folder ' . "$id any more (" . fact($name) . ')') unless is_id($name, $id);
    return ($p, $parent_id, $h);
}

sub putback {
    my ($held, $dir, $id) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[1]\n"; return $_[0] };
    return $fail->(1, 'putback: bad arguments') unless defined $id;
    $id = norm_id($id);
    ($held, $dir) = (absolute($held), absolute($dir));
    return $fail->(1, 'putback: the working folder can\'t be read') unless defined $held && defined $dir;
    return $fail->(1, "$held is not next to $dir") unless dirname($held) eq dirname($dir);
    my ($p, $parent_id, $h, $code, $why, @got) = open_checked($held, $dir, $id);
    if (defined $code) {
        # Stopped before anything moved: says so, and where things are.
        print where_line({ h => $got[2], id => $id, held => $held, dir => $dir, p => $got[0], parent_id => $got[1],
                           done => 'nothing was moved' }) . "\n";
        return $fail->($code, $why);
    }
    return place_back('putback', $p, $parent_id, $h, $held, $dir, $id, undef);
}

# `Putting back` (see the header): renames HELD's name to DIR's, both in
# the folder open as $p (the folder at $parent_id), where $h is the
# checked folder ID (just checked to be at HELD), then checks what it
# moved. Returns 0, 4, 7, 8 or 1 as putback; with 7, 8 and 1 prints one
# line (where_line): $done (what was done to the checked folder before, if
# anything), where things are by lookup, what happened here, the facts.
# What is seen through $p is said to be "in the folder that was PARENT":
# a path is named as a place only when a lookup of that path found it.
sub place_back {
    my ($what, $p, $parent_id, $h, $held, $dir, $id, $done) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[1]\n"; return $_[0] };
    my $parent = dirname($dir);
    my ($held_name, $dir_name) = (basename($held), basename($dir));
    my $pfd = fileno($p);
    my $there = "in the folder that was $parent";
    my (@pinned, @looks, $unsure);
    my $pin = sub { my $o = look_in($p, $_[0], $parent); push @pinned, $o; return $o };
    my $see = sub { my $o = look($_[0]); push @looks, $o; return $o };
    my $say = sub {
        print where_line({ h => $h, id => $id, held => $held, dir => $dir, p => $p, parent_id => $parent_id, done => $done,
                           looks => \@looks, pinned => \@pinned, unsure => $unsure }, @_) . "\n";
    };
    # A path at which a lookup finds $want, which was seen under $name in
    # the folder open as $p: next to DIR, or where that folder's handle
    # says it is now. undef when neither lookup finds it.
    my $path_of_name = sub {
        my ($name, $want) = @_;
        my $pp = path_of($p);
        for my $try ("$parent/$name", defined $pp && $pp ne $parent ? "$pp/$name" : ()) {
            return $try if is_id($see->($try), $want);
        }
        return undef;
    };
    hook("$what-before-rename", $held, $dir);
    unless (rename_excl_in($pfd, $held_name, $dir_name)) {
        my $n = $! + 0;
        my $e = errtext();
        return 4 if $n == EEXIST;
        if ($n == ENOENT) {
            $say->("nothing was moved (the rename found no $held_name $there: $e)");
            return $fail->(7, "the rename of $held_name to $dir_name $there found nothing under $held_name ($e), so nothing was moved");
        }
        $say->("nothing was moved (the rename of $held_name to $dir_name $there failed: $e)");
        return $fail->(1, "could not rename $held_name to $dir_name $there: $e");
    }
    hook("$what-after-rename", $held, $dir);
    # Done only when a lookup of DIR itself finds the checked folder.
    my $first = $see->($dir);
    return 0 if is_id($first, $id);
    $first->{when} = 'right after the rename';
    my $moved = $pin->($dir_name);
    $moved->{when} = 'right after the rename';
    # What the rename moved is whatever had HELD's name at that moment; all
    # that is known of it is what these lookups, made after it, found. So
    # every clause below says what was found after the rename, and when.
    my $after = "right after the rename of $held_name to $dir_name $there, a lookup of that name";
    if (is_id($moved, $id)) {
        if (defined $first->{unknown}) {
            $say->("$after found the checked folder, but $dir could not be looked up, so whether it is at that path is not known");
            return $fail->(1, "$dir could not be looked up after $held_name was renamed to $dir_name $there ($first->{unknown})");
        }
        $say->("$after found the checked folder, but a lookup of $dir does not find it");
        return $fail->(7, "after $held_name was renamed to $dir_name $there, a lookup of that name found the checked folder, but a lookup of $dir does not");
    }
    if (defined $moved->{unknown}) {
        $say->("$after failed ($moved->{unknown}), so what is under it is not known; nothing more was moved");
        return $fail->(1, "after $held_name was renamed to $dir_name $there, what is under that name could not be looked up ($moved->{unknown})");
    }
    if ($moved->{absent}) {
        $say->("$after found nothing under it; what the rename moved is not known, and where it is now is not known either");
        return $fail->(7, "after $held_name was renamed to $dir_name $there, a lookup of that name found nothing under it");
    }
    # Something that is not the checked folder is under DIR's name: what
    # took the checked folder's place there (when it came there, before
    # the rename or after it, is not known). Off DIR's name again, at once,
    # never over anything.
    my $found = "$after found $moved->{id}, not the checked folder (what the rename moved, and when what is there now came there, is not known)";
    my $decoy = "what took its place ($moved->{id}, not the checked one)";
    my ($off, $e);
    if (rename_excl_in($pfd, $dir_name, $held_name)) {
        $off = $held_name;
    } else {
        $e = errtext();
        if ($!{EEXIST}) {
            for (1 .. 20) {
                my $try = sprintf('.tankard-launch-check.decoy.%d.%06d', $$, int(rand(1_000_000)));
                if (rename_excl_in($pfd, $dir_name, $try)) { $off = $try; last }
                $e = errtext();
                last unless $!{EEXIST};
            }
        }
    }
    if (defined $off) {
        # Moved off by name, too: what is under $off now is looked up.
        my $now = $pin->($off);
        if (is_id($now, $moved->{id})) {
            my $path = $path_of_name->($off, $moved->{id});
            if (defined $path) {
                $say->($found, "what was under that name was renamed to $off $there, and $decoy is at $path");
            } else {
                $unsure = 1;
                $say->($found, "what was under that name was renamed to $off $there, where a lookup through that folder's handle finds it; no lookup by path finds it, so where that is now could not be told");
            }
        } else {
            # Something else is under that name by now (the checked
            # folder, even): only what the lookups found is said.
            $unsure = 1;
            $say->($found, "what was under that name was renamed to $off $there, where a lookup now finds " . result($now));
        }
        return $fail->(7, "after $held_name was renamed to $dir_name $there, a lookup of that name found $moved->{id}, not the checked folder; what was under that name was renamed to $off");
    }
    # Not moved off. What is under DIR's name there now: nothing (moved
    # away by something else meanwhile; where to is not known) is 7;
    # something that is not the checked folder is 8.
    my $now = $pin->($dir_name);
    if ($now->{absent}) {
        $say->($found, "renaming it off that name failed ($e), and a lookup then found nothing under it, so where it is now is not known");
        return $fail->(7, "after $held_name was renamed to $dir_name $there, a lookup of that name found $moved->{id}, not the checked folder; renaming it off failed ($e), and then nothing was under that name");
    }
    if (defined $now->{id} && $now->{id} ne $id) {
        my $who = $now->{id} eq $moved->{id} ? $decoy : "something else ($now->{id}, not the checked folder)";
        my $path = $path_of_name->($dir_name, $now->{id});
        if (defined $path && $path eq $dir) {
            $say->($found, "$who is at $dir (found by a lookup made after the rename of that name off it failed: $e)");
        } elsif (defined $path) {
            $unsure = 1;
            $say->($found, "$who is at $path, which is $dir_name $there (a lookup of $dir does not find it; found by a lookup made after the rename of that name off it failed: $e)");
        } else {
            $unsure = 1;
            $say->($found, "$who is under the name $dir_name $there (found by a lookup made after the rename of that name off it failed: $e); no lookup by path finds it, so where that is now could not be told");
        }
        return $fail->(8, "after $held_name was renamed to $dir_name $there, a lookup of that name found $moved->{id}, not the checked folder, and the rename of that name off it failed ($e)");
    }
    $unsure = 1;
    $say->($found, "renaming it off that name failed ($e), and a lookup of that name then found " . result($now));
    return $fail->(1, "after $held_name was renamed to $dir_name $there, what was under that name could not be renamed off it ($e), and a lookup of it then found " . result($now) . ', not what it found before');
}

# Empties the working folder (already entered through its handle).
sub empty_here {
    opendir(my $list, '.') or return 0;
    my $in = read_names($list) or return 0;
    for my $name (@$in) { system('/bin/rm', '-rf', '--', "./$name") == 0 or return 0 }
    opendir($list, '.') or return 0;
    $in = read_names($list) or return 0;
    return !@$in;
}

sub restore {
    my ($held, $dir, $id, $copy) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[1]\n"; return $_[0] };
    return $fail->(1, 'restore: bad arguments') unless defined $id;
    $id = norm_id($id);
    ($held, $dir) = (absolute($held), absolute($dir));
    return $fail->(1, 'restore: the working folder can\'t be read') unless defined $held && defined $dir;
    $copy = absolute($copy) // return $fail->(1, 'restore: the working folder can\'t be read') if defined $copy;
    my $parent = dirname($dir);
    return $fail->(1, "$held is not next to $dir") unless dirname($held) eq $parent;
    my ($held_name, $dir_name) = (basename($held), basename($dir));
    # What has been done to the checked folder so far, for the line on
    # where things are (every stop but 4).
    my $done = 'nothing in the checked folder was emptied';
    my $partial = 0;
    my ($p, $parent_id, $h, $code, $why, @got) = open_checked($held, $dir, $id);
    ($p, $parent_id, $h) = @got if defined $code;
    # Stops (nothing was renamed to DIR by this call so far): says what
    # was done, and where things are.
    my $stop = sub {
        my ($c, $w) = @_;
        print where_line({ h => $h, id => $id, held => $held, dir => $dir, p => $p, parent_id => $parent_id,
                           done => "$done; nothing was moved to $dir", partial => $partial }) . "\n";
        return $fail->($c, $w);
    };
    return $stop->($code, $why) if defined $code;
    chdir($h) or return $stop->(1, "could not enter the checked folder: " . errtext());
    my @here = stat('.');
    return $stop->(7, "the folder entered through the checked folder's handle is not the folder $id") unless @here && devino(@here[0, 1]) eq $id;
    unless (empty_here()) {
        $done = 'emptying the checked folder was started and did not finish (it may be partly emptied)';
        $partial = 1;
        return $stop->(1, "could not empty the checked folder ($id)");
    }
    $done = 'the checked folder was emptied';
    system($CLEANUP_HOOK, 'after-empty') if defined $CLEANUP_HOOK;
    if (defined $copy) {
        unless (system('/usr/bin/ditto', "$copy/", './') == 0) {
            $done = "the checked folder was emptied, and refilling it from the copy in $copy did not finish (it may be partly refilled)";
            $partial = 1;
            return $stop->(1, "could not copy $copy back into the checked folder ($id)");
        }
        $done = "the checked folder was emptied and refilled from the copy in $copy";
    }
    # Back in the folder they are in; it must still be DIR's parent, and
    # HELD in it must still be the folder emptied.
    chdir($p) or return $stop->(1, "could not enter $parent: " . errtext());
    my $now = look($parent, 1);
    return $stop->(1, "$parent could not be looked up ($now->{unknown})") if defined $now->{unknown};
    return $stop->(7, "$parent is not the folder that was opened there, $parent_id (" . fact($now) . ')') unless is_id($now, $parent_id);
    my $name = look_in($p, $held_name, $parent);
    return $stop->(1, "$held_name could not be looked up in the folder that was $parent ($name->{unknown})") if defined $name->{unknown};
    return $stop->(7, 'what is under the set-aside name is not the folder ' . "$id any more (" . fact($name) . ')') unless is_id($name, $id);
    unless (defined $copy) {
        rmdir($held_name) or return $stop->(1, "could not remove $held_name in the folder that was $parent: " . errtext());
        return 0;
    }
    return place_back('restore', $p, $parent_id, $h, $held, $dir, $id, $done);
}

sub recreate {
    my ($copy, $dir) = @_;
    my $fail = sub { print STDERR "launch-check-helper.pl: $_[1]\n"; return $_[0] };
    return $fail->(1, 'recreate: bad arguments') unless defined $dir;
    # Absolute: both are used after chdir.
    ($copy, $dir) = (absolute($copy), absolute($dir));
    return $fail->(1, 'recreate: the working folder can\'t be read') unless defined $copy && defined $dir;
    my $parent = dirname($dir);
    my $dir_name = basename($dir);
    my @cst = stat($copy);
    return $fail->(1, "$copy could not be looked up (" . errtext() . ')') unless @cst;
    return $fail->(1, "$copy is not a folder") unless -d _;
    my $p;
    sysopen($p, $parent, O_RDONLY | O_DIRECTORY)
        or return $fail->($! == ENOENT || $! == ENOTDIR ? 7 : 1, "could not open $parent: " . errtext());
    my @pst = stat($p);
    return $fail->(1, "could not read the folder opened at $parent: " . errtext()) unless @pst;
    my $parent_id = devino(@pst[0, 1]);
    chdir($p) or return $fail->(1, "could not enter $parent: " . errtext());
    my $there = "in the folder that was $parent";
    my $tmp;
    for (1 .. 20) {
        my $try = sprintf('.tankard-launch-check.new.%d.%06d', $$, int(rand(1_000_000)));
        if (mkdir($try, 0700)) { $tmp = $try; last }
        return $fail->(1, "could not make a folder in $parent: " . errtext()) unless $!{EEXIST};
    }
    return $fail->(1, "could not make a folder in $parent (20 hidden names were all taken)") unless defined $tmp;
    my $t;
    sysopen($t, $tmp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        or return $fail->(1, "could not open $tmp, just made $there: " . errtext() . '; it was left');
    my @tst = stat($t);
    return $fail->(1, "the folder opened at $tmp $there is not this user's folder; it was left") unless @tst && -d _ && $tst[4] == $<;
    my $id = devino(@tst[0, 1]);
    # Removes the private folder again (only it: by its handle, then by
    # its name only while that is still it), and adds whether it did to
    # the message.
    my $drop = sub {
        my ($code, $why) = @_;
        my $gone = chdir($t) && empty_here() && chdir($p) && is_id(look($tmp), $id) && rmdir($tmp);
        return $code unless defined $why;
        return $fail->($code, "$why; the private folder $tmp ($id) made $there " . ($gone ? 'was removed again (emptied through its handle, then its name removed right after a lookup of it found that folder)' : 'could not be removed again'));
    };
    chdir($t) or return $drop->(1, "could not enter the private folder: " . errtext());
    system('/usr/bin/ditto', "$copy/", './') == 0 or return $drop->(1, "could not copy $copy into the private folder");
    chmod($cst[2] & 07777, $t) or return $drop->(1, "could not set the mode of the private folder: " . errtext());
    chdir($p) or return $fail->(1, "could not enter $parent again: " . errtext() . "; the private folder $tmp ($id) made $there was left, filled");
    system($CLEANUP_HOOK, 'after-fill') if defined $CLEANUP_HOOK;
    my $now = look($parent, 1);
    return $drop->(1, "$parent could not be looked up ($now->{unknown})") if defined $now->{unknown};
    return $drop->(7, "$parent is not the folder that was opened there, $parent_id (" . fact($now) . ')') unless is_id($now, $parent_id);
    my $made = look($tmp);
    return $fail->(1, "$tmp $there is not the folder made, $id, any more (" . result($made) . '); nothing was renamed') unless is_id($made, $id);
    unless (rename_excl($tmp, $dir_name)) {
        return $drop->(4) if $!{EEXIST};
        return $drop->(1, "could not rename $tmp to $dir_name $there: " . errtext());
    }
    # Made again only when a lookup of DIR itself finds the folder made.
    my $at = look($dir);
    return 0 if is_id($at, $id);
    my $what = "the rename of $tmp to $dir_name $there succeeded (a lookup of $tmp just before it found the folder made, $id), but a lookup of $dir does not find that folder (" . fact($at) . ')';
    my $under = look($dir_name);
    return $fail->(1, "$what; under that name there: " . result($under) . '; nothing more was moved') unless defined $under->{id} && !is_id($under, $id);
    return $fail->(1, "$what; a lookup of that name there found $under->{id}, and what was under it was renamed to $tmp") if rename_excl($dir_name, $tmp);
    return $fail->(1, "$what; a lookup of that name there found $under->{id}, and renaming what is under it to $tmp failed (" . errtext() . ')');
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
