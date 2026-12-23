#!/usr/bin/perl
# move-recovery.pl
# Moves the Recovery partition of a macOS VM's raw disk image to the end of the
# image, so the main partition can grow into the space in between.
# Run this AFTER increasing the disk image size in VirtualBuddy. 
#
#   perl move-recovery.pl Disk.img         only checks; changes nothing
#   perl move-recovery.pl Disk.img --go    makes a backup clone, then does the move
#
# Run on the HOST Mac, with the VM shut down.
# 
# HISTORY:
# 2026-12-21: Created by Claude Code.
# 

use strict;
use warnings;
use Compress::Zlib qw(crc32);
use Fcntl qw(SEEK_SET);
use IO::Handle;

$| = 1;
my $SECTOR = 512;
my $CHUNK  = 8 * 1024 * 1024;
# Partition type IDs as stored on disk
my $TYPE_MAIN     = pack('H*', 'ef57347c0000aa11aa1100306543ecac');
my $TYPE_RECOVERY = pack('H*', '727663520079aa11aa1100306543ecac');

my ($image, $go) = @ARGV;
die "Usage: perl move-recovery.pl /path/to/Disk.img [--go]\n"
    if !defined $image || @ARGV > 2 || (defined $go && $go ne '--go');
-f $image or die "STOPPED: no such file: $image\n";
die "STOPPED: that is a link, not the image itself: $image\n" if -l $image;

sub gb { sprintf '%.1f GB', $_[0] * $SECTOR / 1e9 }

sub read_at {
    my ($fh, $offset, $length) = @_;
    my $data = '';
    sysseek($fh, $offset, SEEK_SET) // die "STOPPED: seek failed: $!\n";
    while (length($data) < $length) {
        my $n = sysread($fh, $data, $length - length($data), length($data));
        die "STOPPED: read failed: " . ($! || 'unexpected end of file') . "\n" if !$n;
    }
    return $data;
}

sub write_at {
    my ($fh, $offset, $data) = @_;
    sysseek($fh, $offset, SEEK_SET) // die "FAILED: seek failed: $!\n";
    my $done = 0;
    while ($done < length $data) {
        my $n = syswrite($fh, $data, length($data) - $done, $done);
        die "FAILED: write failed: $!\n" if !$n;
        $done += $n;
    }
}

sub flush_disk { $_[0]->sync or die "FAILED: could not flush to disk: $!\n" }

# Make sure nothing (such as a running VM) has the image open
-x '/usr/sbin/lsof' or die "STOPPED: lsof is missing, so I can't tell if the VM is running.\n";
open(my $lsof, '-|', '/usr/sbin/lsof', '-t', '--', $image) or die "STOPPED: can't run lsof: $!\n";
my @users = <$lsof>;
close $lsof;
die "STOPPED: the disk image is in use. Shut down the VM, quit VirtualBuddy, and try again.\n" if @users;

# Read and check the partition map
open(my $fh, '<:raw', $image) or die "STOPPED: can't open the image: $!\n";
my $bytes = -s $image;
die "STOPPED: image size is not a multiple of 512\n" if $bytes % $SECTOR;
my $total = $bytes / $SECTOR;

my $mbr    = read_at($fh, 0, $SECTOR);
my $header = read_at($fh, $SECTOR, $SECTOR);
die "STOPPED: no GPT partition map found; is this a raw disk image?\n" if substr($header, 0, 8) ne 'EFI PART';
my ($hsize, $hcrc) = unpack('V V', substr($header, 12, 8));
my ($current, $backup, $first_usable, $last_usable) = unpack('Q< Q< Q< Q<', substr($header, 24, 32));
my ($entries_lba, $count, $esize, $ecrc) = unpack('Q< V V V', substr($header, 72, 20));
die "STOPPED: unexpected partition map layout\n"
    if $hsize != 92 || $current != 1 || $entries_lba != 2 || $count != 128 || $esize != 128;
{
    my $h = substr($header, 0, $hsize);
    substr($h, 16, 4) = pack('V', 0);
    die "STOPPED: partition map header is damaged\n" if crc32($h) != $hcrc;
}
my $entries = read_at($fh, 2 * $SECTOR, $count * $esize);
die "STOPPED: partition list is damaged\n" if crc32($entries) != $ecrc;

my @parts;
for my $i (0 .. $count - 1) {
    my $e = substr($entries, $i * $esize, $esize);
    my $type = substr($e, 0, 16);
    next if $type eq "\0" x 16;
    my ($first, $last) = unpack('Q< Q<', substr($e, 32, 16));
    die "STOPPED: partition list makes no sense\n" if $first > $last || $last >= $total;
    push @parts, { index => $i, type => $type, first => $first, last => $last };
}
@parts = sort { $a->{first} <=> $b->{first} } @parts;
my @main = grep { $_->{type} eq $TYPE_MAIN } @parts;
my @rec  = grep { $_->{type} eq $TYPE_RECOVERY } @parts;
die "STOPPED: expected exactly 3 partitions, one main and one Recovery\n"
    if @parts != 3 || @main != 1 || @rec != 1;
my ($main, $rec) = (@main, @rec);
die "STOPPED: Recovery is not the last partition, directly after the main one\n"
    if $parts[1] != $main || $parts[2] != $rec || $main->{last} >= $rec->{first};

# Work out the new position (4K aligned, leaving room for the backup partition map)
my $length     = $rec->{last} - $rec->{first} + 1;
my $new_backup = $total - 1;
my $new_usable = $total - 34;
my $new_first  = $new_usable - $length + 1;
$new_first    -= $new_first % 8;
my $new_last   = $new_first + $length - 1;

print "Disk image:     ", gb($total), "\n";
print "Main partition: ", gb($main->{last} - $main->{first} + 1), "\n";
print "Recovery:       ", gb($length), "\n";
print "Unused at end:  ", gb($total - 1 - $rec->{last}), "\n\n";
die "STOPPED: there isn't enough unused space after Recovery (or it was already moved).\n"
    if $new_first <= $rec->{last};
print "After the move, the main partition can grow to about ",
    gb($new_first - $main->{first}), ".\n";

if (!$go) {
    print "\nCHECK PASSED. Nothing was changed. Add --go to the end of the command to do the move.\n";
    exit 0;
}

# Back up with an APFS clone: instant, and takes almost no space at first
my $saved = "$image.backup";
die "STOPPED: a backup already exists: $saved\n" if -e $saved;
print "\nMaking backup: $saved\n";
system('/bin/cp', '-c', '-p', $image, $saved) == 0 && -s $saved == $bytes
    or die "STOPPED: could not make the backup. The disk image was not changed.\n";
close $fh;

my $problem = "\nThe move did not finish. Put the backup back before starting the VM:\n"
            . "  mv -f \"$saved\" \"$image\"\n";
eval {
    open($fh, '+<:raw', $image) or die "FAILED: can't open the image for writing: $!\n";

    my ($from, $to, $size) = map { $_ * $SECTOR } ($rec->{first}, $new_first, $length);
    for (my $pos = 0; $pos < $size; $pos += $CHUNK) {
        my $n = $size - $pos < $CHUNK ? $size - $pos : $CHUNK;
        my $data = read_at($fh, $from + $pos, $n);
        write_at($fh, $to + $pos, $data) if read_at($fh, $to + $pos, $n) ne $data;
        printf "\rCopying Recovery: %3d%%", 100 * ($pos + $n) / $size;
    }
    flush_disk($fh);
    print "\n";
    for (my $pos = 0; $pos < $size; $pos += $CHUNK) {
        my $n = $size - $pos < $CHUNK ? $size - $pos : $CHUNK;
        die "FAILED: the copy of Recovery does not match the original\n"
            if read_at($fh, $from + $pos, $n) ne read_at($fh, $to + $pos, $n);
        printf "\rVerifying copy:   %3d%%", 100 * ($pos + $n) / $size;
    }
    print "\n";

    # Update the partition list, then write the backup map, then the primary one
    substr($entries, $rec->{index} * $esize + 32, 16) = pack('Q< Q<', $new_first, $new_last);
    my $make_header = sub {
        my ($here, $other, $list) = @_;
        my $h = $header;
        substr($h, 16, 4)  = pack('V', 0);
        substr($h, 24, 32) = pack('Q< Q< Q< Q<', $here, $other, $first_usable, $new_usable);
        substr($h, 72, 8)  = pack('Q<', $list);
        substr($h, 88, 4)  = pack('V', crc32($entries));
        substr($h, 16, 4)  = pack('V', crc32(substr($h, 0, $hsize)));
        return $h;
    };
    my $primary   = $make_header->(1, $new_backup, 2);
    my $secondary = $make_header->($new_backup, 1, $new_backup - 32);
    write_at($fh, ($new_backup - 32) * $SECTOR, $entries . $secondary);
    flush_disk($fh);
    # The legacy MBR also records the disk's size
    if (ord(substr($mbr, 450, 1)) == 0xEE) {
        my $n = $total - 1;
        substr($mbr, 458, 4) = pack('V', $n > 0xFFFFFFFF ? 0xFFFFFFFF : $n);
    }
    write_at($fh, 0, $mbr . $primary . $entries);
    flush_disk($fh);

    die "FAILED: the new partition map did not read back correctly\n"
        if read_at($fh, 0, 34 * $SECTOR) ne $mbr . $primary . $entries
        || read_at($fh, ($new_backup - 32) * $SECTOR, 33 * $SECTOR) ne $entries . $secondary;
    close $fh or die "FAILED: could not close the image: $!\n";
    1;
} or die "\n$@$problem";

print "\nDONE. Recovery is now at the end of the disk.\n",
      "Keep the backup until the VM has started and you've grown the main partition:\n  $saved\n";
