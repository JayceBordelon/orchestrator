#!/usr/bin/perl
# A stand in agent for the UX test, run as "claude" in its own pane: it draws an idle
# Claude Code screen and runs the shell lines dropped in <folder>/<name>, so the edit
# reports it sends come from a process of its pane, as the real hook's do.
#   exec -a claude perl uxtest-agent.pl <folder> <name>
use strict; use warnings; use Time::HiRes qw(sleep);
$| = 1;
my ($folder, $name) = @ARGV;
my $rule = "\x{2500}" x 80;
binmode STDOUT, ':utf8';
print "\e[2J\e[H\e[1mClaude Code\e[0m (stand in $name)\r\n\r\n\x{23FA} Ready\r\n\r\n$rule\r\n\x{276F} \r\n$rule\r\n  ? for shortcuts";
mkdir $folder;
while (1) {
    # One file a command, named <name>.<time>, run in the order of their names.
    for my $file (sort glob("$folder/$name.[0-9]*")) {
        next if $file =~ /\.tmp$/;
        open(my $in, '<', $file) or next; my @lines = <$in>; close $in; unlink $file;
        for my $line (@lines) { chomp $line; system('/bin/bash', '-c', $line) if length $line; }
    }
    sleep 0.01;
}
